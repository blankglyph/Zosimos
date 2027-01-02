# 11 · DMA and IOMMU

[Design by topic](../README.md) › [B · Hardware](README.md) · Previous: [10 · Device discovery and drivers](10-device-discovery-and-drivers.md) · Next: [12 · Power and thermal](12-power-and-thermal.md)

**Status: Accepted design.** The target requires hardware-enforced DMA isolation. The [release VM and diagnostic images](../../../manual/10-devices-and-drivers.md#101-the-device-model) trust DMA-capable drivers and devices. Neither has IOMMU enforcement.

## Overview

*Direct memory access* (DMA) lets a device read and write RAM without the CPU copying every byte. Disks, network cards and GPUs depend on it for speed. The device uses physical addresses and bypasses page tables, so a buggy or malicious driver can aim it at any memory, including the kernel.

An *IOMMU* (Intel VT-d, AMD-Vi) is to devices what page tables are to programs. It translates and limits the addresses each device may use. With *interrupt remapping*, it also checks which device may raise which interrupt. Without an IOMMU, running drivers in user space protects against CPU bugs in the driver but not against the device it controls.

```mermaid
flowchart TB
    subgraph TARGET["Target design: IOMMU enforced"]
        direction TB
        d2["Device"] --> io{"IOMMU domain<br/>for this device group"}
        io -->|"allowed"| g2["Buffers granted within<br/>this group"]:::ok
        io -.->|"blocked, fault reported"| o2["All other memory"]:::safe
    end
    subgraph TODAY["Zosimos today: no IOMMU"]
        direction TB
        d1["Device"] -->|"DMA to any physical address"| m1["All RAM: the kernel,<br/>every task, granted buffers"]:::risk
    end
    classDef risk fill:#ef9a9a,color:#000000,stroke:#c62828
    classDef ok fill:#66bb6a,color:#000000,stroke:#2e7d32
    classDef safe fill:#eeeeee,color:#000000,stroke:#757575
```

## How it works

### DMA memory today

The kernel allocates each driver's DMA memory when it grants the device:

| Driver | DMA memory | Mapped at |
|---|---|---|
| Storage, keyboard, pointer | Eight 4 KiB frames | `0x48010000` |
| Virtio-GPU | Eight 4 KiB frames, plus 16 MiB of image memory on the paired grid or 8 MiB in the serial image | `0x48010000` and `0x60000000` |
| Bochs display | None. It writes to the device's own framebuffer. | — |

The frames are zeroed and stay in place while the driver runs. A read-only info page lists their physical addresses, and the driver programs its device with them. The GPU's image memory is described as at most 128 contiguous ranges, so a badly fragmented system refuses the grant ([manual 10.4](../../../manual/10-devices-and-drivers.md#104-the-virtio-gpu-grant)).

The [activation check](10-device-discovery-and-drivers.md#resource-plans) keeps bus mastering off until the prepared driver accepts its exact grant. The kernel checks the complete MSI-X table and pending bit array against the mapped register pages, including when the driver polls.

After activation nothing stops the trusted device from using any other address, so these drivers belong to the trusted base ([security gaps](../../../manual/15-security-model.md#155-known-gaps)). When a driver exits, the kernel disables bus mastering. It quarantines the DMA frames instead of returning them to the free pool, because the device might still complete an earlier transfer into them.

Clients never hand their own memory to a device. Storage data is copied through the driver's exchange page, and window images are copied into the GPU's image memory.

### Accepted target

The [hardware profiles](../../hardware-profiles.md#processor-and-platform-requirements) set out how the protected system will work:

1. Each independently isolatable device group gets one security owner and its own IOMMU domain.
2. DMA starts denied. The kernel maps only buffers that were explicitly granted.
3. Interrupt routing and source validation stay in the kernel. Drivers receive notification capabilities.
4. On driver exit, quiesce the device, stop interrupts and revoke mappings. Complete translation and interrupt-cache invalidations and account for outstanding transactions before reuse. Quarantine anything that cannot be safely reclaimed.

```mermaid
flowchart LR
    a["Driver exits"] --> b["Quiesce or<br/>contain the device"]
    b --> c["Stop interrupt<br/>delivery"]
    c --> d["Revoke DMA<br/>mappings"]
    d --> e["Invalidate translation<br/>and interrupt caches"]
    e --> f{"Outstanding<br/>transfers accounted for?"}
    f -->|yes| g["Reuse the memory"]
    f -->|no| h["Quarantine it"]
```

This exit sequence is the accepted target. Today the kernel only disables bus mastering and quarantines the frames.

### Shared buffers

When graphics or storage buffers are shared between programs and devices, CPU and device mappings are granted separately. Physical bytes are charged once, and reuse waits for completion. A shared physical address never implies device access, cache coherence or completion ([implications](../../hardware-profiles.md#implications-for-implementation)).

### Isolation groups

An IOMMU cannot always separate every device. Two functions of one card may reach each other internally. Devices behind some bridges can exchange data without passing the IOMMU, or appear to it as one device. The smallest set that can be isolated from everything else is a *group* ([background from the Linux VFIO documentation](https://docs.kernel.org/driver-api/vfio.html)). This diagram is general background:

```mermaid
flowchart TD
    IO{"IOMMU"}
    subgraph G1["Group 1"]
        a["NVMe drive"]
    end
    subgraph G2["Group 2"]
        b["Bridge without<br/>access control"]
        c["Network card"]
        d["Capture card"]
        c --- b
        d --- b
        c -.->|"direct transfers<br/>the IOMMU never sees"| d
    end
    a --> IO
    b --> IO
    IO --> M["Memory"]
```

[One security owner](../../decisions.md#134--keep-one-security-owner-per-isolation-group) can use multiple direct drivers. Their CPU mappings and interrupt handles are separate. Within a group, a device may still reach another function's resources. Every directly participating driver therefore needs approval for the group's trust boundary. An application or a driver extension outside that boundary can use a checked service without receiving raw device access.

The [boot claim](../../../../kernel/pci_claim.odin) applies this ownership rule to a single trusted fixture. It selects eligible functions from the boot inventory and cannot partition DMA access. Physical group discovery and containment of other peers still require hardware evidence.

A [coordinated reset](10-device-discovery-and-drivers.md#reset-authority) can affect several groups. Stopping further DMA cannot establish whether an earlier write completed, and a successful reset alone cannot establish that an old buffer is safe to reuse. Account for both before resuming dependent work.

### Device addresses

With an IOMMU, a device uses *device addresses* that the kernel maps to physical memory, much as a program uses virtual addresses. This has uses beyond protection. Scattered frames can look contiguous to the device, and a device limited to 32-bit addresses can reach memory above 4 GiB.

The [trusted grants](../../../../shared/abi/dma.odin) carry low device addresses. The fixture uses identity DMA. Other CPU memory may be above 4 GiB and holes are excluded.

### Interrupts are DMA writes

A PCI device raises an MSI or MSI-X interrupt by writing to a special address. A device that can write anywhere can therefore also send interrupts its driver was never granted. The kernel programs the vector tables itself and keeps them out of driver mappings, but only *interrupt remapping* can check the source of each write.

### What a design must decide

These questions are open. The accepted target above says what must hold, not how.

- **Groups.** How does the kernel establish group membership, including peer routes and aliases, and contain unused functions?
- **Address choice.** Does the kernel assign device addresses, or may a driver choose them inside its own domain?
- **Driver interface.** Does a driver keep a fixed pool, or map and unmap buffers as it works? Who is charged for the memory and the mapping tables?
- **Client memory.** When may a device read or write a client's buffer directly instead of a copy? What stops the client from changing it during the transfer?
- **Invalidation.** Is each removed mapping flushed at once, or may flushes be grouped? Grouping is faster but leaves a short time when the device can still reach the memory.
- **Blocked transfers.** After a device touches memory it was not granted, is the request failed, the driver stopped or the device disabled?
- **Time limits.** How long may the kernel wait for a device to stop before it quarantines the memory for good?
- **Start of protection.** What covers the time between leaving firmware and enabling the IOMMU? How are memory ranges handled that firmware reserves for a device?
- **Device-side caches.** Some devices cache translations or present addresses as already translated. Are those features left off, and for which devices would that be too slow?
- **Hardware backends.** What common interface covers Intel VT-d and AMD-Vi without hiding differences that affect safety?
- **Evidence.** Which tests on an emulated IOMMU are meaningful, and which need a physical machine?

## Design decisions

| Record | Choice |
|---|---|
| [HW-05](../../hardware-profiles.md#accepted-choices) | Require hardware-enforced DMA and interrupt isolation in production and standard development. Allow explicit diagnostic fixtures for bring-up. |
| [ADR 131](../../decisions.md#131--keep-pci-ownership-checks-in-the-kernel) | The kernel establishes group membership and conflicting claims before granting access. The boot walk alone cannot establish isolation. |
| [ADR 134](../../decisions.md#134--keep-one-security-owner-per-isolation-group) | Admit jointly trusted drivers under a single owner. Check reset effects independently. |
| [ADR 138](../../decisions.md#138--coordinate-resets-across-affected-owners) | Use the narrowest safe reset. Coordinate shared effects across owners and require verified retirement. |
| [ADR 142](../../decisions.md#142--reserve-device-resources-before-activation) | Reserve complete known device requirements and revalidate each stage of access. |
| [Device ownership](../../hardware-profiles.md#processor-and-platform-requirements) | Start with DMA denied and map only explicitly granted buffers through the IOMMU. |
| [Diagnostic mode](../../hardware-profiles.md#processor-and-platform-requirements) | Enter it only when explicitly selected. Never give untrusted drivers unrestricted DMA. Advertising IOMMU capabilities in QEMU alone cannot qualify a configuration. |
| [HW-07](../../hardware-profiles.md#accepted-choices) | Share authorized buffers when suitable and account for physical allocations once. |

## Missing and open

- **Isolation.** No IOMMU domains, isolation groups, interrupt remapping or safe DMA revocation.
- **Discovery.** The loader does not read the tables that describe an IOMMU ([39 · Firmware and platform tables](39-firmware-and-platform-tables.md)).
- **Virtio.** The virtio drivers ([shared setup](../../../../shared/virtio/pci.odin), [block driver](../../../../user/block/virtio.odin)) do not negotiate the feature that makes a virtio device use platform DMA translation. They need it before an emulated IOMMU can protect against those devices.
- **Address width.** [Virtio block](../../../../user/block/virtio.odin) and [AHCI](../../../../user/block/drives.odin) program both words where applicable. Wider grants still require verification of every transfer and recovery path.
- **Within a GPU.** Isolating clients that share one GPU needs protected contexts and checked submission, beyond an IOMMU domain for the device ([GPU driver strategy](../../hardware-profiles.md#gpu-driver-strategy)).

## Related topics

[6 · Memory management](../a-kernel-core/06-memory-management.md) · [10 · Device discovery and drivers](10-device-discovery-and-drivers.md) · [17 · Access control](../d-security/17-access-control.md) · [39 · Firmware and platform tables](39-firmware-and-platform-tables.md) · [41 · Hardware errors and device health](41-hardware-errors-and-device-health.md)

## Where to look

- **Source.** [`kernel/device.odin`](../../../../kernel/device.odin), [`kernel/virtio_gpu.odin`](../../../../kernel/virtio_gpu.odin), [`shared/virtio/pci.odin`](../../../../shared/virtio/pci.odin).
- **Manual.** [Device model](../../../manual/10-devices-and-drivers.md#101-the-device-model), [The Virtio-GPU grant](../../../manual/10-devices-and-drivers.md#104-the-virtio-gpu-grant), [When a driver exits](../../../manual/10-devices-and-drivers.md#106-when-a-driver-exits).

<!-- decision-index -->
## Decision coverage

[Code, checks and obligations](../../coverage.md) · Run `python3 tools/decisions.py lookup topic:11` for the full list.

**Live**

- [087 · Present complete images through Virtio-GPU 2D](../../decisions.md#087--present-complete-images-through-virtio-gpu-2d)

**Partial**

- [131 · Keep PCI ownership checks in the kernel](../../decisions.md#131--keep-pci-ownership-checks-in-the-kernel)
- [133 · Identify live PCI functions by lifetime](../../decisions.md#133--identify-live-pci-functions-by-lifetime)
- [134 · Keep one security owner per isolation group](../../decisions.md#134--keep-one-security-owner-per-isolation-group)
- [138 · Coordinate resets across affected owners](../../decisions.md#138--coordinate-resets-across-affected-owners)
- [142 · Reserve device resources before activation](../../decisions.md#142--reserve-device-resources-before-activation)
- [146 · Protect boot storage at command submission](../../decisions.md#146--protect-boot-storage-at-command-submission)
- [151 · Check physical ranges and live claims together](../../decisions.md#151--check-physical-ranges-and-live-claims-together)
- [152 · Size frame stacks by admitted memory](../../decisions.md#152--size-frame-stacks-by-admitted-memory)
- [153 · Map managed RAM through a sparse supervisor region](../../decisions.md#153--map-managed-ram-through-a-sparse-supervisor-region)
- [154 · Limit device addresses to verified paths](../../decisions.md#154--limit-device-addresses-to-verified-paths)
- [171 · Account for work in hierarchical resource groups](../../decisions.md#171--account-for-work-in-hierarchical-resource-groups)
- [175 · Back committed memory and reclaim idle caches by agreement](../../decisions.md#175--back-committed-memory-and-reclaim-idle-caches-by-agreement)
- [HW-12 · GPU driver strategy](../../hardware-profiles.md#accepted-choices)

**Design**

- [172 · Guarantee approved minimums and share spare capacity](../../decisions.md#172--guarantee-approved-minimums-and-share-spare-capacity)
- [176 · Share accelerators fairly and bound interactive preference](../../decisions.md#176--share-accelerators-fairly-and-bound-interactive-preference)
- [177 · Share storage I/O fairly and advance urgent dependencies](../../decisions.md#177--share-storage-io-fairly-and-advance-urgent-dependencies)
- [178 · Reserve timed service and verify end-to-end bounds separately](../../decisions.md#178--reserve-timed-service-and-verify-end-to-end-bounds-separately)
- [179 · Negotiate complete resource configurations for each job](../../decisions.md#179--negotiate-complete-resource-configurations-for-each-job)
- [HW-05 · Platform](../../hardware-profiles.md#accepted-choices)
- [HW-07 · Unified memory · Design objective](../../hardware-profiles.md#accepted-choices)

<!-- /decision-index -->
