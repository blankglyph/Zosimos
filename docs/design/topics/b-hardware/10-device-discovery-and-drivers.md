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

### From device to driver

Every OS takes a device through the same stages. The middle column is general background:

| Stage | What has to happen | Zosimos today |
|---|---|---|
| Find | Walk the buses and list what is present | Nothing walks a bus. The kernel looks only at fixed slots on PCI bus 0. |
| Identify | Read IDs, class and capabilities. Tell two identical devices apart. | Vendor and device ID, plus class for input and display. The slot number tells devices apart. |
| Match | Choose a driver, or report that none fits | [Init](../../../../user/init/main.odin) launches a fixed driver role per slot. The block driver selects its controller code from the PCI ID. |
| Grant | Give the driver only its registers, interrupt and DMA memory | Kernel-checked device grants |
| Supervise | Notice failure and decide whether to restart | Block and keyboard drivers are unsupervised. The displays have limited recovery. |
| Release | Stop the device and reclaim what it used | The kernel stops it and quarantines its memory |

### Discovery

PCI Express forms a tree. Bridges lead to further buses, and each device has one or more *functions* with their own configuration space, registers and interrupts. Other devices never appear in that tree. USB devices sit behind a controller, and some built-in devices are described only by [firmware](39-firmware-and-platform-tables.md). This diagram is general background:

```mermaid
flowchart TD
    R["Root of the PCIe tree"] --> G["Graphics function"]
    R --> B["Bridge"]
    R --> X["USB controller function"]
    B --> N["NVMe function"]
    B --> E["Network function"]
    X -.->|"found by the USB driver"| K["Keyboard"]
    X -.->|"found by the USB driver"| D["USB drive"]
    F["Firmware tables"] -.->|"described, not enumerated"| T["Built-in touchpad"]
```

The kernel reads configuration space through the legacy I/O ports, which reach only the first 256 bytes of each function. PCIe features such as error reporting and access control between devices live in the extended space beyond that. Reaching it needs ECAM, which the target requires and the kernel does not use yet.

The kernel also relies on firmware to assign register addresses. It checks each assignment but never moves one.

### Device grants

