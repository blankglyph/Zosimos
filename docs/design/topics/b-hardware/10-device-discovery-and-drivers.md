# 10 · Device discovery and drivers

[Design by topic](../README.md) › [B · Hardware](README.md) · Previous: [9 · Time](../a-kernel-core/09-time.md) · Next: [11 · DMA and IOMMU](11-dma-and-iommu.md)

**Status: Partial.** All drivers run in user space under kernel-checked device grants. Devices are accepted only at fixed QEMU PCI slots. General discovery, USB, hotplug and general driver restart are missing.

## Overview

A driver translates between a piece of hardware and the rest of the OS. Before a driver can work, the OS must:

- **Find** the device, usually by enumerating buses such as PCI Express and USB.
- **Grant access** to its registers, its interrupts and memory for DMA.
- **Recover** when the driver fails, including stopping a device that is still busy.

Monolithic kernels run drivers in kernel mode. Zosimos runs drivers in separate address spaces. A faulty DMA-capable driver can still direct its device to overwrite kernel or application memory ([11 · DMA and IOMMU](11-dma-and-iommu.md)).

## How it works

**Device grants.** Only init can attach a device, and only to a child it is still building. `ATTACH(control, slot, driver)` accepts specific QEMU devices at fixed PCI bus 0 slots ([manual 10.2](../../../manual/10-devices-and-drivers.md#102-device-grants)):

| Slot | Device | Driver |
|---|---|---|
| 4 | Bochs display | [Display service](../../../../user/display/main.odin) |
| 5, 6, 7 | Modern virtio-blk, Intel AHCI or QEMU NVMe | [Block driver](../../../../user/block/) |
| 8 | Virtio-GPU 2D (release grid or serial diagnostic) | Display service |
| 9 | Virtio keyboard | [Keyboard driver](../../../../user/keyboard/main.odin) |

The kernel checks vendor and device IDs, class and BAR layout before mapping anything, and refuses overlapping devices. It maps four things into the driver's device window at `0x48000000`:

- The register BAR, uncached.
- Eight zeroed, pinned DMA frames.
- A read-only info page with PCI configuration and the DMA addresses.
- For storage, one 4 KiB exchange page.

The kernel then enables decoding and bus mastering, disables legacy interrupts and configures MSI or MSI-X itself.

```mermaid
flowchart LR
    I["Init"] -->|"ATTACH slot 5<br/>to a child being built"| K{"Kernel checks IDs,<br/>class and BAR layout"}
    K -->|"maps"| DRV
    subgraph DRV["Block driver's device window"]
        r["0x48000000 · register BAR, uncached"]
        d["0x48010000 · eight pinned DMA frames"]
        inf["0x48020000 · read-only info page"]
        x["0x48021000 · exchange page"]
    end
    subgraph PROV["Filesystem provider"]
        px["0x48021000 · the same exchange page,<br/>and nothing else from the device"]
    end
    PROV -->|"BLOCK requests"| DRV
    x === px
    DRV -->|"registers and DMA"| HW[("Disk controller")]
```

**Interrupts.** A driver obtains a Device_IRQ capability and waits for it with WAIT_ANY alongside its other events ([3 · Interrupts](../a-kernel-core/03-interrupts-exceptions-and-system-calls.md)).

**Talking to clients.** A filesystem provider receives only the storage driver's exchange page, not its registers or DMA frames. It sends BLOCK requests on an endpoint and exchanges one block at a time. The serial console gets a Port capability limited to the eight COM1 registers and the COM1 interrupt.

**When a driver exits.** The kernel turns off bus mastering and decoding. DMA targets stay quarantined until reboot because the device might still have an outstanding transfer. The [paired display](../../../manual/09-init-and-supervision.md#911-display-recovery) allows one in-process device reset. Only the serial Bochs diagnostic replaces a failed display process.

## Design decisions

| Record | Choice |
|---|---|
| [ADR 003](../../decisions.md#003--separate-mechanism-from-policy) | The kernel enforces port access, register mappings and interrupt ownership. Drivers and block services run in user space. |
| [ADR 025](../../decisions.md#025--publish-complete-saves-and-preserve-volume-bindings) | Support modern virtio-blk, AHCI for SATA drives and NVMe. Distinguish transport from media. |
| [HW-01](../../hardware-profiles.md#accepted-choices) | Define hardware by discoverable capabilities. |
| [HW-04](../../hardware-profiles.md#processor-and-platform-requirements) | Use PCIe ECAM, with MSI-X preferred or MSI for interrupt-driven PCI devices. |
| [Device ownership and driver exit](../../hardware-profiles.md#processor-and-platform-requirements) | Give each isolatable group one security owner. On driver exit, quiesce the device, stop interrupts, revoke DMA mappings and quarantine anything that cannot be safely reclaimed. |
| [HW-12](../../hardware-profiles.md#gpu-driver-strategy) | GPU drivers are native user-space services that can reuse outside components, and each stays replaceable by a fully custom driver. |
| [HW-15](../../hardware-profiles.md#hardware-acceleration) | Qualify compute and media capabilities separately from graphics. Bound each client's work and memory, and verify safe reclamation on device loss. |
| [Keyboard](../../hardware-profiles.md#window-focus-and-keyboard-input) | Exercise a virtual keyboard before xHCI and USB HID. |

## Missing and open

- **General discovery.** No PCI manager or device enumeration beyond the fixed slots.
- **Device classes.** No USB, hotplug or physical device drivers.
- **Driver restart.** Block and keyboard drivers are not restarted ([manual 9.12](../../../manual/09-init-and-supervision.md#912-what-is-not-supervised-yet)).
- **Concurrency.** One outstanding request per storage volume.

## Related topics

[11 · DMA and IOMMU](11-dma-and-iommu.md) · [13 · Storage stack](../c-data/13-storage-stack.md) · [27 · Graphics stack](../f-user-facing/27-graphics-stack.md) · [28 · Input](../f-user-facing/28-input.md)

## Where to look

- **Source.** [`kernel/device.odin`](../../../../kernel/device.odin), [`kernel/virtio_gpu.odin`](../../../../kernel/virtio_gpu.odin), [`shared/virtio/`](../../../../shared/virtio/), drivers under [`user/`](../../../../user/).
- **Manual.** [Devices and drivers](../../../manual/10-devices-and-drivers.md).
