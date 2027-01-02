# 14 · Storage

A filesystem turns numbered blocks into named objects with contents, revisions and directories. In Zosimos each volume has its own user-space filesystem process, called a **provider**. A disk provider asks a separate driver to read or write blocks. A RAM provider keeps the blocks in memory.

A path such as `@projects/note` starts at a collection the shell can access. The shell obtains a grant for `note` and can pass that grant to an editor. The editor can then talk directly to the provider. Neither a global directory tree nor a kernel file lookup is involved.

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
| Block driver | Owns one controller and serves up to three volumes behind it. Moves 4 KiB blocks through one exchange page per volume. Knows nothing about files. |
| Provider | Owns one volume: metadata, allocation, sessions, rights, durability and recovery. |
| Init | Starts drivers and providers, derives each authorized root on demand for the shell, restarts providers. |
| Clients | Hold collection and document sessions and use them directly. A client can pass one document to a helper without exposing its siblings. |

A provider fault is contained in its process. Two RAM providers and up to three disk providers run the same code in separate address spaces.

### Sharing a busy drive

In the [accepted design](../design/decisions.md#177--share-storage-io-fairly-and-advance-urgent-dependencies), a project copy can use spare storage bandwidth. When an editor saves a document, the storage service can advance the writes and flushes needed for that save within a bounded part of the editor's share. A stream of saves must still leave the copy making progress. The limits apply even if the two jobs use different volumes on the same drive.

The service can change the order of independent operations it has accepted. It must preserve the [publication sequence](#146-saving-durability-and-recovery). If the final flush stalls, the editor can keep accepting input. A missing reply leaves the outcome uncertain until [reconciliation](#147-lost-replies-and-commit-tokens). The current [block driver](10-devices-and-drivers.md#1010-block-drivers) processes one command at a time. Fair scheduling of concurrent storage requests remains unimplemented.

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
| Begin_Save | Writable target | Obtain a receipt for [the exact save](../code/storage.md#editor-save-recovery). |
| Recover_Save | Original writable window selection | Check this writer's receipt and return metadata. A new selection cannot confirm the earlier save. |
| Recover_Save | Fresh writable collection root | Check the terminal editor's receipt and return a restricted grant. |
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
| −26 | `CORRUPT` | Verification failed, for example a bad document checksum or conflicting build ownership |
| −27 | `UNCERTAIN` | Publication started but its outcome is unknown |
| −28 | `AT_ROOT` | The requested parent would be above the granted root |
| −29 | `MOVE_UNCERTAIN` | The client cannot confirm a move. Inspect both names before retrying. |
| −30 | `RESTART_LIMIT` | The [provider](../../user/init/storage.odin#L36) has exhausted its restart attempts. |
| −31 | `NEWER_APP` | The reader can preserve a [registered build](#recovering-installed-applications) but cannot run it or change installations on that volume. |
| −32 | `RECORDED_WINDOW` | The name belongs to an installed window application that this reader cannot start |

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

**Protected root page.** The first six little-endian 64-bit fields hold magic `DINOSFP1`, volume ID, generation, next object ID, block count and metadata digest. Twenty 64-bit page checksums follow, then the physical root block at byte 208. Bytes 216–2039 are reserved. Bytes 2040–4087 hold the first or second half of the XOR of the twenty metadata pages. The final eight bytes checksum the preceding 4,088 bytes. The checksums and bank digest use FNV-1a. An older image starts with `DINOSFS1` and stays offline until it is [converted](../guides/storage.md#convert-a-workspace-from-before-v010).

**Entry** (320 bytes): object ID, parent ID, revision, size, first data block, FNV-1a content checksum, commit token, directory flag, name length, 255 name bytes.

Entries 0–4 are the five standard roots with IDs 1–5 (`home`, `documents`, `projects`, `downloads`, `archive`). Object IDs increase monotonically. A reused table slot never reuses an ID. A volume holds at most 256 entries including the roots and at most 16,384 blocks (64 MiB). Data images default to 4,096 blocks (16 MiB). RAM providers use 224 blocks.

## 14.6 Saving, durability and recovery

A save has two separate properties. **Atomicity** means a reader sees a complete revision. **Durability** means the confirmed revision can survive a restart, assuming the storage device honors flush requests. The [provider](../../shared/store/session.odin) keeps the old data in place while it builds the replacement. This requires enough free space for the new contents even if the final file will be smaller.

1. **Begin** with the expected revision and the new length. Revision 0 on a pending grant means the name must still be absent. The provider rejects a stale revision (CONFLICT), then reserves a contiguous run of free blocks (first fit, skipping blocks used by current documents and blocks pinned by other sessions' unfinished edits).
2. **Write** the bytes in order, 456 bytes per request. Full blocks are written to the device as they fill.
3. **Commit** rechecks the revision or verifies the original parent identity and absence of the new name.
   1. Build the new metadata bank in memory (revision + 1, new extent, checksum and token).
   2. Write it to the **inactive** bank.
   3. Flush.
   4. Write both root pages for the next generation in the slot selected by generation modulo two.
   5. Flush again.
   6. Only then report success, with `durable = 1` on a disk volume.

**Instead of committing**, a client can discard the staged data and unpin its blocks.

The first flush makes the bank and its new data durable before either root can commit it. A write interrupted before the second flush may recover either complete revision. After success, a later save can reuse obsolete extents. A RAM provider uses a no-op flush and reports `volatile`.

Creating, renaming and removing entries publish the same way and increase the parent directory's revision.

**Mount** checks both copies in both slots. Require a valid record in each, with matching volume, capacity and placement. Generation zero marks an unused slot. Select the highest generation before examining its bank. One bad metadata page can be recovered from the other nineteen and both matching parity fragments. Check the reconstructed page, bank digest and object graph, including unique names and IDs, parent chains and disjoint in-bounds extents. Stop on unresolved damage or conflicting commitments. Never silently select an earlier revision. Recovery changes only memory.

The provider then checks document contents, the SHA-256 of each [private seal](../code/storage.md#private-seals) and [installation records](../code/storage.md#installation-records) with their build references. If a document scan fails, the provider returns CORRUPT for the whole document, even for pages read successfully before the failure. It disables writes to the volume. [Verified siblings remain readable](../../shared/store/integrity_test.odin) while the driver can still serve requests. A fresh mount checks the data again.

**[After mount](../design/decisions.md#076--verify-document-blocks-before-use)** the provider checks each newly read block before returning any of its bytes. If the checksum differs, the provider fetches it once more. A verified retry lets the operation continue. An unresolved mismatch on a committed document makes the volume read-only. Other sessions lose access to that document, including their cached pages. A failed reload keeps the editor's draft available for [Save As](../guides/storage.md#work-in-the-shell).

**Failure during publication.** If any write or flush in the publication sequence fails, the provider marks the volume offline and returns UNCERTAIN, then exits so that init restarts it with a fresh mount. Only a fresh mount may allocate again.

The [publication tests](../../shared/store/volume_test.odin) exercise 26 interruption points and a clean run per model for two-page document writes, including reordered persistence and torn writes. A first save recovers absence or the complete new document. For a replacement, the tests reopen the original object after remount and check that its contents, revision and commit token agree. They also check that an uncertain provider refuses requests until remount and that a stale retry cannot write again. Separate [metadata recovery tests](../../shared/store/recovery_test.odin) cover damaged pages and conflicting commitments.

### Recovering installed applications

In the current development source the [guest](../../shared/store/registration.odin) and [offline verifier](../../tools/volume.py) check the active and previous builds of each installation. A *seal* is a private, immutable copy of a package. Two processes can use the same seal, but two different applications cannot claim it, even if both records give its correct digest.

| What the reader finds | What remains available |
|---|---|
| Valid installations with supported requests | Ordinary document and app operations. Cleanup keeps registered builds, leases and [live uses](../code/storage.md#installed-command-selection). |
| A valid registration with the recognized newer output request | `apps` lists the command as `Needs newer Zosimos`. The name stays reserved. Supported commands and document saves still work. Running that build, installing, removing or pruning on this volume returns `NEWER_APP`. |
| A valid registration of a [window application](08-native-runtime-and-apps.md#installed-window-applications) | The paired desktop opens it from the application prompt. A guest without window support still lists it, but [volume-wide installation changes and pruning](../guides/local-applications.md#open-field-beside-two-terminals) can be refused. |
| An unrecognized request, damaged private data or overlapping build ownership | Registry access and volume writes stop. The guest can still read verified documents. [Export intact files](../guides/storage.md#recover-documents-when-apps-fails) before restoring a backup. |

The [comparison writer](../../tools/test_registration_versions.py) exercises one additional [request encoding](../../shared/protocol/package.odin) with the same output grant. This test does not establish compatibility with arbitrary package or volume versions. An ownership conflict takes precedence even when the newer request is recognized. The [recovery checks](../../tools/test_registration_controls.py) compare the entire disk across a cold boot.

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
| `make run-mvp` or the [extracted kit](../guides/getting-started.md#start-from-the-image-kit) | A 16 MiB disk with `@downloads/greet.pkg` in a new workspace, on Virtio or with `--controller sata` on a [separate SATA controller](../design/decisions.md#sata-data-disks). The default source directory is `.zosimos-mvp-paired/`. The kit keeps its disk beside `run.py`. Only `@temporary` uses RAM. |
| `make run-display` | A persistent 16 MiB data drive in `.zosimos-grid/` and a separate RAM `@temporary`. |
| `make run`, `make run-volatile-display`, `make run-virtio-grid` | Two RAM providers. Everything is lost at shutdown. |
| `make storage-init` then `make storage-run` | One to three data images in `.zosimos-data/`, plus a RAM `@temporary` |

### How a disk becomes available

A copy of a disk contains the original volume ID, document IDs and revisions. Those numbers describe the stored data. They cannot tell two copies apart. The current paired source build checks the drive separately from its contents.

1. **Host file.** The [launcher](../../tools/pairing.py) checks the file against the workspace record. Only a recognized image gets the expected virtual drive serial. The record names its own file too, so one that [came back from a backup](../design/decisions.md#a-record-that-was-restored) vouches for no disk. A newly unpacked kit first gets [its own volume ID and serial](../design/decisions.md#setting-up-an-unpacked-kit), so two copies of one ZIP never accept each other’s disk. The published v0.1.0 ZIP predates both. See [workspace files and recovery](../guides/storage.md#workspace-files-and-recovery).
2. **Drive.** On paired Q35, [init](../../user/init/storage.odin) considers up to three supported data controllers. Each [block driver](../../user/block/main.odin) checks identity, capacity and the [expected layout and allowed range](10-devices-and-drivers.md#block-command-authority) before accepting requests. One controller can hold several of the volumes. Init requires one match for each volume and a definite answer from every candidate. A newer revision on another disk gives it no preference.
3. **Volume.** The [provider](../../user/filesystem/disk.odin) checks the expected volume and mounts its metadata. Init routes each collection to the provider with the bound volume ID. An unavailable disk leaves its collections offline. The separate `@temporary` provider can still serve requests.

A guest sees the serial supplied by its host. This is a way to recognize the expected drive in a trusted VM. It cannot authenticate a device or prove that a backup contains the latest work. [ADR 126](../design/decisions.md#126--bind-storage-to-the-selected-installation) describes the remaining requirements for replacements and restores.

### Choosing an unrecognized disk

When startup leaves a disk out, the desktop still starts and `storage` says so. `storage use` lists the disks it can see. For each it shows the size, the number of saves and the end of the serial, or a reason such as `wrong size`, `older format` or `another installation`. If more than one can be used, type its number and Enter. It then describes that disk, warns that it may be an older or different copy and that saves change it, and waits for `yes` and Enter. Esc, any other key, Ctrl+C or no answer changes nothing.

The answer counts only for the disk as it was shown. The driver reads it again and refuses if anything changed. The capacity, layout, format and volume must match the installation’s own record. A workspace without a recorded size cannot select a disk. An older one can be [recorded first](#recording-an-older-workspace). The choice lasts for one boot, so the next boot asks again unless you [keep the disk](#keeping-a-chosen-disk). A machine whose disk was left out can be shut down normally, because nothing used that disk.

**In a VM.** The packaged launcher attaches an unrecognized image so that no write reaches its file. After your `yes`, Zosimos compares the disk again and asks the [launcher](../../tools/release.py) to end that protection. The launcher checks that the file has the recorded size and has not changed or been replaced since the VM started. It also [moves the workspace record to a new file](../design/decisions.md#before-a-disk-is-used-for-one-boot) wherever a folder restored later could otherwise open its older disk without a question. It then switches the running VM to the file. Zosimos compares once more and brings the disk online. Saves now go into the file you chose. No copy is made.

| Message after `yes` | Meaning | What to do |
|---|---|---|
| `In use for this boot. Check with storage.` | The disk is online. | Carry on. |
| `The disk changed. It was not used.` | It no longer matches what you saw. | Use `storage use` again. |
| `The VM did not unlock this disk.` | The launcher does not know this disk, cannot unlock it or cannot store the workspace record first. The file is unchanged. | Read what the launcher says. If its disk is full or write-protected, solve that and use `storage use` again. Otherwise check which disk you picked. |
| `Its file changed outside Zosimos. Not used.` | Something on the host changed or replaced the file. | Shut down and start again. |
| `The VM did not confirm. Disk not used.` | No answer came, or the switch did not finish. Nothing was saved to the disk. | Shut down before you try again. |
| `Not enough memory. Close programs, retry.` | The disk was unlocked but its service could not start. | Close a program and use `storage use` again. |

### Keeping a chosen disk

Once a disk is in use you can look at its files and start its applications. If it is the right one, `storage keep` makes it the disk that opens by itself. The question names the disk and says what it is to this system:

| The question says | Situation |
|---|---|
| `This system already used this disk. Its last session did not end normally.` | Your own disk after a crash or a forced stop. |
| `This system already used this disk. It may have been changed or restored since then.` | Your own disk, but something on the host wrote to it, or the workspace record was restored or is from an earlier version. The launcher says which. |
| `It replaces the disk recorded before. That one stays as it is but no longer opens.` | Another disk or a restored copy takes over. |
| `No disk is recorded for this system yet.` | The first one. |

After `yes` the change is pending. **It takes effect only when Zosimos itself shuts down or restarts**, because only then is every save known to be on the disk. A crash, a closed window or a forced stop leaves everything as it was, and the next start asks again. Until then:

- `storage keep` shows that the change is pending, from either main terminal.
- `storage keep --cancel` drops it. The disk stays in use for this boot and your saves are not affected.
- `storage use` alone never makes a disk permanent. The disk recorded before still opens by itself if you put it back unchanged.

Keeping a disk copies, merges and deletes nothing. Its documents and application registrations are the ones already on it. The disk recorded before is not opened or changed. To go back, put its file in place again, choose it with `storage use` and keep it.

In a VM the launcher does the recording. It checks once more that the file is the one you chose, then replaces the workspace record in one step and prints the result. If the file was moved, replaced or resized, the drive reported an error, or the record cannot be written, the earlier record stays and the launcher says why. Documents saved during the session remain in the file you chose.

| Message | Meaning |
|---|---|
| `Choose a disk first with storage use.` | A disk was left out at startup and none is in use yet. |
| `No disk was chosen for this boot.` | The disk in use already opens by itself. |
| `Its file was moved or replaced meanwhile.` | The launcher no longer finds the chosen file under its name. |
| `The VM did not answer. This disk may not be kept.` | The launcher is gone or busy. Ask again with `storage keep`. |
| `The VM did not answer. This disk may still be kept.` | The same after `storage keep --cancel`. Check with `storage keep` before you shut down. |
| `The VM cannot keep this disk.` | The workspace record is damaged, or the host filesystem cannot identify files. The launcher says which. |
| `This disk stopped. It will not be kept.` | Its driver no longer answers. |

### Recording an older workspace

v0.1.0 and the source builds after it did not record which file is a workspace’s disk. This version starts such a workspace without its disk, and the launcher prints the command that can change that. Close Zosimos first and run it from the source checkout:

```sh
python3 tools/storage.py --folder FOLDER record
```

It checks every disk, then shows the folder, each disk’s block count, last change, collections, some document names and installed applications. Type `yes` to record them. Anything else changes nothing. **It cannot tell whether this is your latest copy.** If you are unsure, cancel and use the `export` command it prints to look at the documents first.

Recording writes `pairing.json` and adds sizes and serials to `mounts.json`. The disks stay as they are, byte for byte. The workspace then opens by itself. The version you used before still opens it too. If that version changes a disk, this one asks about it at the next start.

| The command says | What to do |
|---|---|
| `already has its disk records` | Nothing to record. In the paired desktop, `storage use` chooses a disk that stays offline. |
| `damaged or incomplete`, or that `pairing.json` is `not from an unfinished attempt` | Restore `mounts.json` and `pairing.json` together from one backup. The disk then still [waits for your choice](#choosing-an-unrecognized-disk). |
| `belongs to another workspace` | Put the original disk back. |
| `has 45 blocks` or another unusual size | Only 4,096 and 4,098 blocks are supported. Use `export`, or keep the version that made the disk. |
| `the disk format from before v0.1.0` | [Make a converted copy](../guides/storage.md#convert-a-workspace-from-before-v010) and record that one. |
| `written by a newer version` | Use that version. |
| `holds no Zosimos volume` | Put the right file back. |
| `is damaged` | Restore a backup of the whole workspace. |
| `has a damaged document or app` | Export the intact documents, or restore a backup. |
| `gives files no lasting identity` | Move the workspace to ext4, XFS or Btrfs. |
| `while you were asked` | Something changed a file. Find out what, then run the command again. |
| `recording did not finish` | Run the same command again. It accepts only the same files. |

A move that v0.1.0 left unfinished stays unfinished. The workspace does not start until you [finish it](../guides/storage.md#move-a-collection-to-another-disk). An extracted v0.1.0 kit has its own launcher, `run.py`. Starting this version in that folder replaces `boot.img`, and `run.py` then keeps the disk offline until you put back `boot.img` from the original ZIP.

### How a session ends

The table describes what happens to each disk. The host launcher's exit status alone cannot confirm a guest shutdown, a saved file or a request to keep a disk. If its output is unavailable, you can miss the reason a disk stayed protected. Check the [launcher messages](../guides/getting-started.md#restart-and-shut-down) and verify the disk at the next start.

A saved document marked `durable` survives every row. Unsaved work and `@temporary` do not.

| Ending | What happens | Recognized disk at the next start | Chosen disk at the next start |
|---|---|---|---|
| `shutdown` | The VM exits. The launcher does not start another. | Recognized | Asks again. [Recognized](#keeping-a-chosen-disk) if you kept it |
| `reboot` | Zosimos restarts in the same VM. After a disk was chosen, that VM exits and the launcher opens a new one with the disk protected, or in use if you kept it. | Recognized | Asks again. [Recognized](#keeping-a-chosen-disk) if you kept it |
| Closing QEMU’s own GTK window during normal use | QEMU exits normally without a Zosimos shutdown. | Recognized | Asks again |
| Vulkan or Zosimos GTK window closed or lost | The close button shows advice. If the window process ends, the launcher pauses the VM and reconnects. It lifts this pause on confirmed guest display failure so a save can continue. | Same session | Same session |
| Confirmed kernel or essential service stop, unexpected restart | The warning survives a replacement window. End the interrupted session manually. Never infer save completion from the last frame. | Offline until chosen | Asks again |
| VM crash or forced stop | The launcher reports that the VM stopped without a shutdown. | Offline until chosen | Asks again |
| Launcher killed | The VM keeps running. A disk already in use stays usable. An unrecognized one can no longer be chosen. A reboot after a choice ends the VM. | Offline until chosen | Asks again |

If the new VM cannot start after a `reboot`, the launcher says so and exits. The disk is then closed and protected, and holds every durable save.

### Boot record and host tools

The [builder](../../tools/storage.py) turns the host inventory into a binary `mounts` member of the boot archive. Its [current layout](../../shared/storage/block.odin) is **version 3, 552 bytes**. This version is independent of the v1 filesystem format.

| Bytes | Contents |
|---|---|
| 0–7 | Version as a little-endian 64-bit word |
| 8–31 | Three volume IDs, zero for an unused entry |
| 32–71 | Volume ID for each of `home`, `documents`, `projects`, `downloads` and `archive`, in that order |
| 72–167 | Three ranges, each with medium size, first block, block count and rights. Sizes and offsets use 4 KiB blocks. Rights are 1 for read or 3 for read and write. |
| 168–431 | Three 88-byte drive identities. Each contains a kind, child selector, serial, model, padding and a 16-byte namespace identifier field. |
| 432–551 | Three 40-byte layout records. Each specifies a layout kind and space for the disk and partition identifiers. |

Normal workspaces use a raw data image. A [separate diagnostic](../../tools/test_drives.py) describes a volume inside a GUID partition table (GPT). The partition tells the driver where the volume can be. The filesystem still has to check what is stored there.

A missing `mounts` member selects RAM storage on images that include the filesystem. An incompatible record names no drive. Disk collections stay unavailable and startup reports an unrecorded disk (CF). A volume in a later format is refused without being changed. Rebuild the boot bundle and its programs together.

**Provisioning** with [`tools/storage.py`](../../tools/storage.py):

| Command | Effect |
|---|---|
| `make storage-init DRIVES="hdd ssd nvme-ssd"` | Create one to three images of the given kinds (`virtio`, `hdd`, `ssd`, `nvme-ssd`) with fresh volume IDs and record bindings in `mounts.json`. Refuses to replace existing images. |
| `python3 tools/storage.py --policy policy.json create …` | The same with custom preference orders and an optional pin |
| `python3 tools/storage.py status` | Show volumes, kinds and bindings |
| `python3 tools/storage.py import HOSTDIR @collection/path` | Copy a host tree into a stopped volume. [Sets up](../guides/storage.md#set-up-back-up-and-repair-a-kit) an unused kit first |
| `python3 tools/storage.py export @collection/path HOSTDIR` | Copy a tree out. Damage elsewhere on the disk does not prevent it. |
| `python3 tools/storage.py --disk FILE export @collection NEW_FOLDER` | Export from a disk file alone, without its workspace. The file is only read |
| `python3 tools/storage.py record` | [Record the disks](#recording-an-older-workspace) of a workspace from an older version, after a question |
| `python3 tools/storage.py migrate @collection TARGET_ID` | Move a collection to another disk while the workspace is stopped. Repeating it is safe |
| `python3 tools/storage.py export @collection NEW_FOLDER --volume ID` | Export from a particular disk, for example the originals of a moved collection |
| `python3 tools/volume.py check IMAGE`, `list IMAGE` | Verify or list an image |

**Placement policy** for new bindings ([ADR 025](../design/decisions.md#025--publish-complete-saves-and-preserve-volume-bindings)): work collections (`home`, `documents`, `projects`, `downloads`) prefer NVMe SSD, SATA SSD, HDD, then unknown. `archive` prefers HDD, NVMe SSD, SATA SSD, then unknown. Ties go to the lowest volume ID. Virtio disks count as unknown media. Policies can override the order or pin a group to one volume. Changes apply only to new bindings.

**QEMU devices.** By default each data image is attached at PCI slot 5 + *i* as `virtio-blk-pci`, an ICH9 AHCI controller with an `ide-hd` (rotation rate 1 for SSD, 7200 for HDD), or an `nvme` device. The workspace holds an exclusive lock while QEMU runs or an offline operation is in progress.

**[Moving a collection](../guides/storage.md#move-a-collection-to-another-disk)** never writes to the disks in use. [The tool](../../tools/migrate.py) copies the target disk into a new file, adds the collection in one published generation, syncs and checks it, and closes its record in `pairing.json`. One atomic replacement of `mounts.json` then switches the file name and the binding together. Before it the old files count, after it the new one. Afterwards the replaced file is removed, but only if it is still exactly the recorded one. The new file keeps the volume ID, the recorded serial, the capacity and every object of the old one. Moved objects get new IDs, and the source keeps its tree.

## 14.9 Failure behaviour

| Failure | Behaviour |
|---|---|
| Provider fault | Init restarts it up to three times. Every old session and root is Closed. A RAM provider starts empty. A replacement disk provider reconnects to its driver and attempts to mount the volume. |
| Fourth provider fault | The affected collections show `restart limit reached` for this boot. Other volumes still work. Only [confirmed retirement of the dedicated temporary provider](../design/decisions.md#080--allow-guest-power-after-confirmed-temporary-provider-retirement) permits a missing barrier during reboot or shutdown. |
| Lost commit reply | Reconcile by reopening and checking revision and token. |
| Document verification fails during mount | A failed read or a repeated checksum mismatch can mark the document damaged and make the volume read-only. Verified siblings remain readable. |
| Late read during mount | Metadata recovery or a read-only mount can succeed while the [driver still holds a late completion](10-devices-and-drivers.md#block-command-authority). Later reads can fail even when `info` shows the saved revision. A failed flush prevents guest shutdown and reboot. |
| Replacement fails to mount | The [provider](../../user/filesystem/main.odin) can stay alive and offline. [Init](../../user/init/storage.odin) restarts an exited provider only. The affected collections stay unavailable and the [storage check](../../user/filesystem/power.odin) prevents shutdown and reboot, because a provider has run. |
| Invalid metadata | The volume does not mount and its collections are offline. |
| Driver fault | Every volume behind that controller stays offline until reboot. DMA pages are quarantined. Volumes behind other controllers keep working. |
| One drive fails behind a shared controller | [Its volumes go out of service](10-devices-and-drivers.md#block-command-authority). The other drives continue if the failed one has stopped using the driver’s memory. |
| Missing image | Its collections show `offline`. Other volumes work. [Reboot and shutdown](../design/decisions.md#078--require-a-live-storage-barrier-before-guest-power-changes) leave it out and ask before `@temporary` is lost. |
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
| [188 · Incremental revisions](../design/decisions.md#188--pursue-atomic-incremental-file-revisions) | Reuse unchanged extents and publish changes atomically. Allow recovery of verified ranges with explicit gaps. | Long-term direction |

A successful record decode is a local check only. A future volume reader must still verify root membership, ID uniqueness, parent relationships, cycles, allocation ownership and tree references before mounting. Inline file contents, extent demotion and v1-to-v2 conversion are open. Filesystem v2 is post-MVP.