Only init can attach a device, and only to a child it is still building. `ATTACH(control, slot, driver)` accepts specific QEMU devices at fixed PCI bus 0 slots ([manual 10.2](../../../manual/10-devices-and-drivers.md#102-device-grants)):

| Slot | Device | Driver |
|---|---|---|
| 4 | Bochs display | [Display service](../../../../user/display/main.odin) |
| 5, 6, 7 | Modern virtio-blk, Intel AHCI or QEMU NVMe | [Block driver](../../../../user/block/) |
| 8 | Virtio-GPU 2D (release grid or serial diagnostic) | Display service |
| 9 | Virtio keyboard | [Keyboard driver](../../../../user/keyboard/main.odin) |
| 11 | Virtio tablet or mouse (diagnostic only) | [Pointer driver](../../../../user/pointer/main.odin) |

The kernel checks vendor and device IDs, class and BAR layout before mapping anything, and refuses overlapping devices. It maps four things into the driver's device window at `0x48000000`:

- The register BAR, uncached.
- Eight zeroed, pinned DMA frames.
- A read-only info page with PCI configuration and the DMA addresses.
- For storage, one 4 KiB exchange page.

The kernel then enables decoding and bus mastering and disables legacy interrupts.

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

### Interrupts

A driver asks for its interrupt after it starts. The kernel programs MSI-X or MSI itself, with one vector per device, and keeps the vector table out of the driver's mapping. The driver receives a Device_IRQ capability and waits for it with WAIT_ANY alongside its other events ([3 · Interrupts](../a-kernel-core/03-interrupts-exceptions-and-system-calls.md)).

### Talking to clients

A filesystem provider receives only the storage driver's exchange page, not its registers or DMA frames. It sends BLOCK requests on an endpoint and exchanges one block at a time. The serial console gets a Port capability limited to the eight COM1 registers and the COM1 interrupt.

### Driver lifecycle

A slot with a DMA-capable device can be attached once per boot. When its driver exits, the kernel turns off bus mastering and decoding and disables the interrupt. DMA memory stays quarantined until reboot because the device might still have an outstanding transfer ([manual 10.6](../../../manual/10-devices-and-drivers.md#106-when-a-driver-exits)).

```mermaid
stateDiagram-v2
    state "Unclaimed" as U
    state "Granted to a driver being built" as G
    state "Running" as R
    state "Quarantined until reboot" as Q
    [*] --> U
    U --> G: ATTACH passes every check
    G --> R: init starts the driver
    R --> R: in-process device reset
    R --> Q: driver exits or faults
    G --> Q: launch is abandoned
```

Some drivers can recover without exiting:

| Driver | Recovery inside the process | After it exits |
|---|---|---|
| virtio-blk | Up to two device resets. Only reads are replayed. | Volume offline until reboot |
| AHCI, NVMe | None | Volume offline until reboot |
| [Paired display](../../../manual/11-graphics-and-display.md#paired-scanout) | One device reset per boot | Input is parked. No replacement. |
| Keyboard | None | Not restarted |
| Serial Bochs display | None | Replaced up to three times. It uses no DMA. |

### Controllers with many devices

A USB controller is one PCI function with one owner, yet it can carry a keyboard, a camera and a drive at once. Its driver therefore becomes a provider of further devices. Each needs its own narrow grant, and a reset of the controller interrupts all of them. The same pattern applies to a storage controller with several drives. Nothing of this kind runs yet: each block driver serves one volume on its own controller.

### What a design must decide

These questions are open. No decision has been recorded.

- **Who discovers.** Which parts of bus discovery run in the kernel and which in a user-space service? How does the kernel check a claim about a device before granting it?
- **Identity.** What names a device when slots are reordered, two identical devices are present or a replacement appears at the same address?
- **Matching.** How does a driver declare what it supports? What happens when two drivers match, or none does?
- **Resources.** Does the kernel accept only addresses assigned by firmware, or can it assign them, including the address windows of bridges?
- **Boot order.** Which drivers must be available before the first volume can be read, and where are they loaded from?
- **Shared parents.** Who owns a bridge, multifunction device or controller whose reset affects other drivers?
- **Restart.** What proves that a device is safe to hand to a new driver without a reboot? What do its clients see meanwhile?
- **Removal.** How do planned ejection and surprise removal differ for the driver, its clients and the user?
- **New USB devices.** Does a newly connected keyboard or drive need approval? What about a device that claims to be both?
- **Driver supply.** Who may provide a driver, and how is it verified and updated ([34 · Software installation and updates](../g-lifecycle/34-software-installation-and-updates.md))?
- **Feedback.** What does the user learn about a device that is unsupported, denied or failed?

## Design decisions

| Record | Choice |
|---|---|
| [ADR 003](../../decisions.md#003--separate-mechanism-from-policy) | The kernel enforces port access, register mappings and interrupt ownership. Drivers and block services run in user space. |
| [ADR 025](../../decisions.md#025--publish-complete-saves-and-preserve-volume-bindings) | Support modern virtio-blk, AHCI for SATA drives and NVMe. Distinguish transport from media. |
| [HW-01](../../hardware-profiles.md#accepted-choices) | Define hardware by discoverable capabilities. |
| [HW-04](../../hardware-profiles.md#processor-and-platform-requirements) | Use PCIe ECAM, with MSI-X preferred or MSI for interrupt-driven PCI devices. |
| [Device ownership and driver exit](../../hardware-profiles.md#processor-and-platform-requirements) | Give each isolatable group one security owner. On driver exit, quiesce the device, stop interrupts, revoke DMA mappings and quarantine anything that cannot be safely reclaimed. |
| [HW-16](../../hardware-profiles.md#moving-an-installation) | Discover the current hardware at each boot and recheck dependencies even when a replacement occupies the same slot. |
| [HW-12](../../hardware-profiles.md#gpu-driver-strategy) | GPU drivers are native user-space services that can reuse outside components, and each stays replaceable by a fully custom driver. |
| [HW-15](../../hardware-profiles.md#hardware-acceleration) | Qualify compute and media capabilities separately from graphics. Bound each client's work and memory, and verify safe reclamation on device loss. |
| [Keyboard](../../hardware-profiles.md#window-focus-and-keyboard-input) | Exercise a virtual keyboard before xHCI and USB HID. |

## Missing and open

- **General discovery.** No PCI manager, bridges or enumeration beyond the fixed slots.
- **Configuration access.** No ECAM, so extended PCIe capabilities are out of reach.
- **Interrupts.** One vector per device.
- **Device classes.** No USB, hotplug or physical device drivers.
- **Driver restart.** Block and keyboard drivers are not restarted ([manual 9.12](../../../manual/09-init-and-supervision.md#912-what-is-not-supervised-yet)).
- **Concurrency.** One outstanding request per storage volume, and one volume per controller.

## Related topics

[11 · DMA and IOMMU](11-dma-and-iommu.md) · [13 · Storage stack](../c-data/13-storage-stack.md) · [27 · Graphics stack](../f-user-facing/27-graphics-stack.md) · [28 · Input](../f-user-facing/28-input.md) · [39 · Firmware and platform tables](39-firmware-and-platform-tables.md) · [41 · Hardware errors and device health](41-hardware-errors-and-device-health.md)

## Where to look

- **Source.** [`kernel/device.odin`](../../../../kernel/device.odin), [`kernel/virtio_gpu.odin`](../../../../kernel/virtio_gpu.odin), [`shared/virtio/`](../../../../shared/virtio/), drivers under [`user/`](../../../../user/).
- **Tests.** [`tools/test_storage.py`](../../../../tools/test_storage.py), [`tools/test_pointer.py`](../../../../tools/test_pointer.py), [`kernel/boot_test.odin`](../../../../kernel/boot_test.odin).
- **Manual.** [Devices and drivers](../../../manual/10-devices-and-drivers.md), [What is not supervised yet](../../../manual/09-init-and-supervision.md#912-what-is-not-supervised-yet).
