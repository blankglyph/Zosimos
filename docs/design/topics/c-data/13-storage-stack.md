# 13 · Storage stack

[Design by topic](../README.md) › [C · Data](README.md) · Previous: [41 · Hardware errors and device health](../b-hardware/41-hardware-errors-and-device-health.md) · Next: [14 · File systems](14-file-systems.md)

**Status: Partial.** User-space block services drive virtio-blk, AHCI and NVMe with volume placement by media type. Each volume handles one device request at a time. The ordinary images use raw data disks. A separate diagnostic checks a recorded partition.

## Overview

The storage stack sits between file systems and physical disks. Its layers are:

- **Controller drivers.** SATA (AHCI), NVMe or virtual disks.
- **Request queues.** Several requests can be in flight to keep fast drives busy.
- **Caches.** Recently used blocks stay in RAM.
- **Partitions.** Tables such as GPT split one disk into volumes.
- **Optional layers.** Encryption and RAID.

The stack must also honor *flush*, the guarantee that written data has really reached persistent media. Every crash-safety promise above it depends on that.

## How it works

**Layers today** ([manual 14.1](../../../manual/14-storage.md#141-architecture)):

| Layer | Responsibility |
|---|---|
| [Block driver](../../../../user/block/) | Owns a controller and its command queues. Checks relative requests against the granted range and copies data through one exchange page. |
| [Filesystem provider](../../../../user/filesystem/main.odin) | Owns one volume: metadata, allocation, sessions, rights, durability and recovery. |
| Init | Starts drivers and providers, binds collections to volumes and restarts providers. |

```mermaid
flowchart TB
    app["Editor or shell"] -->|"session calls: open, read,<br/>Begin, Write, Commit"| prov["Filesystem provider<br/>one per volume"]
    prov -->|"BLOCK request and<br/>the 4 KiB exchange page"| drv["Block driver<br/>virtio-blk, AHCI or NVMe"]
    drv -->|"registers and DMA"| ctl["Disk controller"]
    ctl --> media[("SSD or HDD")]
    init["Init"] -.->|"starts and restarts it,<br/>binds collections after mount"| prov
    init -.->|"starts it, attaches the device"| drv
```

**One block at a time.** A provider sends a BLOCK request on its driver endpoint and the data travels through a shared 4 KiB exchange page. The driver moves it with DMA. Each volume has one outstanding request. A save calls flush twice before reporting durability, so drivers must support a reliable flush ([14 · File systems](14-file-systems.md)).

**Volumes and placement.** The VM boots from a separate read-only FAT image. Each data image holds a v1 volume starting at block 0. The [host tool](../../../../tools/storage.py) records which volume should supply each collection. Init can still offer `@temporary` from RAM when persistent storage is offline.

**Recognizing a disk.** Copying an image copies its volume ID and revisions. A newly unpacked kit therefore gets [its own identity](../../decisions.md#setting-up-an-unpacked-kit) before its first write. On the current paired path the [launcher](../../../../tools/pairing.py) checks the host file before presenting the expected drive serial. [Init and the block drivers](../../../manual/14-storage.md#148-placement-and-host-tools) require a single matching drive with the right capacity. The provider then checks the volume. A disk in the old slot with a newer document cannot win selection on that basis. A workspace from before these records opens offline until a person [records it](../../../manual/14-storage.md#recording-an-older-workspace).

**Choosing a drive.** For new placement, prefer NVMe SSD, then SATA SSD, then HDD, then unknown. `@archive` prefers HDD first. Overrides and pins are allowed. A RAM provider serves `@temporary`.

```mermaid
flowchart TD
    q{"Explicit pin<br/>or override?"} -->|yes| use["Use the chosen volume"]
    q -->|no| a{"Is the collection<br/>@archive?"}
    a -->|yes| h["Prefer HDD, then NVMe SSD,<br/>SATA SSD, unknown"]
    a -->|no| w["Prefer NVMe SSD, then SATA SSD,<br/>HDD, unknown"]
    use --> rec["Record the binding<br/>by volume ID"]
    h --> rec
    w --> rec
    rec --> later{"At a later boot,<br/>is that volume present?"}
    later -->|yes| ok["Mount through<br/>the same binding"]
    later -->|no| off["Report the collection offline.<br/>Never substitute another volume."]
```

### Boot write protection

A user should be able to move one drive to another supported PC, boot it and save a document without exposing boot files to an erroneous storage request. First [identify the selected installation](../../decisions.md#126--bind-storage-to-the-selected-installation). Then establish the writable range for a live controller and child. If either check is inconclusive, withhold writes.

Under [ADR 146](../../decisions.md#146--protect-boot-storage-at-command-submission), the last component able to change a disk command is a small trusted user-space service. It controls hardware queues, register writes, command descriptors and maintenance access. Providers submit relative operations. They cannot change a checked address, select a different namespace or issue a raw administrative command. The kernel protects the resources and their lifetimes. The issuer checks storage-specific authority and builds the final command. This keeps filesystem policy out of the kernel and avoids adding a second process hop to every request.

For example, a grant starting at block 3 and spanning 90 blocks maps relative block 89 to block 92. With eight 512-byte sectors per block the issuer accesses sectors 736 through 743. On a 4 KiB namespace it accesses sector 92. Relative block 90 fails before submission. A flush requires write authority and takes no address. It can flush a wider device cache and cannot settle an uncertain write by itself.

**Limits.** The issuer itself can still make a mistake. Use independently verified protection below it when available. Require it when the profile must tolerate issuer faults, including after reset. The [current block service](../../../../user/block/range.odin) checks a trusted boot record for one selected data device and child. It cannot establish boot origin, validate a partition map or safely revoke live hardware access. The boot image remains separate and read-only.

## Intended scheduling policy

[ADR 177](../../decisions.md#177--share-storage-io-fairly-and-advance-urgent-dependencies) preserves [kernel receive order](../../decisions.md#057--accept-the-oldest-eligible-call-first). Once a service owns independent work, it can choose what to issue next. Charge jobs for their use of the shared storage path and limit work already sent to the device. Allow bounded earlier service for an immediate operation and its prerequisites. Keep authorization, transaction order and individual completion results intact across any batching.

## Design decisions

| Record | Choice |
|---|---|
| [ADR 020](../../decisions.md#020--use-independent-filesystem-services) | Block services and drivers handle device I/O separately from filesystem providers. |
| [ADR 025](../../decisions.md#025--publish-complete-saves-and-preserve-volume-bindings) | Keep the separate boot image read-only. Order placement by media type. Persist bindings by volume ID. Report a missing volume as offline. |
| [ADR 126](../../decisions.md#126--bind-storage-to-the-selected-installation) | Establish which storage belongs to the selected installation before resolving bindings. The Q35 host still supplies the pairing. |
| [ADR 146](../../decisions.md#146--protect-boot-storage-at-command-submission) | Enforce range and operation rights in the isolated service that constructs the final hardware command. |
| [ADR 147](../../decisions.md#147--preserve-the-origin-of-the-opened-boot-volume) | Carry observations from the opened boot volume through firmware exit. Resolve a candidate independently of any grant. |
| [ADR 177](../../decisions.md#177--share-storage-io-fairly-and-advance-urgent-dependencies) | Share storage fairly and advance urgent dependencies without bypassing required writes or flushes. |
| [HW-09](../../hardware-profiles.md#accepted-choices) | Target 32 GiB available for a desktop. Support one HDD, SATA SSD or NVMe SSD and configurable mixed-drive placement. |
| [Storage implications](../../hardware-profiles.md#implications-for-implementation) | Use GPT on PCs, 64-bit block addresses and 4 KiB filesystem blocks. Support 512e and native 4 KiB sectors. Require reliable flush. Plan for multiple outstanding requests in production. |

## Missing and open

- **Concurrent requests.** [Sharing a busy drive](../../../manual/14-storage.md#sharing-a-busy-drive) requires bounded queues, separate completion and buffer records, and accounting across providers. Device-specific limits remain open.

- **Partitions.** The [resolver diagnostic](../../../../user/origin/main.odin) checks the firmware partition node. The [block driver](../../../../user/block/layout.odin) separately checks data ranges against a live GUID partition table (GPT) when a test supplies a partition grant. Connecting that check to the selected boot installation and safely sharing a boot and data drive remain open.

## Related topics

[10 · Device discovery and drivers](../b-hardware/10-device-discovery-and-drivers.md) · [14 · File systems](14-file-systems.md) · [36 · Reliability and recovery](../g-lifecycle/36-reliability-and-recovery.md)

## Where to look

- **Source.** [`user/block/`](../../../../user/block/), [`tools/storage.py`](../../../../tools/storage.py), [`tools/volume.py`](../../../../tools/volume.py).
- **Tests.** [Range and sector checks](../../../../user/block/range_test.odin) and [disposable guest disks](../../../../tools/test_storage.py).
- **Manual.** [Block drivers](../../../manual/10-devices-and-drivers.md#1010-block-drivers), [Placement and host tools](../../../manual/14-storage.md#148-placement-and-host-tools), [Storage guide](../../../guides/storage.md).

<!-- decision-index -->
## Decision coverage

[Code, checks and obligations](../../coverage.md) · Run `python3 tools/decisions.py lookup topic:13` for the full list.

**Live**

- [057 · Accept the oldest eligible call first](../../decisions.md#057--accept-the-oldest-eligible-call-first)
- [074 · Recover the latest committed metadata](../../decisions.md#074--recover-the-latest-committed-metadata)
- [076 · Verify document blocks before use](../../decisions.md#076--verify-document-blocks-before-use)
- [078 · Require a live storage barrier before guest power changes](../../decisions.md#078--require-a-live-storage-barrier-before-guest-power-changes)
- [080 · Allow guest power after confirmed temporary provider retirement](../../decisions.md#080--allow-guest-power-after-confirmed-temporary-provider-retirement)
- [095 · Qualify paired output on a separate persistent candidate](../../decisions.md#095--qualify-paired-output-on-a-separate-persistent-candidate)

**Partial**

- [020 · Use independent filesystem services](../../decisions.md#020--use-independent-filesystem-services)
- [022 · Store extents inline and grow into a tree](../../decisions.md#022--store-extents-inline-and-grow-into-a-tree)
- [025 · Publish complete saves and preserve volume bindings](../../decisions.md#025--publish-complete-saves-and-preserve-volume-bindings)
- [077 · Reconcile interrupted editor saves](../../decisions.md#077--reconcile-interrupted-editor-saves)
- [085 · Release each buffer after its last use](../../decisions.md#085--release-each-buffer-after-its-last-use)
- [126 · Bind storage to the selected installation](../../decisions.md#126--bind-storage-to-the-selected-installation)
- [146 · Protect boot storage at command submission](../../decisions.md#146--protect-boot-storage-at-command-submission)
- [147 · Preserve the origin of the opened boot volume](../../decisions.md#147--preserve-the-origin-of-the-opened-boot-volume)
- [149 · Stage essential boot drivers before firmware exit](../../decisions.md#149--stage-essential-boot-drivers-before-firmware-exit)
- [154 · Limit device addresses to verified paths](../../decisions.md#154--limit-device-addresses-to-verified-paths)
- [155 · Preserve independent evidence for each regression case](../../decisions.md#155--preserve-independent-evidence-for-each-regression-case)
- [156 · Recognize a VM disk image by its file and last clean close](../../decisions.md#156--recognize-a-vm-disk-image-by-its-file-and-last-clean-close)
- [166 · Bound v0.2.0 to one desktop and an installed editor](../../decisions.md#166--bound-v020-to-one-desktop-and-an-installed-editor)
- [171 · Account for work in hierarchical resource groups](../../decisions.md#171--account-for-work-in-hierarchical-resource-groups)
- [175 · Back committed memory and reclaim idle caches by agreement](../../decisions.md#175--back-committed-memory-and-reclaim-idle-caches-by-agreement)
- [HW-09 · Minimum storage](../../hardware-profiles.md#accepted-choices)
- [HW-16 · Hardware changes and installation portability](../../hardware-profiles.md#accepted-choices)

**Diagnostic**

- [023 · Encode inline v2 object records](../../decisions.md#023--encode-inline-v2-object-records)

**Design**

- [026 · Index complete object records by ID](../../decisions.md#026--index-complete-object-records-by-id)
- [172 · Guarantee approved minimums and share spare capacity](../../decisions.md#172--guarantee-approved-minimums-and-share-spare-capacity)
- [177 · Share storage I/O fairly and advance urgent dependencies](../../decisions.md#177--share-storage-io-fairly-and-advance-urgent-dependencies)
- [178 · Reserve timed service and verify end-to-end bounds separately](../../decisions.md#178--reserve-timed-service-and-verify-end-to-end-bounds-separately)
- [179 · Negotiate complete resource configurations for each job](../../decisions.md#179--negotiate-complete-resource-configurations-for-each-job)
- [187 · Recover recording segments independently of the selected edit](../../decisions.md#187--recover-recording-segments-independently-of-the-selected-edit)
- [188 · Pursue atomic incremental file revisions](../../decisions.md#188--pursue-atomic-incremental-file-revisions)

<!-- /decision-index -->
