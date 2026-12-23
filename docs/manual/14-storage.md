# 14 · Storage

Zosimos has no filesystem in the kernel and no global virtual filesystem. Each volume is served by an independent user-space **provider** process. Clients hold capabilities to collections and documents and talk directly to the responsible provider. Names are resolved only relative to collections a client has been granted.

Source: [`user/filesystem/`](../../user/filesystem/) (provider), [`shared/store/`](../../shared/store/) (v1 engine), [`shared/storage/`](../../shared/storage/) (protocol and client), [`user/block/`](../../user/block/) (drivers), [`user/init/storage.odin`](../../user/init/storage.odin), [`tools/storage.py`](../../tools/storage.py), [`tools/volume.py`](../../tools/volume.py). Guides: [Using storage](../guides/storage.md), [Storage v1 reference](../code/storage.md). See the [storage tests](16-testing.md#164-storage-scenarios). Decisions: [020](../design/decisions.md#020--use-independent-filesystem-services), [021](../design/decisions.md#021--resolve-names-from-granted-collections), [022](../design/decisions.md#022--store-extents-inline-and-grow-into-a-tree), [023](../design/decisions.md#023--encode-inline-v2-object-records), [025](../design/decisions.md#025--publish-complete-saves-and-preserve-volume-bindings), [026](../design/decisions.md#026--index-complete-object-records-by-id).

## 14.1 Architecture

```mermaid
flowchart TB
    INIT["init<br/>root collections, provider supervision"]
    SHELL["shell / workspace"]
    FILES["files<br/>utility or editor"]
    P1["filesystem 'persistent'<br/>one per data volume"]
    P2["filesystem 'temporary'<br/>RAM"]
    B["block driver<br/>virtio-blk, AHCI or NVMe"]
    D[("data image")]
    SHELL -- "RESOLVE" --> INIT
    INIT -.->|"root collection copies"| SHELL
    SHELL -- "open, list, manage" --> P1
    SHELL --> P2
    SHELL -.->|"one object grant"| FILES
    FILES -- "read, write, commit" --> P1
    P1 -- "BLOCK requests + shared 4 KiB exchange page" --> B
    B -- "DMA" --> D
```

| Layer | Responsibility |
|---|---|
| Block driver | Owns one controller. Moves 4 KiB blocks through one exchange page. Knows nothing about files. |
| Provider | Owns one volume: metadata, allocation, sessions, rights, durability and recovery. |
| Init | Starts drivers and providers, derives each authorized root on demand for the shell, restarts providers. |
| Clients | Hold collection and document sessions and use them directly. A client can pass one document to a helper without exposing its siblings. |

A provider fault is contained in its process. Two RAM providers and up to three disk providers run the same code in separate address spaces.

## 14.2 The namespace

- **Standard collections.** `@home`, `@documents`, `@projects`, `@downloads` and `@archive` live on the persistent volumes (or the shared RAM provider), each bound to a volume by ID. `@temporary` always lives in a separate RAM provider and is empty after every boot.
- **Names depend on grants.** A collection name such as `@projects` is a shell binding to a collection capability, not a global path. A workspace shell calls a granted directory `@project`, so two workspaces can both say `@project/README.md` and mean different documents. A leading `/` has no meaning.
- **One child name per lookup.** The [shell](../../user/shell/paths.odin) interprets `.` and `..` and opens one named child at a time. The provider checks parent steps and name display against the retained binding.
- **Names** are 1–255 bytes of exact UTF-8, compared bytewise and case-sensitively, excluding NUL, `/`, `.` and `..`. Overlong encodings and surrogates are rejected.
- **Identity.** Within one volume history, a volume ID and a never-reused object ID identify a persistent object. A **revision** identifies the expected state of its contents. Moving a document within the volume keeps its identity and open grants. Copying or moving to another volume creates new identities.
- **Authority.** A capability authorizes an operation. An ID alone authorizes nothing: reopening by identity requires a fresh grant to the containing collection.

## 14.3 The storage protocol

Each ordinary storage message starts with a 56-byte little-endian [header](../../shared/storage/protocol.odin), followed by up to **456** data bytes:

| Offset | Field | Meaning |
|---:|---|---|
| 0 | `version` | 11 for provider-issued save receipts and recovery. |
| 1 | `action` | Operation, see below |
| 2 | `writable` | 0 or 1 |
| 3 | `directory` | 0 or 1 |
| 4 | `durable` | 0 or 1 |
| 5–7 | reserved | Must be zero |
| 8 | `offset` | Byte offset (Read, Write), free blocks (Capabilities) or parent steps (Ascend) |
| 16 | `length` | Byte length, total blocks (Capabilities) |
| 24 | `revision` | Expected or resulting revision |
| 32 | `id` | Object ID, or transport code (Capabilities) |
| 40 | `volume` | Volume ID |
| 48 | `token` | Commit token, or feature bits (Capabilities) |

The decoder rejects unknown versions and actions, flags other than 0 or 1, nonzero reserved bytes and bad lengths. Actions:

| Action | On | Result |
|---|---|---|
| Select_Command, Selected | Private loader | [Lease the exact build and recheck the registration](../code/storage.md#installed-command-selection). |
| Prepare_Uninstall, Plan, Uninstall | Removal factory and session | [Remove one registration and reclaim unreferenced builds](../code/storage.md#personal-uninstall). |
| Prepare_Install, Plan, Approve, Register | Install factory and session | [Bind the expected revision and publish a verified build](../code/storage.md#installation-records). |
| Inventory, Next, Lookup | Registry factory and cursor | List or reopen personal records. |
| Prune_Access, Prune | Registry factory and cleanup grant | Remove only unreferenced seals. |
| Prepare_Stage | Private factory | Return a stage session with no collection access. |
| Begin, Write, Seal, Discard | Private stage | [Copy, read back and seal](../code/storage.md#private-seals) or abandon the reservation. |
| Begin_Save, Recover_Save | Selected target, then fresh writable root | [Record the exact save and obtain a checked result](../code/storage.md#editor-save-recovery). |
| Open | Collection | A session for an existing document |
| Prepare_Create | Writable collection | A grant for one child name and kind. It leaves the collection unchanged until publication. |
| Apply_Create | Pending directory | Create exclusively and end the grant. |
| Directory, Make | Collection | A collection session for a child directory (Make also creates it) |
| View | Collection | A new session on the same collection, optionally read-only |
| List | Collection | A listing cursor with optional literal prefix, suffix and directory-only constraints. Stat reports effective write access on the source directory. |
| Locate | Collection | A cursor for current names from the selected directory up to the granted root, excluding the root itself |
| Next | Ancestry cursor | One component toward the root. NOT_FOUND at the end. CONFLICT if the volume generation changes. |
| Ascend | Collection | A grant for the ancestor at the requested distance, limited to the granted tree and rights |
| Manage | Writable collection | A manager session for direct children |
| Inspect | Collection | A metadata session for one child |
| Reopen | Collection | A document session by volume and object ID, durable volumes only |
| Stat | Existing document, cursor, metadata or manager | Name, type, identity, revision, size, token, durability |
| Next | Cursor | [Complete name and type records](../code/storage.md#protocol) with an explicit end marker. CONFLICT if membership changed. |
| Capabilities | Cursor | Transport, volume ID, free and total blocks, feature bits |
| Read | Document | Up to 456 bytes at an offset, checked against an expected revision, from a [verified 4 KiB block](../code/storage.md#verifying-a-document-read) |
| Begin, Write, Commit, Discard | Writable or pending document | Publish a replacement at the expected revision or create revision 1 from expected revision 0. |
| Rename, Remove | Manager | Change a direct child given its current ID and revision |
| Move_From, Move_To | Writable collection | Select an existing entry or a vacant destination name under this parent. Each returns a separate grant. |
| Move | Move source with a move destination offer | Validate both grants and publish one metadata generation. The [move protocol](../code/storage.md#protocol) preserves the document’s contents, revision and identity. |

Feature bits: 1 staged replacement, 2 reopen by identity, 4 flush (durable). Transport codes: 0 RAM, 1 virtio, 2 AHCI, 3 AHCI HDD, 4 AHCI SSD, 5 NVMe.

Storage-specific status codes:

| Code | Name | Meaning |
|---:|---|---|
| −20 | `CONFLICT` | The expected revision is stale, or a cursor's directory changed |
| −21 | `EXISTS` | The name is taken |
| −22 | `NOT_EMPTY` | Removing a nonempty directory |
| −23 | `IO` | Device failure |
| −24 | `WRONG_TYPE` | Document where a directory was expected, or the reverse |
| −25 | `OFFLINE` | The volume is unavailable |
| −26 | `CORRUPT` | The object's data failed its checksum |
| −27 | `UNCERTAIN` | Publication started but its outcome is unknown |
| −28 | `AT_ROOT` | The requested parent would be above the granted root |
| −29 | `MOVE_UNCERTAIN` | The client cannot confirm a move. Inspect both names before retrying. |
| −30 | `RESTART_LIMIT` | The [provider](../../user/init/storage.odin#L27) has exhausted its restart attempts. |

## 14.4 Sessions

Every open object is a **session** in the provider, reached through its own endpoint.

A [pending document](../design/decisions.md#068--publish-new-documents-on-first-save) binds one parent identity and name. It reserves no public entry. The provider accepts the first save only while the parent exists and the name remains available. It publishes the name and complete bytes together. Success turns the grant into access to that file. A collision grants no access to the winner. Closing an unsaved draft leaves no file.

- **A method per session.** The provider mints each session endpoint with a fresh 64-bit method from a counter starting at 2³² + 1. The kernel only delivers a call if the caller holds an endpoint with that exact method. The provider's session table then decides the object and the rights. A client cannot reach a sibling by changing a number in its message ([ADR 018](../design/decisions.md#018--bind-an-object-and-its-rights-to-each-test-session)).
- **Collections return handles.** Collection endpoints have a handle reply contract. Any request on them creates a child session and moves its endpoint to the caller. Document, cursor, manager and metadata endpoints have a value contract.
- **Roots.** Init derives the requested collection endpoint on demand from the provider's control handle, with methods `0x53460000 + n`.
- **Copies share a session.** Duplicating or delegating an endpoint shares the cursor position or the staged edit. Open the object again for independent state or narrower rights.
- **Reclamation.** The provider keeps the original of each session endpoint and watches it with a [release watch](06-capabilities-and-ipc.md#610-release-watches). When every copy is gone, it discards the session and unpins any extent reserved for an unfinished edit.
- **Rights.** An ordinary document session is writable only if opened writable from a writable collection. A [private stage](../code/storage.md#private-seals) has separate write-once authority. A View can narrow a collection to read-only. A manager can rename and remove direct children, which is broader than access to one document.
- **Listing cursors** remember the directory's revision when opened. Any membership change invalidates them with CONFLICT.
- A provider holds at most **24** live sessions and processes one request at a time.

### Scoped access

By default, opening a document creates an **independent session**. Revoking a directory branch prevents new opens through those copies. An already opened document keeps its own grant. This lets a picker exit while an editor keeps working.

For a temporary project review, the [filesystem provider](../../user/filesystem/main.odin) can give the directory, every session opened through it and their copies a [shared lifetime](../design/decisions.md#055--let-providers-group-scoped-grants-for-revocation). The [storage client](../../shared/storage/client.odin) exposes two operations.

1. Call `view, revoker, status := fs.scoped_view(parent)`. On success, delegate only `view`. It is read-only by default. Keep `revoker` private. The recipient uses ordinary storage calls. Nested opens stay in the group.
2. Call `fs.withdraw(revoker)` to end access. Check for zero before reporting success. The provider revokes the group's methods and discards staged writes. Independent sessions and other groups keep working. Close the local handles, including revoked ones. Just closing a revoker gives up that right without withdrawing the group.

The controller, revoker and views use the existing session pool. The [guest probe](../../user/fsprobe/main.odin) checks withdrawal across nested opens, duplicates and delegation. A stalled provider can delay confirmation. Withdrawal cannot erase data already read or undo a published save. Preserve drafts and [reconcile uncertain saves](#147-lost-replies-and-commit-tokens) before retrying.

## 14.5 The v1 disk format

Volumes use 4 KiB blocks ([`volume.odin`](../../shared/store/volume.odin), [`volume.py`](../../tools/volume.py)):

| Blocks | Contents |
|---|---|
| 0, 1 | First root pages for slots 0 and 1 respectively |
| 2–21 | Metadata bank 0: 256 entries of 320 bytes |
| 22–41 | Metadata bank 1 |
| 42, 43 | Second root pages for slots 0 and 1 respectively |
| 44 onward | Document and private object data, one contiguous run per nonempty object |

**Protected root page.** The first six little-endian 64-bit fields hold magic `DINOSFP1`, volume ID, generation, next object ID, block count and metadata digest. Twenty 64-bit page checksums follow, then the physical root block at byte 208. Bytes 216–2039 are reserved. Bytes 2040–4087 hold the first or second half of the XOR of the twenty metadata pages. The final eight bytes checksum the preceding 4,088 bytes. The checksums and bank digest use FNV-1a. [Upgrade legacy `DINOSFS1` images offline](../guides/storage.md#upgrade-an-existing-workspace).

**Entry** (320 bytes): object ID, parent ID, revision, size, first data block, FNV-1a content checksum, commit token, directory flag, name length, 255 name bytes.

Entries 0–4 are the five standard roots with IDs 1–5 (`home`, `documents`, `projects`, `downloads`, `archive`). Object IDs increase monotonically. A reused table slot never reuses an ID. A volume holds at most 256 entries including the roots and at most 16,384 blocks (64 MiB). Data images default to 4,096 blocks (16 MiB). RAM providers use 224 blocks.

## 14.6 Saving, durability and recovery

The [provider](../../shared/store/session.odin) publishes a complete document on each save.

1. **Begin** with the expected revision and the new length. Revision 0 on a pending grant means the name must still be absent. The provider rejects a stale revision (CONFLICT), then reserves a contiguous run of free blocks (first fit, skipping blocks used by current documents and blocks pinned by other sessions' unfinished edits).
2. **Write** the bytes in order, 456 bytes per request. Full blocks are written to the device as they fill.
3. **Commit** rechecks the revision or verifies the original parent identity and absence of the new name.
   1. Build the new metadata bank in memory (revision + 1, new extent, checksum and token).
   2. Write it to the **inactive** bank.
   3. Flush.
   4. Write both root pages for the next generation in the slot selected by generation modulo two.
   5. Flush again.
   6. Only then report success, with `durable = 1` on a disk volume.
4. **Discard** abandons the staged data and unpins its blocks.

The first flush makes the bank and its new data durable before either root can commit it. A write interrupted before the second flush may recover either complete revision. After success, a later save can reuse obsolete extents. A RAM provider uses a no-op flush and reports `volatile`.

Creating, renaming and removing entries publish the same way and increase the parent directory's revision.

**Mount** checks both copies in both slots. Require a valid record in each, with matching volume, capacity and placement. Generation zero marks an unused slot. Select the highest generation before examining its bank. One bad metadata page can be recovered from the other nineteen and both matching parity fragments. Check the reconstructed page, bank digest and object graph, including unique names and IDs, parent chains and disjoint in-bounds extents. Stop on unresolved damage or conflicting commitments. Never silently select an earlier revision. Recovery changes only memory.

The provider then checks document contents, the SHA-256 of each [private seal](../code/storage.md#private-seals) and [installation records](../code/storage.md#installation-records) with their build references. If a document scan fails, the provider returns CORRUPT for the whole document, even for pages read successfully before the failure. It disables writes to the volume. [Verified siblings remain readable](../../shared/store/integrity_test.odin) while the driver can still serve requests. A fresh mount checks the data again.

**[After mount](../design/decisions.md#076--verify-document-blocks-before-use)** the provider checks each newly read block before returning any of its bytes. If the checksum differs, the provider fetches it once more. A verified retry lets the operation continue. An unresolved mismatch on a committed document makes the volume read-only. Other sessions lose access to that document, including their cached pages. A failed reload keeps the editor's draft available for [Save As](../guides/storage.md#work-in-the-shell).

**Failure during publication.** If any write or flush in the publication sequence fails, the provider marks the volume offline and returns UNCERTAIN, then exits so that init restarts it with a fresh mount. Only a fresh mount may allocate again.

The [publication tests](../../shared/store/volume_test.odin) exercise 26 interruption points and a clean run per model for two-page document writes, including reordered persistence and torn writes. A first save recovers absence or the complete new document. For a replacement, the tests reopen the original object after remount and check that its contents, revision and commit token agree. They also check that an uncertain provider refuses requests until remount and that a stale retry cannot write again. Separate [metadata recovery tests](../../shared/store/recovery_test.odin) cover damaged pages and conflicting commitments.

## 14.7 Lost replies and commit tokens

A client that loses the reply to a commit (the provider died, or returned UNCERTAIN) cannot tell whether its save happened. The protocol separates that case from a definite failure:

1. Get a fresh grant to the parent collection (old sessions are Closed after a provider restart).
2. `fs.reopen(parent, volume, id)` reopens the document by identity.
3. Compare the revision and **commit token**. A caller using Begin supplies a unique token with the high bit clear. A match establishes publication. Confirm durability separately if the last flush was uncertain.
4. Only then decide whether to retry.

An uncertain first save can leave the caller without an object ID. Inspect the name through an authorized parent. A matching filename alone cannot identify the writer. Only the latest token is stored, so a later writer can supersede the evidence. The [editor](../code/storage.md#editor-save-recovery) uses a provider-issued token. The shell checks the selected object or the original parent and leaf through an independently authorized collection. An exact match requires another successful flush before the editor reports durable success. The automatic check has a three-second budget. While the live editor offers `^S Check`, Ctrl+S checks the same operation again without writing. A separate save can retry a proven absence. A failed delivery or a refusal before the new save starts preserves the earlier receipt. Starting another save can replace it. If the shell lacks independent access, the editor offers Save As and omits Check.

## 14.8 Placement and host tools

**Boot profiles.**

| Command | Storage |
|---|---|
| `make run-mvp` or the [extracted kit](../guides/getting-started.md#start-from-the-image-kit) | A 16 MiB Virtio disk with `@downloads/greet.pkg` in a new workspace. The default source directory is `.zosimos-mvp-paired/`. The kit keeps its disk beside `run.py`. Only `@temporary` uses RAM. |
| `make run-display` | A persistent 16 MiB data drive in `.zosimos-grid/` and a separate RAM `@temporary`. |
| `make run`, `make run-volatile-display`, `make run-virtio-grid` | Two RAM providers. Everything is lost at shutdown. |
| `make storage-init` then `make storage-run` | One to three data images in `.zosimos-data/`, plus a RAM `@temporary` |

**The `mounts` record.** The [private boot record](../../shared/storage/block.odin) is 168 bytes, or 21 little-endian 64-bit words. Version 2 precedes three volume IDs in PCI slot order (5, 6, 7, zero for an empty slot) and five volume bindings for `home`, `documents`, `projects`, `downloads` and `archive`. Each of the three slots then has four words giving the expected medium size, first authorized block, authorized block count and rights (1 for read, 3 for read and write). Quantities use 4 KiB blocks. The [builder](../../tools/storage.py) selects the full validated data image for each occupied slot. Empty slots have zero ranges. Rebuild the boot bundle with matching binaries. The on-disk volume format and host inventory are unchanged. Init starts a driver and a provider for each present volume and routes each collection to the provider with the matching ID. A collection whose volume is missing shows `offline`. With distinct volume IDs, reordering the configured drives preserves the bindings.

**Copies of a workspace.** The host supplies the image pair. The guest checks the expected volume ID and size. Two extractions of the same ZIP pass those checks even after their contents diverge. Keep [each workspace together](../guides/getting-started.md#start-from-the-image-kit). [ADR 126](../design/decisions.md#126--bind-storage-to-the-selected-installation) requires independent evidence or trusted selection before using separate media. The current kit cannot enforce this.

**Provisioning** with [`tools/storage.py`](../../tools/storage.py):

| Command | Effect |
|---|---|
| `make storage-init DRIVES="hdd ssd nvme-ssd"` | Create one to three images of the given kinds (`virtio`, `hdd`, `ssd`, `nvme-ssd`) with fresh volume IDs and record bindings in `mounts.json`. Refuses to replace existing images. |
| `python3 tools/storage.py --policy policy.json create …` | The same with custom preference orders and an optional pin |
| `python3 tools/storage.py status` | Show volumes, kinds and bindings |
| `python3 tools/storage.py import HOSTDIR @collection/path` | Copy a host tree into a stopped volume |
| `python3 tools/storage.py export @collection/path HOSTDIR` | Copy a tree out |
| `python3 tools/storage.py migrate @collection TARGET_ID` | Offline, resumable migration of a collection to another volume |
| `python3 tools/volume.py check IMAGE`, `list IMAGE` | Verify or list an image |

**Placement policy** for new bindings ([ADR 025](../design/decisions.md#025--publish-complete-saves-and-preserve-volume-bindings)): work collections (`home`, `documents`, `projects`, `downloads`) prefer NVMe SSD, SATA SSD, HDD, then unknown. `archive` prefers HDD, NVMe SSD, SATA SSD, then unknown. Ties go to the lowest volume ID. Virtio disks count as unknown media. Policies can override the order or pin a group to one volume. Changes apply only to new bindings.

**QEMU devices.** By default each data image is attached at PCI slot 5 + *i* as `virtio-blk-pci`, an ICH9 AHCI controller with an `ide-hd` (rotation rate 1 for SSD, 7200 for HDD), or an `nvme` device. The workspace holds an exclusive lock while QEMU runs or an offline operation is in progress.

**Keep disk clones offline.** A byte-for-byte copy has the same volume ID as the original. The paired kit [refuses multiple eligible controllers](10-devices-and-drivers.md#101-the-device-model). It still relies on the launcher to supply the correct disk. A lone clone can pass the volume check. In fixed-slot diagnostic images [init](../../user/init/storage.odin) selects the device at the configured slot. If you move the original from slot 5 to slot 6 and attach its clone at slot 5, a save can report durable while only the clone receives the new data. Even after the copies diverge, different documents can share the same volume ID, object ID and revision. The copy in slot 5 can also show an older revision while the newer one is attached. Before booting, check which image occupies each slot. If you already saved with both attached, preserve both images and compare their contents offline before replacing either one.

**Migration** journals the source volume and generation and the target in `mounts.json`, blocks boot while pending, copies and verifies, publishes the new binding and keeps the source tree. Interrupted migrations resume with the same command. Migrated objects get new IDs and revisions.

## 14.9 Failure behaviour

| Failure | Behaviour |
|---|---|
| Provider fault | Init restarts it up to three times. Every old session and root is Closed. A RAM provider starts empty. A replacement disk provider reconnects to its driver and attempts to mount the volume. |
| Fourth provider fault | The affected collections show `restart limit reached` for this boot. Other volumes still work. Only [confirmed retirement of the dedicated temporary provider](../design/decisions.md#080--allow-guest-power-after-confirmed-temporary-provider-retirement) permits a missing barrier during reboot or shutdown. |
| Lost commit reply | Reconcile by reopening and checking revision and token. |
| Document verification fails during mount | A failed read or a repeated checksum mismatch can mark the document damaged and make the volume read-only. Verified siblings remain readable. |
| Late read during mount | Metadata recovery or a read-only mount can succeed while the [driver still holds a late completion](10-devices-and-drivers.md#block-command-authority). Later reads can fail even when `info` shows the saved revision. A failed flush prevents guest shutdown and reboot. |
| Replacement fails to mount | The [provider](../../user/filesystem/main.odin) can stay alive and offline. [Init](../../user/init/storage.odin) restarts an exited provider only. The affected collections stay unavailable and the [storage check](../../user/filesystem/power.odin) can prevent shutdown and reboot. |
| Invalid metadata | The volume does not mount and its collections are offline. |
| Driver fault | The volume stays offline until reboot. DMA pages are quarantined. |
| Missing image | Its collections show `offline`. Other volumes work. |
| Interrupted save | The old revision remains until the new one is fully published. |

## 14.10 Limits

| Limit | Value |
|---|---|
| Data bytes per request | 456 |
| Live sessions per provider | 24 |
| Entries per v1 volume | 256 including five roots, private seals and installation records |
| Blocks per v1 volume | 16,384 (64 MiB) |
| Extents per document | 1 contiguous run. A replacement needs a free run of the new size while the old run still exists. |
| Checksum workspace | Eight bytes per physical block, up to 128 KiB on a disk provider. Reuses the otherwise idle RAM disk buffer. |
| Outstanding device requests | 1 per volume |
| Device wait on Q35 | 7 s per handshake or operation through collection, 15 s total for mount. Unresolved work blocks disk reuse and power. Requires working time and dispatch. |
| Copy depth | 6 levels |
| Editor draft | 4 KiB of printable ASCII, 256 bytes per line |
| Provider restarts | 3 per provider per boot |

## 14.11 Filesystem v2 (design)

The v1 format is deliberately simple. The accepted v2 design removes its limits while keeping the protocol and the provider model. Only the record codec exists today ([`shared/store_v2`](../../shared/store_v2/record.odin), `make test-store-v2`). The running system uses v1.

| Decision | Rule | Status |
|---|---|---|
| [022 · Extents](../design/decisions.md#022--store-extents-inline-and-grow-into-a-tree) | Keep a short list of extents inline in the object record. When it overflows, promote it to a B+ tree keyed by logical block, published copy-on-write. | Inline codec implemented |
| [023 · Records](../design/decisions.md#023--encode-inline-v2-object-records) | A fixed 192-byte record: a 64-byte header (ID, parent, revision, size or child count, content checksum, commit token, kind, payload tag, flags, used bytes, optional modification time) and a 128-byte payload. Files hold up to five 24-byte extents (logical start, physical start, block count). Directories pack entries of a child ID, a name length and the exact name in strict byte order, up to 119 bytes of name. Larger directories promote to a per-directory B+ tree. | Host codec and tests |
| [026 · Object table](../design/decisions.md#026--index-complete-object-records-by-id) | One copy-on-write B+ tree per volume, keyed by object ID, whose leaves store complete records. IDs are monotonic, never recycled, and the next ID is published atomically with the root. | Design only |

A successful record decode is a local check only. A future volume reader must still verify root membership, ID uniqueness, parent relationships, cycles, allocation ownership and tree references before mounting. Inline file contents, extent demotion and v1-to-v2 conversion are open. Filesystem v2 is post-MVP.
