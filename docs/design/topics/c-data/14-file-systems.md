# 14 · File systems

[Design by topic](../README.md) › [C · Data](README.md) · Previous: [13 · Storage stack](13-storage-stack.md) · Next: [15 · Networking](15-networking.md)

**Status: Partial.** Filesystem v1 runs in user-space providers with crash-safe saves and metadata recovery. Filesystem v2 exists as a design and a host-only record codec.

## Overview

A file system turns a volume's blocks into named documents and directories. It tracks metadata such as size, location and revision, decides where new data goes, enforces who may do what and keeps everything consistent if power fails mid-write. Most operating systems run file systems inside the kernel behind a *virtual file system* (VFS) layer and a single path tree starting at `/`.

Zosimos does neither. Each volume has its own user-space provider. A program sees only the collections it was granted, not a global tree.

## How it works

**Providers and sessions.** Each volume has its own [provider](../../../../user/filesystem/main.odin) process. Clients talk to it directly through *sessions*. A session is an endpoint with its own method, bound at the provider to one object and a set of rights. Request bytes therefore cannot select a sibling object ([sessions](../../../manual/14-storage.md#144-sessions)). A picker can hand an editor one document, and the editor can keep saving it after the picker exits, with no access to anything else.

**Names.** A name means something only relative to a granted collection. The shell receives standard bindings: `@home`, `@documents`, `@projects`, `@downloads`, `@archive` and `@temporary`. Each lookup takes a collection and one name of 1–255 bytes of exact UTF-8. Slash, `.` and `..` are excluded, and the shell interprets paths itself ([namespace](../../../manual/14-storage.md#142-the-namespace)). Every object has a volume ID and an object ID that is never reused, plus a revision for its contents.

**Saving.** A save publishes a complete replacement ([manual 14.6](../../../manual/14-storage.md#146-saving-durability-and-recovery)):

1. **Begin** with the expected revision and new length. A stale revision gets CONFLICT. The provider reserves a contiguous run of free blocks.
2. **Write** the bytes in order, 456 bytes per request.
3. **Commit.** Recheck the revision and write a new metadata bank to the inactive copy. Flush, write both root pages for the next generation and flush again. Only then report success as durable.

The old revision stays intact until the second flush. A crash before then recovers either the complete old or the complete new document.

```mermaid
sequenceDiagram
    participant E as Editor
    participant P as Provider
    participant D as Driver and disk
    E->>P: Begin, expected revision 7, new length
    P->>P: check the revision, reserve free blocks
    loop 456 bytes per request
        E->>P: Write
        P->>D: write each block as it fills
    end
    E->>P: Commit with token T
    P->>P: recheck revision 7, build the new metadata bank
    P->>D: write the inactive metadata bank
    P->>D: flush
    Note over D: new data and bank are durable,<br/>but no root points to them yet
    P->>D: write both root pages for the next generation
    P->>D: flush
    Note over D: revision 8 is now the committed state
    P-->>E: success: revision 8, durable
```

What recovery finds depends on where a crash interrupts this sequence:

```mermaid
flowchart LR
    w["Write data<br/>blocks"] --> b["Write inactive<br/>bank"] --> f1["First<br/>flush"] --> r["Write both<br/>roots"] --> f2["Second<br/>flush"] --> ok["Reply:<br/>durable"]
    c1["Crash before the roots are written:<br/>the old revision"]:::old
    c2["Crash while roots are written:<br/>old or new, always complete"]:::either
    c3["Crash after the second flush:<br/>the new revision, but the caller<br/>may not know it succeeded"]:::new
    f1 -.- c1
    r -.- c2
    ok -.- c3
    classDef old fill:#90caf9,color:#000000,stroke:#1565c0
    classDef either fill:#ffca28,color:#000000,stroke:#c79100
    classDef new fill:#66bb6a,color:#000000,stroke:#2e7d32
```

**Lost replies.** If a commit's reply is lost, the client cannot tell whether the save happened. It reopens the document by identity with fresh authority and compares the revision and its unique *commit token*. It must not blindly retry ([lost replies](../../../manual/14-storage.md#147-lost-replies-and-commit-tokens)).

```mermaid
flowchart TD
    a["Commit reply lost,<br/>or UNCERTAIN returned"] --> b["Get a fresh grant<br/>to the parent collection"]
    b --> c["Reopen the document<br/>by volume and object ID"]
    c --> d{"Revision and commit token<br/>match this save?"}
    d -->|yes| e["The save happened.<br/>Do not retry."]
    d -->|no| f{"Revision still the one<br/>this save started from?"}
    f -->|yes| g["Nothing was published.<br/>Retrying is safe."]
    f -->|no| h["Another save happened.<br/>Inspect the contents<br/>or report uncertainty."]
```

The [editor](../../decisions.md#077--reconcile-interrupted-editor-saves) checks a storage-issued receipt and requests a fresh flush before confirming durable publication. Only the latest token is stored, so a later writer can replace the evidence. That is why the last branch may stay uncertain.

**Mounting.** The provider checks both copies of both root slots and selects the newest valid generation. It can rebuild one damaged metadata page from parity. If the latest state cannot be established, it refuses the volume rather than falling back to an older one. A damaged document disables writes while healthy siblings stay readable ([ADR 074](../../decisions.md#074--recover-the-latest-committed-metadata)).

**Reading.** The provider [checks each block](../../decisions.md#076--verify-document-blocks-before-use) as it enters the session cache. It uses intermediate checksum values retained during mount or staging. If the first result differs, one fresh read can recover the correct bytes before an application sees them. A persistent mismatch leaves healthy siblings readable and prevents further publication on that volume.

**v1 layout.** Blocks are 4 KiB ([manual 14.5](../../../manual/14-storage.md#145-the-v1-disk-format)). Two metadata banks alternate. Each save writes the inactive bank, then points both root copies at it:

```mermaid
flowchart LR
    r1["Blocks 0–1<br/>first root pages<br/>for slots 0 and 1"]:::root --- m0["Blocks 2–21<br/>metadata bank 0<br/>256 entries × 320 bytes"]:::bank --- m1["Blocks 22–41<br/>metadata bank 1"]:::bank --- r2["Blocks 42–43<br/>second root pages"]:::root --- dat["Block 44 onward<br/>document data, one<br/>contiguous run per object"]:::data
    classDef root fill:#ffca28,color:#000000,stroke:#c79100
    classDef bank fill:#90caf9,color:#000000,stroke:#1565c0
    classDef data fill:#eeeeee,color:#000000,stroke:#757575
```

**v2 design.** Small extent lists live inside each record and grow into a B+ tree. Directories pack small listings inline and grow into a per-directory tree. One copy-on-write B+ tree per volume indexes 192-byte object records by ID. Only the [record codec](../../../../shared/store_v2/) exists, as host code ([v2 design](../../../manual/14-storage.md#1411-filesystem-v2-design)).

## Design decisions

| Record | Choice |
|---|---|
| [ADR 018](../../decisions.md#018--bind-an-object-and-its-rights-to-each-test-session) | Bind each session's object and rights at the server. |
| [ADR 020](../../decisions.md#020--use-independent-filesystem-services) | Independent user-space providers share a protocol. There is no kernel VFS. A namespace service may combine providers, but clients can use providers directly. |
| [ADR 021](../../decisions.md#021--resolve-names-from-granted-collections) | Names depend on the caller's grants. Standard `@` bindings. Byte-exact UTF-8 names. Object IDs are never reused. |
| [ADR 025](../../decisions.md#025--publish-complete-saves-and-preserve-volume-bindings) | Stage complete replacements and check the expected revision. Flush twice before reporting durability. Commit tokens resolve lost replies. Cross-volume moves copy, verify and leave the source. |
| [ADR 055](../../decisions.md#055--let-providers-group-scoped-grants-for-revocation) | Providers group temporary grants so one controller can withdraw them together. |
| [ADR 068](../../decisions.md#068--publish-new-documents-on-first-save), [ADR 070](../../decisions.md#070--move-documents-atomically-within-a-volume) | Publish a new name and its contents in one commit. Move a document within a volume atomically, keeping its identity. |
| [ADR 069](../../decisions.md#069--keep-the-working-directory-by-grant), [ADR 073](../../decisions.md#073--page-directory-listings-with-optional-literal-filters) | Keep the working directory as a live grant. Page directory listings with optional literal filters. |
| [ADR 074](../../decisions.md#074--recover-the-latest-committed-metadata) | An acknowledged save survives the loss of any one metadata block. Refuse ambiguous recovery. |
| [ADR 076](../../decisions.md#076--verify-document-blocks-before-use) | Verify the actual page before returning its bytes and retry a mismatch once. |
| [ADR 022](../../decisions.md#022--store-extents-inline-and-grow-into-a-tree), [ADR 023](../../decisions.md#023--encode-inline-v2-object-records), [ADR 026](../../decisions.md#026--index-complete-object-records-by-id) | v2 extents, records, directories and the per-volume object index. |
| [ADR 188](../../decisions.md#188--pursue-atomic-incremental-file-revisions) | Pursue atomic incremental revisions with independently verifiable ranges. Preserve complete replacements. |

## Missing and open

- **v1 limits.** 256 entries and 16,384 blocks per volume, one contiguous extent per document and 456 bytes per request ([limits](../../../manual/14-storage.md#1410-limits)).
- **v2 work.** Tree storage, inline file bytes, page encoding and v1-to-v2 conversion are open.
- **Namespace service.** No service combines providers into one view yet.
- **Tree copies.** A copy publishes each document separately and can leave a partial tree.
- **Not decided.** Storage quotas and encryption.

## Related topics

[13 · Storage stack](13-storage-stack.md) · [17 · Access control](../d-security/17-access-control.md) · [36 · Reliability and recovery](../g-lifecycle/36-reliability-and-recovery.md)

## Where to look

- **Source.** [`user/filesystem/main.odin`](../../../../user/filesystem/main.odin), [`shared/store/`](../../../../shared/store/), [`shared/storage/`](../../../../shared/storage/), [`shared/store_v2/`](../../../../shared/store_v2/).
- **Tests.** [`tools/test_storage.py`](../../../../tools/test_storage.py), [`shared/store/recovery_test.odin`](../../../../shared/store/recovery_test.odin).
- **Manual.** [Storage](../../../manual/14-storage.md), [Storage protocol and recovery](../../../code/storage.md), [Storage guide](../../../guides/storage.md).

<!-- decision-index -->
## Decision coverage

[Code, checks and obligations](../../coverage.md) · Run `python3 tools/decisions.py lookup topic:14` for the full list.

**Live**

- [018 · Bind an object and its rights to each test session](../../decisions.md#018--bind-an-object-and-its-rights-to-each-test-session)
- [021 · Resolve names from granted collections](../../decisions.md#021--resolve-names-from-granted-collections)
- [031 · Freeze the v0.1.0 MVP](../../decisions.md#031--freeze-the-v010-mvp)
- [055 · Let providers group scoped grants for revocation](../../decisions.md#055--let-providers-group-scoped-grants-for-revocation)
- [068 · Publish new documents on first save](../../decisions.md#068--publish-new-documents-on-first-save)
- [069 · Keep the working directory by grant](../../decisions.md#069--keep-the-working-directory-by-grant)
- [070 · Move documents atomically within a volume](../../decisions.md#070--move-documents-atomically-within-a-volume)
- [071 · Let the shell authorize Save As](../../decisions.md#071--let-the-shell-authorize-save-as)
- [072 · Keep the editor responsive during publication](../../decisions.md#072--keep-the-editor-responsive-during-publication)
- [073 · Page directory listings with optional literal filters](../../decisions.md#073--page-directory-listings-with-optional-literal-filters)
- [074 · Recover the latest committed metadata](../../decisions.md#074--recover-the-latest-committed-metadata)
- [076 · Verify document blocks before use](../../decisions.md#076--verify-document-blocks-before-use)
- [078 · Require a live storage barrier before guest power changes](../../decisions.md#078--require-a-live-storage-barrier-before-guest-power-changes)
- [079 · Keep a private recovery copy in each terminal](../../decisions.md#079--keep-a-private-recovery-copy-in-each-terminal)
- [183 · Keep the terminal editor open on Save](../../decisions.md#183--keep-the-terminal-editor-open-on-save)

**Partial**

- [020 · Use independent filesystem services](../../decisions.md#020--use-independent-filesystem-services)
- [022 · Store extents inline and grow into a tree](../../decisions.md#022--store-extents-inline-and-grow-into-a-tree)
- [025 · Publish complete saves and preserve volume bindings](../../decisions.md#025--publish-complete-saves-and-preserve-volume-bindings)
- [027 · Manage installations in user space](../../decisions.md#027--manage-installations-in-user-space)
- [067 · Bind declared actions to caller-selected resources](../../decisions.md#067--bind-declared-actions-to-caller-selected-resources)
- [077 · Reconcile interrupted editor saves](../../decisions.md#077--reconcile-interrupted-editor-saves)
- [126 · Bind storage to the selected installation](../../decisions.md#126--bind-storage-to-the-selected-installation)
- [146 · Protect boot storage at command submission](../../decisions.md#146--protect-boot-storage-at-command-submission)
- [156 · Recognize a VM disk image by its file and last clean close](../../decisions.md#156--recognize-a-vm-disk-image-by-its-file-and-last-clean-close)
- [166 · Bound v0.2.0 to one desktop and an installed editor](../../decisions.md#166--bound-v020-to-one-desktop-and-an-installed-editor)
- [169 · Keep one exact native ABI and version application interfaces separately](../../decisions.md#169--keep-one-exact-native-abi-and-version-application-interfaces-separately)
- [171 · Account for work in hierarchical resource groups](../../decisions.md#171--account-for-work-in-hierarchical-resource-groups)
- [175 · Back committed memory and reclaim idle caches by agreement](../../decisions.md#175--back-committed-memory-and-reclaim-idle-caches-by-agreement)
- [180 · Use an immediate-mode API with selectively retained state](../../decisions.md#180--use-an-immediate-mode-api-with-selectively-retained-state)
- [181 · Select a replacement before resolving unsaved work](../../decisions.md#181--select-a-replacement-before-resolving-unsaved-work)
- [182 · Restore the previous application build offline](../../decisions.md#182--restore-the-previous-application-build-offline)
- [184 · Combine exact filename entry with optional browsing](../../decisions.md#184--combine-exact-filename-entry-with-optional-browsing)
- [185 · Run the system picker independently of the file manager](../../decisions.md#185--run-the-system-picker-independently-of-the-file-manager)
- [186 · Protect interactive progress during slow operations](../../decisions.md#186--protect-interactive-progress-during-slow-operations)
- [HW-09 · Minimum storage](../../hardware-profiles.md#accepted-choices)
- [HW-16 · Hardware changes and installation portability](../../hardware-profiles.md#accepted-choices)

**Diagnostic**

- [023 · Encode inline v2 object records](../../decisions.md#023--encode-inline-v2-object-records)

**Design**

- [026 · Index complete object records by ID](../../decisions.md#026--index-complete-object-records-by-id)
- [167 · Use a custom Odin compiler for applications only](../../decisions.md#167--use-a-custom-odin-compiler-for-applications-only)
- [172 · Guarantee approved minimums and share spare capacity](../../decisions.md#172--guarantee-approved-minimums-and-share-spare-capacity)
- [177 · Share storage I/O fairly and advance urgent dependencies](../../decisions.md#177--share-storage-io-fairly-and-advance-urgent-dependencies)
- [178 · Reserve timed service and verify end-to-end bounds separately](../../decisions.md#178--reserve-timed-service-and-verify-end-to-end-bounds-separately)
- [179 · Negotiate complete resource configurations for each job](../../decisions.md#179--negotiate-complete-resource-configurations-for-each-job)
- [187 · Recover recording segments independently of the selected edit](../../decisions.md#187--recover-recording-segments-independently-of-the-selected-edit)
- [188 · Pursue atomic incremental file revisions](../../decisions.md#188--pursue-atomic-incremental-file-revisions)
- [189 · Compose capabilities per application action](../../decisions.md#189--compose-capabilities-per-application-action)
- [191 · Admit terminals and applications by available resources](../../decisions.md#191--admit-terminals-and-applications-by-available-resources)

<!-- /decision-index -->
