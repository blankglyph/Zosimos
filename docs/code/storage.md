# Native storage v1

[Using the shell](../guides/storage.md) · [Namespace decision](../design/decisions.md#021--resolve-names-from-granted-collections) · [Storage tests](../manual/16-testing.md#164-storage-scenarios)

```text
                         init
           named roots, launcher, supervision
                  | resolve or delegate
        shell / workspace → files (utility or editor)
                  |                 |
                  +--- direct IPC --+
                   |               |
         filesystem per disk   temporary filesystem
                   |               |
          4 KiB exchange page      RAM
                   |
         block service per device
            /       |        \
        virtio     AHCI      NVMe
```

## Access and lifetime

[Init](../../user/init/storage.odin) reads the boot archive’s optional [`mounts` record](../manual/14-storage.md#boot-record-and-host-tools). Version 3 records three volume IDs, five collection bindings, three bounded ranges and the expected drive identities. Only a boot without a mount record selects the all-RAM profile. An incompatible record cannot grant disk access.

Init retains the driver and provider controls. It derives each authorized collection endpoint on demand and watches the provider control itself. The kernel marks that control ready only after the provider has exited. Init then collects the completion, which alone permits a restart. Unknown names yield `NOT_FOUND`. A known collection with no live provider yields `OFFLINE`. After the last attempt, a slot with no control returns `RESTART_LIMIT` for the rest of this boot. This result alone cannot distinguish a failed final launch from a collected exit. These are init results. The on-disk format and provider message layout are unchanged. See [storage limits](../manual/14-storage.md#1410-limits).

The shell calls init method 5 with a label on its `os.collections` grant. The [shell](../../user/shell/paths.odin) starts explicit paths at the chosen binding and relative paths at the retained directory. It opens each named component directly at its provider. Workspaces receive private named endpoints. The [file utility](../../user/files/main.odin) receives grants selected by command. The editor starts with one document or pending name, input, output and the shell’s [Save As endpoint](abi.md#graphical-terminal-io). A directory manager can mutate direct children. Treat that grant as broader authority than an individual file.

A [provider](../../user/filesystem/main.odin) uses a distinct method per live session. The kernel checks the endpoint and method before delivery. The provider's session selects the actual object and rights. Closing a copy leaves other copies valid. Copies share a cursor or in-progress edit. Independent opens have independent sessions. Release watches reclaim the session and any reserved extent after the last external copy disappears. A provider fault invalidates old grants. Init allows three restarts per provider. A fresh RAM instance starts empty.

## Document editing

The [editor](../../user/files/editor.odin) keeps the original bytes and an independent [draft](../../user/files/draft.odin) locally. For an existing document on open or reload, Stat supplies the length and revision. Each Read uses that revision and copies out of the shared reply page before the next call. Validate the complete candidate before changing either buffer. Navigation and typing need no storage calls.

An unchanged Ctrl+S exits locally for an existing document. A new draft starts without a storage read. Ctrl+S publishes it even if empty. Ctrl+R cannot acquire a competing file.

The [save loop](../../user/files/saving.odin) freezes a separate snapshot and asks the launching shell to begin replacement on the selected grant. Keep those bytes immutable through the last reply. Wait on input and the current `tx.request` together. On readiness, `fs.advance_replace(&tx)` collects one reply and updates the handle. At zero, check `tx.status` before using `tx.info`. The [replacement code](../../shared/storage/replacement.odin) shares Begin, 456-byte writes, Commit and failed-write cleanup with blocking `fs.replace`. Only one request occupies the task’s slot at a time. Other IPC can reuse the message page.

[Responsive saving](../design/decisions.md#072--keep-the-editor-responsive-during-publication) shows progress after 100 ms or on input. Handle fresh keys before deciding to close. If the user continued editing, use the confirmed snapshot and revision as the next base and leave the draft and caret in place. A definite failure leaves the previous base and draft available. With an unresolved receipt Ctrl+S requests another check while preserving the submitted snapshot. Only a separate action after confirmation or proven absence can write. Save As can supersede that receipt. Inspect any earlier uncertain destination separately. See [ADR 025](../design/decisions.md#025--publish-complete-saves-and-preserve-volume-bindings).

## Protocol

[Directory enumeration](../../shared/storage/listing.odin) starts with `fs.list(parent, prefix, suffix, directories, guard)` or unfiltered `fs.open(parent, .List)`. List carries up to 255 combined filter bytes. `offset` splits prefix from suffix and `directory` selects folders only. Next sends the expected number of entries already delivered in `offset`. The reply echoes that offset and carries the directory revision, page record count in `length` and token 1 for more or 2 for end. Each record is a one-byte name length, a one-byte directory flag and the complete UTF-8 name. Only a final page can be empty. Ancestry cursors retain their separate single-component Next operation.

Use one `fs.Listing{cursor=cursor}` per scan. `fs.next_entry(&entries, guard)` returns the name, directory flag and status. Names remain valid across unrelated IPC until the next page. Only a validated end becomes NOT_FOUND. Close the cursor after completion or any failure.

[Wire definitions](../../shared/storage/protocol.odin) and [client helpers](../../shared/storage/client.odin) are independent of the [disk engine](../../shared/store/volume.odin). On x86-64 the first 56 bytes of the IPC payload are a little-endian header. A version byte, action byte, three Boolean bytes for writable, directory and durable, and three zero bytes precede six 64-bit fields for offset, length, revision, object ID, volume ID and token. At most 456 bytes follow. The decoder rejects unknown versions, operations, invalid flags, reserved bits and malformed lengths. Clients and providers use wire version 11. The v1 layout permits [private seals](#private-seals) and [installation records](#installation-records). Use matching tools and providers, including after a reboot.

| Grant | Requests | Reply and limits |
|---|---|---|
| Stage factory | Prepare_Stage (29) | Empty request. Return a private stage with value replies. |
| Private stage | Begin, Write, Seal (30), Discard | Bind one digest and size, copy in order and verify stored pages. Only a complete seal becomes a read-only document. |
| Install factory | Prepare_Install (31) | Open one install session. |
| Install session | Plan (32), Approve (42), Begin, Write, Seal, Discard, Register (33) | Require approval for a changed build, verify the matching seal, then publish the complete registration. |
| Registry factory | Inventory (34), Prune_Access (36) | Return a read cursor or a separate one-shot cleanup grant. |
| Inventory | Next, Lookup (35) | One 432-byte record in the reply. Use a 16-byte application UUID for Lookup. A volume generation change invalidates this cursor. |
| Removal factory | Prepare_Uninstall (40), Inventory (34) | Create a removal session or a fresh reconciliation cursor. |
| Removal session | Plan (32), Uninstall (41) | Select one exact registration, then consume its token to remove that revision. |
| Cleanup | Prune (37) | Remove unreachable seals in one commit and return their count in length. |
| Loader factory | Select_Command (38) | Exact command bytes. Return a read-only lease on the registered active seal. |
| Selected document | Selected (39), Stat, Read | Selected returns the bound registration and seal description or a conflict after replacement. |
| Collection | Open, Directory, Make, Inspect, Manage, List, View, Reopen | A new handle. View derives a restricted collection. Reopen matches a durable volume and child ID under the granted parent. |
| Collection | Locate (24) | Supply the directory’s volume ID, durability and object ID. Return a value-only ancestry cursor if it belongs to the granted tree. |
| Ancestry cursor | Next | Yield names from the selected directory up to, but excluding, the granted root. NOT_FOUND ends the scan. A publication invalidates it with CONFLICT. |
| Collection | Ascend (25) | Same identity fields, plus a positive step count in offset. Return a directory grant at that ancestor. AT_ROOT rejects crossing the boundary. |
| Writable collection | Move_From (26), Move_To (27) | Supply one child name and set writable. Return a source grant bound to the current entry or a destination grant bound to a vacant name. |
| Move source | Move (28) | Empty body and no other header fields. Offer exactly one live move destination at this provider. Success consumes both sessions. |
| Writable collection | Prepare_Create (22) | Request writable access, the directory flag and one name. Returns a value-reply session without changing the collection. |
| Pending directory | Apply_Create (23) | Consume the attempt and create the directory exclusively. The grant ends without granting directory access. |
| Fresh writable root | Recover_Save (44) | [Check an interrupted editor save](#editor-save-recovery) and return a restricted grant. |
| Pending document | Begin, Begin_Save (43), Write, Commit, Discard | Expect revision 0. Only a successful Commit publishes the entry and converts this session into a writable document. |
| Metadata | Stat | Name, type, identity, revision, size and save token. |
| Cursor | Next, Stat, Capabilities | Stat reports effective write access on the source grant. Next returns a page of name and type records with an explicit end flag. Changing membership invalidates the cursor. Capabilities uses length for total blocks, offset for free blocks, ID for transport and token bits 1, 2 and 4 for staging, reopening and flush. |
| Manager | Rename, Remove | Requires the current ID and revision of a direct child. Rename stays in this directory. Remove rejects nonempty directories. |
| Document | Stat, Read | Offset reads require an expected revision. A read may stop at a block boundary. Returned byte views expire with the next IPC. |
| Writable document | Begin, Begin_Save (43), Write, Commit, Discard | Begin selects replacement length and expected revision. Sequential writes must fill that length. Commit checks the revision again. Discard releases the reservation. |

[Directory navigation](../design/decisions.md#069--keep-the-working-directory-by-grant) uses the live binding as authority. The provider checks the directory chain in its current index before releasing a name or ancestor. A missing, foreign or outside object yields NOT_FOUND. Derived grants inherit the binding’s withdrawal group. Locate exposes no other operations, and Ascend cannot widen access. The shell queries the working grant through List and Stat and drops that cursor before requesting ancestry. It buffers up to 1,024 bytes for `pwd` and discards incomplete results. Each provider call during shell preparation uses the current operation ticket on the grid.

For [local moves](../design/decisions.md#070--move-documents-atomically-within-a-volume), open the two selections through the appropriate writable parents. They expose neither Stat nor general directory operations. The [worker](../../user/files/main.odin) uses `fs.move(source, target)` to send a synchronous CALL with a destination offer. The [service](../../user/filesystem/main.odin) checks the incoming method, authenticates the offer using `rt.accept_local(abi.REPLY_VALUE)` and checks both session roles. It never calls an offered endpoint. A pair of IDs in a request cannot authorize a move.

The source binds parent, name, object and revision. The target binds parent and name. No mutation occurs until the [store](../../shared/store/session.odin) rechecks both and publishes one metadata bank and both of its roots. A changed source gives CONFLICT and a competing destination gives EXISTS. A move between different parents is limited to documents. The directory revision advances once per affected parent. All copies of each consumed grant lose their move authority. The client reports MOVE_UNCERTAIN if publication or acknowledgement is uncertain. Check both paths before any retry.

For [Save As](../design/decisions.md#071--let-the-shell-authorize-save-as), the editor calls [`rt.choose_document`](../../shared/native/save_as.odin). The shell reads the literal path from its own picker, resolves the parent under the current workspace and prepares a new document. The editor reactivates the reader, then uses the new grant with revision zero. On confirmed success with further edits the editor closes its old grant and continues through the newly published document grant. On refusal it closes the attempted grant and retains the original grant and base revision. Keep uncertainty about an earlier save visible after a successful rescue.

For [first publication](../design/decisions.md#068--publish-new-documents-on-first-save), call `fs.prepare_create(parent, key, false)` and pass the result to `fs.replace(grant, 0, data, guard=grant)`. The [shell](../../user/shell/namespace.odin) labels this grant `creation` for write and edit or `new-file` for single-document copy and cross-volume relocation. The [file tool](../../user/files/main.odin) streams copies with Begin, Write and Commit. Clones share one session and its withdrawal group. No pending grant permits Stat of the parent, name substitution or reading the winner.

The provider rechecks parent identity and name availability at Begin and Commit. A successful first Commit creates revision 1 and increments the parent revision once. A definite publication refusal releases the payload pages. Discard or final release abandons uncommitted bytes. No directory entry exists for that attempt. A pending grant can retry the same name after a definite refusal. A successful commit consumes creation authority across every copy.

`ENDPOINT_INFO` distinguishes handle and value results. The [provider implementation](../../shared/store/session.odin) also checks the session kind for every operation. Names are byte-exact, case-sensitive UTF-8 with 1–255 bytes. NUL, slash, dot and dot-dot are invalid. Shell quoting and traversal are separate from this protocol.

Storage-specific errors cover conflict, duplicate name, nonempty directory, I/O failure, wrong type, unavailable provider, corruption and uncertain publication. See `error_text` for the mapping. An uncertain first publication may have no known object ID. Inspect the name through a separately authorized parent and avoid blind retry. For an existing object with an uncertain or missing reply, acquire a new parent grant and use `reopen(parent, volume, id)`. Check the revision and a caller-chosen unique commit token. The current token only describes the latest revision. A later writer can supersede the evidence. The high bit is reserved for provider-issued save tokens.

## Editor save recovery

On the grid the shell offers a [private receipt](abi.md#graphical-terminal-io) to the terminal before replying to Begin_Save. The editor activates the receipt after collecting the writer and waits for the session to acknowledge it before submitting the first write or empty commit. An undelivered writer leaves the current receipt and any earlier warning unchanged. The session stores no storage handles. On [draft recovery](../design/decisions.md#079--keep-a-private-recovery-copy-in-each-terminal), the shell can perform the same check using independent authority. It closes the resulting grant locally and returns only a verdict. A matching publication proves the fate of the submitted snapshot, even when the recovered text includes later edits. No check authorizes writing again.

[Begin_Save](../../shared/store/save.odin) accepts the base revision and length. Its receipt includes the volume, durable flag, collection root in offset, and the selected object ID. Revision zero identifies a pending creation with the parent ID and leaf bytes. Durable saves receive a unique token. The [shell](../../user/shell/save_recovery.odin) keeps this evidence for the editor job. The private Save As protocol uses version 2. Each choice replaces the inactive slot, so an unsuccessful copy cannot displace the current grant. No recovery request from the editor contains a locator or token.

Recover_Save checks the shell's saved evidence under a fresh writable root. The shell keeps one receipt across unsuccessful checks of up to three seconds each. A live check returns one document or pending creation grant with the current metadata. A restored draft receives only a verdict. Retire the receipt only after successful reply delivery or replacement by a new writer. Keep the earlier immutable snapshot until Begin succeeds, including when the destination has no space. The private SAVE_UNCHECKABLE reply suppresses further checks when this picker lacks an independent root or usable receipt. An exact match requires a new device flush. The unchanged base permits a user retry. A missing creation qualifies only if the allocation watermark rules out publication followed by removal. On a conflict, timeout or unavailable authority the draft stays editable. See [ADR 077](../design/decisions.md#077--reconcile-interrupted-editor-saves).

## Private seals

[ADR 027](../design/decisions.md#private-staging-and-sealing) separates the [staging worker](../../user/appstage/main.odin) from the [provider](../../shared/store/stage.odin). On a persistent boot only the supervised shells receive `os.stage.v1`. Init resolves this endpoint to the current home provider's stage factory. Its method lies outside the six collection methods. A top-level shell obtains one attempt and closes the factory before launching the worker with output, the read-only source and the attempt.

1. **Begin** sends the full package length and a 32-byte SHA-256 after the worker has independently validated the document. A fresh attempt reserves a contiguous run of free blocks. An existing digest of the same length returns its ID instead. The existing object stays immutable and still needs verification.
2. **Write** takes the next offset and at most 456 bytes. The worker reads the same source revision, copies each reply before reusing the IPC page and checks the source again before sealing. No writes are possible once the declared length is reached. A stage denies ordinary Commit, Stat and Read.
3. **Seal** takes the next verification offset starting at zero. Flush a fresh extent before the first read. Read back one 4 KiB page per request and hash exactly the declared bytes. Return the next offset. The final request checks the digest, rechecks uniqueness and capacity, then publishes through the ordinary two-barrier metadata transaction. Existing matches skip allocation and publication. Return the durable volume, object ID, revision, length and token. All copies of the successful session now share read-only access.
4. **Abandonment** before publication leaves no reachable object. Discard or final release unpins the extent. If an acknowledgement is lost, retry the same verified digest after recovery. Concurrent publishers cannot create duplicate seals.

A seal is a nonempty document outside the five root slots. Its parent is zero, its key is the 64 lowercase hex digits of the digest, its revision is one and its token equals its fresh object ID. The private entry has no collection parent. Free-slot lookup is separate from object lookup, which always rejects ID zero. The provider counts its extent and table slot but cannot reach it through ordinary lookup, reopen, move or management grants. The [offline tools](../../tools/volume.py) exclude it from ordinary paths and verify its digest separately. Mount also checks its SHA-256 while checking content checksums. A volume from before the protected metadata layout has to be [converted offline](../guides/storage.md#convert-a-workspace-from-before-v010) first.

## Installation records

On persistent boots, init gives the main shell an independent `os.install.v1` route. The [installer](../../user/appstage/registration.odin) offers a lifetime endpoint and one checked candidate to the [shell](../../user/shell/install.odin) over a private `install-review` grant. The shell submits the selector to init to check for a boot-index conflict and obtain the home provider's installation factory. An empty selector requests the registry factory. The shell passes only an inventory cursor or a cleanup session to the worker for `apps` or `apps --prune`.

**Plan.** The [312-byte candidate](../../shared/storage/registration.odin) holds application UUID, complete package digest, ABI, requested grants and counted selector. Plan accepts no flags. The reply gives volume, current registration object ID and revision (both zero if absent), target revision in offset and operation token. The four provider attempts in a boot issue disjoint token sequences. Init passes the attempt number in byte 503 of the private startup data, before the eight-byte volume identity. Each token is greater than the previous issue and the durable next-ID bound. Committing advances that bound beyond the token. IDs can skip values. An identical retry retains the existing token and revision.

**Approve.** First installs and identical retries advance directly to staging. For replacements, Plan returns the current 432-byte registration in the body. The session holds the candidate without reserving space. After [confirmation](../design/decisions.md#075--bind-update-approval-to-the-exact-build), the shell echoes the plan header with action Approve and the exact candidate bytes. The provider consumes the attempt and rechecks the original registration and command. Only a successful match permits staging. The shell transfers this session to the worker, keeping input and the factory private. Subsequent worker requests can only obtain inventory for recovery.

**Seal and register.** The worker rechecks the open source document after confirmation, after copying and before registering the replacement. Begin checks the planned digest and reserves a separate free record page before any new payload writes. A successful install seal permits Register with the planned token on that same session. A standalone stage never gains this permission. The [store](../../shared/store/registration.odin) rechecks the expected object and revision, the command and the exact seal. It writes one new record page before the ordinary bank and root barriers. The reply contains the complete record. A definite refusal leaves the old registration intact. After an unknown result, obtain a fresh inventory session and check Lookup on the expected volume before reporting the outcome.

**Disk layout.** A registration occupies a private non-directory entry under parent zero named `reg.` followed by the 32 lowercase hexadecimal digits of the application UUID. The entry's object ID, revision and token match the record. The little-endian record occupies 432 bytes of one block, with a v1 content checksum over those bytes.

| Byte offset | Contents |
|---|---|
| 0 | Eight bytes of magic, ASCII `NREG`, version 1 and three zero bytes |
| 8 | Seven 64-bit values for volume, registration object, revision, token, active seal, rollback seal or zero, and local owner |
| 64 | Installation UUID, then 32-byte previous digest or zeros |
| 112 | Personal scope, manual updates, unpinned and five reserved zero bytes |
| 120 | Full candidate for the active build |

The installation UUID takes 16 bytes from SHA-256 of ASCII `Zosimos installation v1` and the original volume and registration IDs as little-endian 64-bit integers, with UUID version 8 and variant bits set. The one-volume prototype preserves both IDs on update. They identify a record without authenticating its publisher.

**Recovery and cleanup.** Validate the selected generation's records and referenced seals before serving requests. Keep at most 125 records in memory on a v1 volume with 251 non-root entries. Each personal product requires a distinct registration and at least one sealed package containing its UUID. Damaged private data disables registry use and writes. Healthy ordinary files remain readable. No scan synthesizes records from seals.

The provider holds one lease per live seal binding, shared by endpoint copies. Existing seals acquire the lease before readback. New seals acquire it at publication. Final release or consumption of the registration session drops it. Prune combines these leases with active and previous seal IDs and a fresh snapshot of [live commands](#installed-command-selection). The same serialized request publishes removal of the remaining seals. Uncommitted extents stay pinned outside this set. A failed barrier stops allocation until a fresh mount.

## Installed command selection

The [main shell](../../user/shell/operation.odin) offers its execution ticket on `os.prepare.v1` after a boot lookup miss. Init authenticates the local method and starts a private [loader](../../user/appload/main.odin) with a home-volume lookup grant and one mapping endpoint. [Select_Command](../../shared/store/selection.odin) looks up a committed command and acquires the lease in the same provider turn. Selected accepts an empty body only on that lease. It checks the registration object, revision and active seal before returning the 432-byte registration. A stale selection fails even when the old seal remains readable.

The [private loading protocol](../../shared/protocol/loading.odin) has its own version 1. The plan carries the volume ID, seal ID and normalized image with zero source offsets. Data packets have an eight-byte header and at most 504 bytes. The factory requires consecutive offsets per segment, finishes one page at a time and zero-fills the remainder. A page with no file bytes takes a header alone. The worker must verify all package bytes and repeat Selected before sending Ready. Only the matching execution ticket can start the prepared image.

The [home provider](../../user/filesystem/main.odin) receives a private `live` endpoint from init on each start. During Prune or Uninstall it sends the wire version and checks the returned version and volume. [Init](../../user/init/loading.odin) reports the seal for each of the two command slots, or zero. The slot starts protecting the seal before the last Selected request and stops on abort or exact task exit. This overlaps the lease. If the provider restarts before that check, the old lease can no longer confirm selection. After the check, the slot alone suffices. Failed queries and unknown seal IDs block pruning. No process references are written to disk.

## Personal uninstall

Only persistent main shells receive `os.uninstall.v1`. For `apps --remove` or `apps --remove-id` the shell gives [the worker](../../user/appstage/uninstall.odin) output and this resolver. The resolver supplies neither installation nor general cleanup authority. The [provider](../../shared/store/uninstall.odin) accepts these requests in sequence.

1. **Prepare_Uninstall** returns a private session. **Plan** takes a counted command in the request body or a nonzero local registration object ID in the header with an empty body. It returns the 432-byte registration and puts volume, object ID, revision and a fresh operation token in the header. The record's own token identifies its publication.
2. **Uninstall** echoes these four header values with no body. Consume the plan once. Recheck the registered application, object, revision and build. Compute reachability from all other records, live task slots and local leases. Clear only the record and eligible active and rollback entries in the working bank. Publish both roots for the new generation, advance the durable counter past the token and then clear the in-memory slot. Return the number of freed seals in `length`. Ordinary directory entries, revisions and payloads are untouched.
3. **After uncertainty**, use Inventory and Lookup with the original application UUID and expected volume. Compare a surviving record in full. Report absence, unchanged state, a different record or an unknown outcome. No deletion marker or writable operation is required to check the result. A provider restart invalidates outstanding grants. Never reissue the write from the old selector.

## Volume and recovery

The [host image tools](../../tools/volume.py) and [guest store](../../shared/store/volume.odin) share [protected v1](../design/decisions.md#074--recover-the-latest-committed-metadata). Each 4 KiB root page contains the volume and generation, next object ID, block count, bank digest, twenty page checksums, physical root block and half of the bank’s XOR parity. Its own checksum covers the preceding 4,088 bytes. FNV-1a checks accidental damage. Images and bus-mastering drivers remain trusted inputs.

| Blocks | Contents |
|---|---|
| 0 and 1 | First root for even and odd generations respectively |
| 2–21 and 22–41 | Corresponding metadata banks, each with 256 fixed 320-byte entries |
| 42 and 43 | Second root for even and odd generations respectively |
| 44 onward | Public and private extents, one contiguous run per nonempty object |

The five reserved directory entries hold the standard roots. Object IDs increase until exhaustion. Reusing a table slot never recycles its ID within a valid volume history. A normal save reserves unused pages, writes the replacement, writes the inactive metadata bank and flushes. It then writes both roots for the bank, flushes again and reports success. Until publication the previous root still describes the old bytes. The next edit can reclaim obsolete pages. RAM uses the same algorithm with a no-op flush and explicitly volatile results.

Mount checks all four root pages before loading one bank. Each slot needs at least one valid record. Generation zero marks a checked empty slot. After an interrupted publication, two records in one slot can describe different generations. Use the highest generation, never a mix of parity fragments from different generations. Refuse conflicting descriptors for the same generation.

One missing root permits an intact bank. With both matching roots, reconstruct a single unreadable or damaged page by XORing the parity with the other nineteen pages. Recheck the page checksum, whole bank digest, names, parent chains, duplicates and extent ownership. Any unresolved metadata error stops attachment. [Recovery](../manual/14-storage.md#146-saving-durability-and-recovery) makes no disk writes. The next ordinary publication writes a fresh protected bank. The provider still checks every payload and restricts writes on damage while keeping healthy siblings readable.

## Verifying a document read

[Mount](../../shared/store/volume.odin) checks every payload before serving requests. During the existing whole-object FNV-1a pass it saves the running value after each non-final 4 KiB block, indexed by physical block. The first boundary is the initial seed and the last is the checksum in the committed entry. A single-block document needs no table lookup. At mount the provider can retry an object scan once on mismatch because it has no trusted interior boundaries yet. Recovery checks and decodes registration pages from the same read. Private seals still require a full SHA-256 match.

[Write](../../shared/store/session.odin) records the corresponding boundaries as each block of a pinned replacement is written. The old extent keeps its own boundaries. Only a complete published extent is reachable. Abandonment and later reallocation are safe because each new write fills every interior boundary it will use. The provider owns the table for the mount lifetime. Its [persistent and RAM backends](../../user/filesystem/main.odin) are mutually exclusive.

On a cache miss, `read_verified` hashes the logical bytes of the provider's private page from the preceding boundary and compares the result with the following one. The session caches that same page only after success. Later chunks of the same page and revision reuse it. The provider checks object health even on a cache hit.

A transfer failure returns IO. A checksum mismatch gets one fresh read. If the retry fails or still mismatches, an existing document returns CORRUPT and its volume becomes read-only, including for pending publications. A damaged private build also disables the registry. Failed verification of a new unpublished stage releases its reservations. The [editor](../../user/files/editor.odin) keeps the live draft, and a [copy](../../user/files/main.odin) stops before committing a partial destination.

## Guest power barrier

The [private quiesce endpoint](../../user/filesystem/power.odin) has its own method and accepts only the storage version byte. Once earlier requests finish, refuse unfinished staging, flush a durable device, publish readiness and return a temporary endpoint. The reply also carries [`Held`](../../shared/storage/protocol.odin): the storage version, the generation of the published root and the number of files and folders inside the collections. Keep requests out until the last copy disappears. If the caller times out, even a late successful reply releases the hold. [Init checks live readiness](../design/decisions.md#078--require-a-live-storage-barrier-before-guest-power-changes) before acting.

The [private power protocol](../../shared/protocol/supervision.odin) uses version 3. The [shell](../../user/shell/power.odin) first requests the temporary slot. A live provider returns a quiesce endpoint. The shell uses that endpoint last and keeps it until the command ends, because it closes with this instance of the provider. Init returns `STORAGE_UNUSED` for a volume whose provider never started during this boot. The shell then compares two `Held` replies [around its question](../design/decisions.md#078--require-a-live-storage-barrier-before-guest-power-changes). At the final request init checks every barrier itself. Only [init](../../user/init/power.odin) can return `TEMPORARY_RETIRED` for the dedicated RAM slot after collecting the last exit. The shell reports the loss before any disk barrier is held. Init checks the same evidence again at the platform request. The [exception](../design/decisions.md#080--allow-guest-power-after-confirmed-temporary-provider-retirement) leaves the filesystem wire format, kernel ABI and data volumes unchanged.

## Selecting an unrecognized drive

The [selection protocol](../../shared/protocol/choice.odin) uses six steps to bring a disk online and three more to [keep it](#keeping-a-chosen-drive). `List`, `Release` and `Finish` return values on one route. `Survey`, `Check` and `Use` return one endpoint each on another. After the question they work only in the order `Check`, `Release`, `Use`, `Finish`, for the terminal and command that began. The [shell](../../user/shell/choice.odin) waits for drives, so [init](../../user/init/choice.odin) never does.

- `Survey` lends the driver method [`BLOCK_SURVEY`](../../shared/storage/block.odin). The [driver](../../user/block/survey.odin) identifies the drive again, checks size and layout against its grant and [summarizes the volume](../../shared/store/summary.odin) without writing. It seals the reply with a hash of every field.
- `Check` records which terminal, drive and volume the user confirmed and lends one `BLOCK_CHECK` method. The driver surveys again and compares seals. On a match it declares a readiness that also contains the drive’s place behind its controller, and withdraws any earlier one. The place is an NVMe namespace, a SATA port counted from one or zero for a controller that is the drive. It tells the launcher which drive is meant and is not part of the drive’s identity.
- `Release` samples that readiness, then [asks the VM launcher](../../user/init/launcher.odin) once and looks for the answer on each later call without waiting. Only six consecutive bytes with this request’s token count. The shell gives up after five seconds. The [launcher](../../tools/release.py) gives up after three.
- `Use` lends one `BLOCK_ADMIT` method, only after a positive answer. The driver repeats the survey, compares seals and only then binds the normal range for that volume. It never rebinds a volume that a provider has used, and only its latest answer for a volume counts.
- `Finish` samples the driver’s readiness for that exact method before init reserves memory and starts the provider.

A driver offers at most eight drives. A drive that already serves another volume is reported as in use. A summary refuses a volume with both headers of one slot lost, as [mounting](../../shared/store/volume.odin) does. It counts contents only when the whole table verifies.

### Keeping a chosen drive

After `Finish`, init remembers which drive serves the volume and returns it in `List`. `Ask`, `Keep` and `Undo` must name exactly that drive. The [shell](../../user/shell/keep.odin) repeats a step until [init](../../user/init/choice.odin) has the launcher’s answer, as for `Release`. One request to the launcher runs at a time across both terminals, so another one gets BUSY.

The [launcher](../../tools/release.py) keeps the pending state. Init only remembers that someone asked, which tells `storage` to ask again. A lost answer leaves that mark set. The survey of a drive in use returns its identity without touching it. On SATA a new survey would stop the port.

Before the switch, the launcher calls [`Workspace.renew`](../../tools/pairing.py). It moves a verified record of this same file to a new file and keeps everything else in it. A record in doubt moves with every byte unchanged, so it stays in doubt. Whether the move happened is therefore told from the file, not from its contents. An error there refuses the request while the image is still protected.

The [launcher’s session](../../tools/mvp_vm.py) records a pending disk after QEMU has exited. It needs the kernel’s last byte (D3 or D4), QEMU’s matching reason and a clean `fsync` of the image. [`Workspace.keep`](../../tools/pairing.py) then checks that nobody changed the record meanwhile, checks the open file again and replaces the record. [`register`](../../tools/legacy.py) gives a workspace from an older version its first record. [`age`](../../tools/pairing.py) decides from the two JSON files alone whether there is one, which is also how the launcher knows when to suggest the command.

## Devices and limits

The [version 2 block grant](../../shared/storage/block.odin) binds a range, drive identity and layout to a lifetime from [init’s boot observation](../../user/init/storage.odin). The [kernel](../../kernel/device.odin) supplies the attached lifetime immediately before the resource offer on the read-only device page. The driver checks lifetime equality before activation. Before accepting requests it checks the drive identity, exact capacity in native sectors and [on-disk layout](../../user/block/layout.odin). The kernel never parses volume metadata.

The [block issuer](../../user/block/range.odin) rejects invalid operations and stale request IDs, checks the whole extent with subtraction before addition and checks the conversion into device sectors. It snapshots writes in a private DMA page and keeps the validated command private through submission. The [guest tests](../../tools/test_storage.py) exercise nonzero starts and protected neighbors. No ordinary launcher grants a partition of the boot disk.

- [Firmware discovery](../../loader/acpi.odin) validates ACPI tables. The [Q35 clock](../../kernel/clock.odin) calibrates the local APIC against the PM timer and stops it during indefinite idle waits. The PC profile retains the PIT. Q35 uses 375 µs turns and PC uses 10 ms turns. COM1 still uses the PIC.
- [Device assignment](../../kernel/device.odin) checks supported PCI IDs and BAR ranges. Slots 5–7 are logical roles on [paired Q35](../manual/10-devices-and-drivers.md#102-device-grants) and fixed bus 0 addresses in the storage diagnostics. It maps registers at `0x48000000`, eight pinned DMA pages at `0x48010000`, read-only configuration at `0x48020000` and a shared page at `0x48021000`. The filesystem receives only the exchange mapping. The kernel disables bus mastering at driver exit and quarantines pages until reboot. There is no IOMMU.
- [Block service](../../user/block/main.odin) requests carry three 64-bit words for operation, block index and increasing request ID. Operations 0–2 submit a read, write or flush. Operation 3 reconnects the exclusive provider and returns granted capacity, rights, transport and sequence. The [provider](../../user/filesystem/disk.odin) respects read-only grants before starting a save. [Shutdown](../../user/filesystem/power.odin) skips a flush only for grants that could never write. A writable grant still needs a flush if damage has made the volume read-only. Operation 4 collects one matching completion. The driver takes ownership at submission, publishes readiness after device completion and retires the request at collection. A serialized reconnect after provider exit discards uncollected results and returns the last accepted sequence. There is one outstanding command per volume.
- On Q35 the [driver wait](../design/decisions.md#025--publish-complete-saves-and-preserve-volume-bindings) covers submission, readiness and collection within one seven-second deadline. The handshake has the same limit. All mount operations share a fifteen-second ceiling. The provider collects a matching reply that won cancellation. Unresolved ownership takes the volume offline, including power and further exchange-page access. A collected device error can still permit parity recovery. Deadlines depend on clock and dispatch progress.
- [Modern virtio](../../user/block/virtio.odin) requires VERSION_1 and FLUSH. It retries a read once. A matching used index, descriptor head and recognized status retire the attempt even on a device error. Otherwise require an acknowledged local reset and unchanged capacity before reuse. Both attempts share the driver’s lifetime budget of two resets. Exit on unresolved ownership before advertising readiness or accepting a reconnect. [AHCI and NVMe](../../user/block/drives.odin) can check a disk across SATA ports or use a recorded NVMe namespace. The [ordinary VM configuration](../manual/10-devices-and-drivers.md#1010-block-drivers) uses namespace 1 for NVMe. The drivers use bounded polling plus waitable MSI or MSI-X when available on Q35. An unrecoverable driver error takes that volume out of service until reboot.
- The system has 32 task slots, 32 handle slots per task and 24 dynamic sessions per provider. Each session has one 4 KiB data page. The RAM profile uses 224 blocks per provider. Persistent images have at most 16,384 blocks. An edit needs room for both old and new extents. Tree copy accepts depth 0 through 6 and can hit session limits earlier.
