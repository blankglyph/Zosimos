# 13 · Storage stack

[Design by topic](../README.md) › [C · Data](README.md) · Previous: [41 · Hardware errors and device health](../b-hardware/41-hardware-errors-and-device-health.md) · Next: [14 · File systems](14-file-systems.md)

**Status: Partial.** User-space block services drive virtio-blk, AHCI and NVMe with volume placement by media type. Requests are one at a time and volumes have no partition table.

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
| [Block driver](../../../../user/block/) | Owns one controller. Moves 4 KiB blocks through one exchange page. Knows nothing about files. |
| [Filesystem provider](../../../../user/filesystem/main.odin) | Owns one volume: metadata, allocation, sessions, rights, durability and recovery. |
| Init | Starts drivers and providers, binds collections to volumes and restarts providers. |

```mermaid
flowchart TB
    app["Editor or shell"] -->|"session calls: open, read,<br/>Begin, Write, Commit"| prov["Filesystem provider<br/>one per volume"]
    prov -->|"BLOCK request and<br/>the 4 KiB exchange page"| drv["Block driver<br/>virtio-blk, AHCI or NVMe"]
    drv -->|"registers and DMA"| ctl["Disk controller"]
    ctl --> media[("SSD or HDD")]
    init["Init"] -.->|"starts and restarts it,<br/>binds collections by volume ID"| prov
    init -.->|"starts it, attaches the device"| drv
```

**One block at a time.** A provider sends a BLOCK request on its driver endpoint and the data travels through a shared 4 KiB exchange page. The driver moves it with DMA. Each volume has one outstanding request. A save calls flush twice before reporting durability, so drivers must support a reliable flush ([14 · File systems](14-file-systems.md)).

**Volumes and placement.** The boot volume is a read-only FAT image. Each data image is one v1 volume that starts at block 0, with no partition table. A host tool ([`tools/storage.py`](../../../../tools/storage.py)) provisions images and writes explicit mount bindings. Init binds collections such as `@home` to providers by volume ID and reports missing volumes offline. This assumes the host supplied the correct images. [Copies of one kit](../../../manual/14-storage.md#148-placement-and-host-tools) share a volume ID.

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

## Design decisions

| Record | Choice |
|---|---|
| [ADR 020](../../decisions.md#020--use-independent-filesystem-services) | Block services and drivers handle device I/O separately from filesystem providers. |
| [ADR 025](../../decisions.md#025--publish-complete-saves-and-preserve-volume-bindings) | Keep the boot medium read-only. Order placement by media type. Persist bindings by volume ID. Report a missing volume as offline. |
| [ADR 126](../../decisions.md#126--bind-storage-to-the-selected-installation) | Establish which storage belongs to the selected installation before resolving bindings. The Q35 host still supplies the pairing. |
| [HW-09](../../hardware-profiles.md#accepted-choices) | Target 32 GiB available for a desktop. Support one HDD, SATA SSD or NVMe SSD and configurable mixed-drive placement. |
| [Storage implications](../../hardware-profiles.md#implications-for-implementation) | Use GPT on PCs, 64-bit block addresses and 4 KiB filesystem blocks. Support 512e and native 4 KiB sectors. Require reliable flush. Plan for multiple outstanding requests in production. |

## Missing and open

- **Partitions.** No GPT.
- **Throughput.** No multiple outstanding requests, I/O scheduling or block cache.
- **Not decided.** Encryption at rest.
- **Recovery.** Drivers are not restarted. After driver loss, DMA mappings stay quarantined until reboot.

## Related topics

[10 · Device discovery and drivers](../b-hardware/10-device-discovery-and-drivers.md) · [14 · File systems](14-file-systems.md) · [36 · Reliability and recovery](../g-lifecycle/36-reliability-and-recovery.md)

## Where to look

- **Source.** [`user/block/`](../../../../user/block/), [`tools/storage.py`](../../../../tools/storage.py), [`tools/volume.py`](../../../../tools/volume.py).
- **Manual.** [Block drivers](../../../manual/10-devices-and-drivers.md#1010-block-drivers), [Placement and host tools](../../../manual/14-storage.md#148-placement-and-host-tools), [Storage guide](../../../guides/storage.md).
