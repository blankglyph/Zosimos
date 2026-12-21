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
        io -->|"allowed"| g2["Buffers explicitly<br/>granted to this device"]:::ok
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

**Today.** Each storage or display driver gets eight zeroed, pinned DMA frames. Their physical addresses appear in its read-only info page, and the driver programs its device with them. Nothing stops the device from using any other address, so these drivers belong to the trusted base ([security gaps](../../../manual/15-security-model.md#155-known-gaps)).

When a driver exits, the kernel disables bus mastering. It quarantines the DMA frames instead of returning them to the free pool, because the device might still complete an earlier transfer into them.

**Target design.** The [hardware profiles](../../hardware-profiles.md#processor-and-platform-requirements) set out how the protected system will work:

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

**Shared buffers.** When graphics or storage buffers are shared between programs and devices, CPU and device mappings are granted separately. Physical bytes are charged once, and reuse waits for completion. A shared physical address never implies device access, cache coherence or completion ([implications](../../hardware-profiles.md#implications-for-implementation)).

## Design decisions

| Record | Choice |
|---|---|
| [HW-05](../../hardware-profiles.md#accepted-choices) | Require hardware-enforced DMA and interrupt isolation in production and standard development. Allow explicit diagnostic fixtures for bring-up. |
| [Device ownership](../../hardware-profiles.md#processor-and-platform-requirements) | Start with DMA denied and map only explicitly granted buffers through the IOMMU. |
| [Diagnostic mode](../../hardware-profiles.md#processor-and-platform-requirements) | Enter it only when explicitly selected. Never give untrusted drivers unrestricted DMA. Advertising IOMMU capabilities in QEMU alone cannot qualify a configuration. |
| [HW-07](../../hardware-profiles.md#accepted-choices) | Share authorized buffers when suitable and account for physical allocations once. |

## Missing and open

- **Isolation.** No IOMMU domains, interrupt remapping or safe DMA revocation.
- **Within a GPU.** Isolating clients that share one GPU needs protected contexts and checked submission, beyond an IOMMU domain for the device ([GPU driver strategy](../../hardware-profiles.md#gpu-driver-strategy)).

## Related topics

[6 · Memory management](../a-kernel-core/06-memory-management.md) · [10 · Device discovery and drivers](10-device-discovery-and-drivers.md) · [17 · Access control](../d-security/17-access-control.md)

## Where to look

- **Source.** [`kernel/device.odin`](../../../../kernel/device.odin).
- **Manual.** [Device model](../../../manual/10-devices-and-drivers.md#101-the-device-model), [When a driver exits](../../../manual/10-devices-and-drivers.md#106-when-a-driver-exits).
