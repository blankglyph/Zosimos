# 10 · Device discovery and drivers

[Design by topic](../README.md) › [B · Hardware](README.md) · Previous: [9 · Time](../a-kernel-core/09-time.md) · Next: [11 · DMA and IOMMU](11-dma-and-iommu.md)

**Status · Partial.** The paired Q35 kit discovers devices at boot and checks live role matches within one trusted group. Diagnostics retain fixed slots. A diagnostic matches one pointer in user space. General firmware discovery, installed driver selection, USB, hotplug and general driver restart remain open.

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
| Find | Walk the buses and list what is present | A bounded read-only walk from bus 0 follows configured PCI bridges. |
| Identify | Read IDs, class and capabilities. Tell two identical devices apart. | One entry per observed function for this boot. Matching IDs and addresses cannot establish continuity after replacement. |
| Match | Choose a driver, or report that none fits | The [paired coordinator](../../../../user/hwcoord/main.odin) chooses approved builds for observed functions. A [separate test](../../../../tools/test_pci.py) runs the user-space matcher before requesting a pointer grant. |
| Grant | Give the driver only its registers, interrupt and DMA memory | Kernel-checked device grants |
| Supervise | Notice failure and decide whether to restart | Paired init watches the keyboard and optional pointer. Block drivers have no restart. The displays have limited recovery. |
| Release | Stop the device and reclaim what it used | The kernel checks the recorded function before disabling it and quarantines DMA memory |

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

### Who owns discovery

[ADR 131](../../decisions.md#131--keep-pci-ownership-checks-in-the-kernel) divides the work at the point where a mistake could give one owner access to another owner's resources.

| Responsibility | Authority | Reason |
|---|---|---|
| Establish valid PCI paths, competing address ranges and which functions can be isolated | Kernel | A proposed device list can omit a competing device. A grant must remain safe even if the service making the request fails. |
| Choose a driver, interpret device-specific features and quirks, name devices and decide when to retry | Supervised user-space services | These choices can change without changing the kernel or interrupting unrelated drivers. |
| Configure queues and serve storage, input or display operations | Authorized user-space driver | Only the selected owner needs access to the device. Its clients use narrower operations. |
| Validate, issue and revoke mappings, interrupt delivery and DMA access | Kernel | The driver cannot certify its own isolation or declare old transactions safe to forget. |

**Example.** A tablet behind a bridge can have exactly the same identifiers as a tablet on the root bus. The path distinguishes them during the current boot. Before letting a driver own either, the kernel must account for other functions that could reach the same memory or bypass the expected isolation. An unsupported card still matters to this check. Where isolation is shared, the [group](11-dma-and-iommu.md) has one security owner. A reset can separately affect several devices. A driver for a USB controller can serve several child devices without giving any client ownership of the controller.

**On change.** A driver request refers to a particular live function. If a bridge changes, check its descendants again before granting access. Retire stale references, contain the old device and prevent a delayed interrupt setup or teardown from programming its replacement. Seeing the same IDs again cannot restore the old grant. Keep independent functions running when their isolation can still be established.

This is the intended [microkernel boundary](../a-kernel-core/01-kernel-architecture.md). The cost is privileged code that must handle malformed topology. Restrict parsing to facts required for protection, bound the work, and leave policy, complex firmware methods and device protocols in user space. Ordinary input events and frame submissions require no bus walk.

### Diagnostic boot walk

The [boot inventory](../../../../kernel/pci.odin) recognizes a single PC or Q35 host bridge. Each step checks one possible function. The walk checks all eight functions at each slot, follows only increasing secondary bus numbers within their parent range and rejects overlapping sibling routes. It supports up to 32 buses including the root and 128 functions. A malformed route, unsupported header or exhausted table prevents publication of the entire inventory. All grants dependent on it then fail. The [guest scenarios](../../../../tools/test_pci.py) compare the inventory with QEMU and check keyboard delivery with a tablet behind a bridge.

This run happens once before scheduling. It reads endpoint base address registers (BARs) without changing device state. Paired grants compare read-only model extents against all recorded functions. Only the separate fixed-slot diagnostics size BARs by writing. The inventory supplies one internal record per function for this boot. A changed ID, class, revision, header type, endpoint BAR or bridge bus route detected during revalidation retires that path for the boot. An identical replacement between checks is undetectable here. There is no live rescan.

The kernel reads configuration space through the legacy I/O ports, which reach only the first 256 bytes of each function. PCIe features such as error reporting and access control between devices live in the extended space beyond that. Reaching it needs ECAM, which the target requires and the kernel does not use yet.

Firmware assigns register addresses. The kernel checks the requested mapping against the fixture rules. Complete address conflict and isolation checks remain open.

### Live device references

A service may finish choosing a tablet driver after the tablet has been replaced. Both tablets can have identical IDs and occupy the same slot. Under [ADR 133](../../decisions.md#133--identify-live-pci-functions-by-lifetime) the service must return the lifetime it observed. A detected replacement ends that lifetime. An unrelated card changing leaves the selection usable if the two paths and protection requirements are independent.

[Kernel bootstrap](../../../../kernel/task.odin) gives init a read-only [view](../../../../shared/abi/pci.odin) of the fixed roles. Each populated entry holds a nonzero lifetime, PCI ID and class/revision. A missing entry or incompatible view cannot supply a lifetime. The number is meaningful only in this boot and grants no access. The kernel checks the caller separately. A detected bridge change retires its subtree. Losing the single host root invalidates the whole inventory. Retirement alone cannot stop an active device or make its memory safe to reuse.

### Choosing a driver

[ADR 132](../../decisions.md#132--select-drivers-from-approved-declarations) separates three questions. A driver author declares what the build can operate. System policy decides which builds may serve this device and role. The kernel checks whether the proposed access is safe.

For example, a generic tablet driver might support a whole PCI class. A vendor driver might list a specific product and revision range. Both can be compatible. A more detailed declaration earns no extra priority. An approved user preference wins when eligible. Otherwise use the reviewed system default or the only compatible authorized driver. With several remaining candidates and no decision, leave the device offline and explain the ambiguity. Two identical tablets are two independent matching requests. Selecting a driver for either one says nothing about which one should control the cursor.

The [selector](../../../../shared/drivers/match.odin) evaluates at most 16 builds and eight rules per build. A rule names a base class and subclass, an optional vendor and device pair, and an inclusive revision range. Multiple rules in one declaration still describe one candidate. The caller supplies approval and preference separately. The selector rejects incomplete or malformed eligible declarations and never takes a winner from a truncated list. These are internal diagnostic limits. There is no installed driver file format yet.

**From selection to use.** Check the selected build and live device again before granting access. Let only that driver validate device-specific behaviour. In the [pointer diagnostic](../../../../user/init/pointer_probe.odin), an [isolated matcher](../../../../user/matcher/main.odin) receives only the pointer observation. Its one-use completion ties the reply to this request and the single approved pointer build. Init requires an exact lifetime match before requesting the fixed grant. The kernel checks that same lifetime again before probing the device. Init observes the driver's first ready indication without consuming the report. The observer receives a pointer endpoint only after the driver has checked the buttons, axes and mode and enabled its queue.

**Two different timeouts.** A stalled matcher has no hardware access. A stalled driver may already have written registers or prepared DMA. The diagnostic stops the failed task, withholds the pointer endpoint and retains the existing one-attachment limit. A general supervisor can try another driver only after a proven refusal before hardware effects or verified safe retirement. A process exit alone cannot establish that the device has stopped.

**Current boot.** The [compiled declarations](../../../../shared/drivers/boot.odin) also run inside the block, keyboard, pointer and Virtio GPU drivers. Each checks the read-only grant before requesting interrupts or programming hardware. The [paired boot](../../../../user/init/hardware.odin) requests one session-bound selection before direct grants. A clean loss before commitment permits a bounded rematch of an unissued role. The default 64-descriptor keyboard and separate 32-entry build compete in the same sealed set. The kernel requires a unique GPU and keyboard. For data it can expose up to three candidates. [Init](../../../../user/init/storage.odin) checks for one matching drive before any volume lookup. The profile still assumes trusted DMA.

### Shared hardware ownership

[ADR 134](../../decisions.md#134--keep-one-security-owner-per-isolation-group) separates the security owner from the processes doing the work. A graphics driver and an HDMI audio driver can run separately even when both functions belong to one [isolation group](11-dma-and-iommu.md#isolation-groups). Both must be trusted for the group. The kernel gives each driver only its own register windows, notifications and buffers. The owner coordinates changes to access. It need not forward each audio buffer or frame.

If the audio driver exits, its clients lose that route. Whether graphics can continue depends on what the audio hardware can still reach and which functions a recovery action would disturb. Never infer the scope of a reset from process boundaries or group membership. A component lacking group trust can use a narrow service offered by a trusted driver where one exists.

**Current boot.** Without remapping, all the fixture's DMA drivers already share trust. The [boot claim](../../../../kernel/pci_claim.odin) pins the permitted roles to the actual inventory entries and gives critical init sole authority to assign them. Each direct grant goes to a distinct building task. The kernel checks the role and original lifetime again at attachment. A driver cannot reassign a peer. The diagnostic relies on init and the boot archive for driver selection. The kernel has no evidence of independently isolatable groups on this path.

### Resource plans

An [approved build](#choosing-a-driver) declares complete modes for its role. A network device might require one queue and one interrupt vector, with an optional mode using eight of each. The service may select the smaller mode if only one vector is available. It cannot invent a different combination. A register request names a device-relative range. The kernel derives addresses, checks ownership and refuses any mapping that would expose other controls.

Under [ADR 142](../../decisions.md#142--reserve-device-resources-before-activation), reserve known mandatory capacity together before programming the device. A reservation grants no access. Recheck each stage against the current hardware, policy and grant. Allow bounded requests at specified stages for capabilities learned during setup. If an upgrade fails, keep the original configuration only while it remains safe. After uncertain effects, require containment and retirement before handing resources to a new driver. Keep the control service out of ordinary device traffic.

### Device grants

Only init can attach a device, and only to a child it is still building. `ATTACH(control, slot, driver, lifetime)` uses logical roles on paired Q35. Roles 5–7 cover data, 8 the GPU, 9 the primary keyboard and 11 the optional pointer. Roles 2 and 3 identify the standby keyboard and pointer. In the fixed-slot diagnostics these numbers refer to bus 0 slots ([manual 10.2](../../../manual/10-devices-and-drivers.md#102-device-grants)):

| Slot | Device | Driver |
|---|---|---|
| 4 | Bochs display | [Display service](../../../../user/display/main.odin) |
| 5, 6, 7 | Modern virtio-blk, QEMU NVMe or a [separate Intel AHCI controller](../../decisions.md#sata-data-disks) | [Block driver](../../../../user/block/) |
| 8 | Virtio-GPU 2D (release grid or serial diagnostic) | Display service |
| 9 | Virtio keyboard | [Keyboard driver](../../../../user/keyboard/main.odin) |
| 11 | Virtio tablet in the paired kit, tablet or mouse in diagnostics | [Pointer driver](../../../../user/pointer/main.odin) |

The kernel rechecks the recorded function, applies the slot’s ID, class and BAR requirements, and rejects overlaps with existing device grants. It maps four things into the driver's device window at `0x48000000`:

- The register BAR, uncached.
- Eight zeroed, pinned DMA frames.
- A read-only info page with PCI configuration and the DMA addresses.
- For storage, one 4 KiB exchange page.

The [fixture budget](../../../../kernel/pci_resources.odin) covers the grant, mapping tables, DMA frames, any exchange page or graphics backing and the interrupt resources. It excludes frames held for other tasks and checks launch headroom before probing. The diagnostic assumes one active CPU and known idle devices. It still sizes BARs with reversible configuration writes.

Attachment enables memory decoding and leaves bus mastering and legacy interrupts disabled. The driver checks the read-only offer against its [compiled modes](../../../../shared/drivers/resources.odin). On [activation](../../../manual/10-devices-and-drivers.md#102-device-grants) the kernel checks the exact offer, live path and interrupt layout, installs any reserved interrupt and enables bus mastering. Storage can poll. Input and paired presentation require an interrupt. General negotiation and isolated DMA remain open.

```mermaid
flowchart LR
    I["Init"] -->|"ATTACH slot 5 and lifetime<br/>to a child being built"| K{"Kernel checks IDs,<br/>class and BAR layout"}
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

A driver receives its reserved interrupt handle at activation. The kernel programs MSI-X or MSI itself, with one vector per device, and keeps the vector table out of the driver's mapping. The driver receives a Device_IRQ capability and waits for it with WAIT_ANY alongside its other events ([3 · Interrupts](../a-kernel-core/03-interrupts-exceptions-and-system-calls.md)).

### Talking to clients

A filesystem provider receives only the storage driver's exchange page, not its registers or DMA frames. It sends BLOCK requests on an endpoint and exchanges one block at a time. The serial console gets a Port capability limited to the eight COM1 registers and the COM1 interrupt.

A [storage command issuer](../c-data/13-storage-stack.md#boot-write-protection) binds the authorized data range to the current device lifetime. The provider cannot override the range or submit hardware descriptors. Restrict every alternate path to the same disk, including administrative queues and other functions of the controller.

### Driver supervision

[ADR 148](../../decisions.md#148--separate-driver-ownership-from-coordination) separates the service arranging hardware changes from the owners that keep drivers running. A coordinator crash while adding a USB audio interface should leave an existing display and keyboard working. If a controller owner fails, include every dependent device in containment. Check the [reset scope](../../decisions.md#138--coordinate-resets-across-affected-owners) before disturbing a controller shared with the keyboard.

A replacement coordinator gets a fresh session. It can ask what happened to a particular driver. It cannot infer from a missing reply that launch failed. Compare the current grant, service readiness and any retained exit against the same device lifetime, group, owner and driver instance. Discard stale results. [The diagnostic](../../../manual/10-devices-and-drivers.md#driver-supervision) exercises these checks without changing hardware ownership.

### Driver lifecycle

A slot with a DMA-capable device can be attached once per boot. When its driver exits, the kernel checks the recorded function before disabling the interrupt, bus mastering and decoding. A detected mismatch suppresses configuration writes to the changed function. DMA memory stays quarantined until reboot because the device might still have an outstanding transfer ([manual 10.6](../../../manual/10-devices-and-drivers.md#106-when-a-driver-exits)).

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
| Paired keyboard | The driver can answer a separate check and wait for F12. | One [verified standby](../../../manual/12-terminal-and-input.md#128-recovery) can offer F12. Without a host focus link both paths also require F11 at a second prompt. |
| Paired pointer | One attempt to resynchronize after a lost read, with F11 confirmation. | One [verified spare](../../../manual/12-terminal-and-input.md#input-recovery-and-its-limits) can take over after F11. |
| Serial Bochs display | None | Replaced up to three times. It uses no DMA. |

### Reset authority

Suppose the only way to restart a network adapter is to reset a bus that also carries an SSD. A game may lose its connection. Interrupting an outstanding save could also leave the user unsure which version of a file reached the disk. [ADR 138](../../decisions.md#138--coordinate-resets-across-affected-owners) lets a supervisor coordinate recovery only when it can protect both operations.

1. Prefer a verified local operation. For a wider reset, the kernel establishes which functions the method can affect. Each owner accounts for its dependent clients.
2. Prepare those owners against one attempt and deadline. Hold back conflicting work. Require healthy owners to reach a safe point and independent confirmation that failed participants are contained. Preserve uncertain writes for reconciliation.
3. Recheck the complete set, authority, holds and operation lifetimes at execution. A changed dependency, veto or timeout before execution cancels the attempt. Unwind every preparation, even if its reply arrived late.
4. After issuing the reset, a lost completion means the outcome is uncertain. Keep affected access contained. Verify retirement before resuming. A retry with a wider scope needs separate approval. Emergency containment remains possible independently.

**Diagnostic limits.** The [Virtio drivers](../../../../shared/virtio/pci.odin) check their local grant before in-service reset and again after acknowledgement. These trusted drivers still have writable registers. A check cannot prevent arbitrary writes through an existing mapping. Keep controls with wider effects behind an enforceable boundary on protected hardware.

The [user-space review](../../../../shared/drivers/reset.odin) handles one attempt against up to 16 supplied function records, including cancellation, lost completion and cleanup. Each record identifies a function lifetime, owner and grant. The [host cases](../../../../shared/drivers/reset_test.odin) supply synthetic evidence. There is no live impact discovery, cross-owner admission barrier or bus-reset operation.

### Controllers with many devices

A USB controller is one PCI function with one owner, yet it can carry a keyboard, a camera and a drive at once. Its driver therefore becomes a provider of further devices. Each needs its own narrow grant, and a reset of the controller interrupts all of them. The same pattern applies to a storage controller with several drives. Nothing of this kind runs yet: each block driver serves one volume on its own controller.

An [audio interface](../f-user-facing/29-audio/hardware.md) illustrates a second boundary. One USB device may offer audio streams, MIDI ports and an onboard mixer. Some operations may share a clock or reset while others can continue independently.

### What a design must decide

The authority boundary is settled. These questions remain open.

- **Persistent identity.** Which evidence lets a user preference follow a device across boots without transferring authority?
- **Declaration format.** Which additional fields do real drivers need, and how are declarations authenticated and bound to installed builds?
- **Resources.** Does the kernel accept only addresses assigned by firmware, or can it assign them, including the address windows of bridges?
- **Boot order.** Which drivers must be available before the first volume can be read, and where are they loaded from?
- **Reset mechanisms.** Which platform evidence can establish the effect of each reset method and which registers need mediated access?
- **Restart.** What proves that a device is safe to hand to a new driver without a reboot? What do its clients see meanwhile?
- **Removal.** How do planned ejection and surprise removal differ for the driver, its clients and the user?
- **New USB devices.** Does a newly connected keyboard or drive need approval? What about a device that claims to be both?
- **Driver supply.** Who may provide a driver, and how is it verified and updated ([34 · Software installation and updates](../g-lifecycle/34-software-installation-and-updates.md))?
- **Feedback.** What does the user learn about a device that is unsupported, denied or failed?

## Design decisions

| Record | Choice |
|---|---|
| [ADR 003](../../decisions.md#003--separate-mechanism-from-policy) | The kernel enforces port access, register mappings and interrupt ownership. Drivers and block services run in user space. |
| [ADR 131](../../decisions.md#131--keep-pci-ownership-checks-in-the-kernel) | Establish PCI ownership facts in the kernel. Match, name and supervise drivers in user space. |
| [ADR 132](../../decisions.md#132--select-drivers-from-approved-declarations) | Filter approved builds by compatibility, resolve preferences and defaults in user space and verify activation before publication. |
| [ADR 133](../../decisions.md#133--identify-live-pci-functions-by-lifetime) | Use a fresh name per observed function lifetime and verify authority independently. |
| [ADR 134](../../decisions.md#134--keep-one-security-owner-per-isolation-group) | Permit several jointly trusted direct drivers under one kernel-enforced group claim. |
| [ADR 138](../../decisions.md#138--coordinate-resets-across-affected-owners) | Use the narrowest safe reset. Coordinate shared effects across owners and require verified retirement. |
| [ADR 142](../../decisions.md#142--reserve-device-resources-before-activation) | Reserve complete known device requirements and revalidate each stage of access. |
| [ADR 146](../../decisions.md#146--protect-boot-storage-at-command-submission) | Keep final command construction and storage range enforcement together in trusted user space. |
| [ADR 148](../../decisions.md#148--separate-driver-ownership-from-coordination) | Separate coordination of changes from ownership of running drivers. |
| [ADR 149](../../decisions.md#149--stage-essential-boot-drivers-before-firmware-exit) | Stage the full essential set for the profile. Activate only approved matches for current devices. |
| [ADR 025](../../decisions.md#025--publish-complete-saves-and-preserve-volume-bindings) | Support modern virtio-blk, AHCI for SATA drives and NVMe. Distinguish transport from media. |
| [HW-01](../../hardware-profiles.md#accepted-choices) | Define hardware by discoverable capabilities. |
| [HW-04](../../hardware-profiles.md#processor-and-platform-requirements) | Use PCIe ECAM, with MSI-X preferred or MSI for interrupt-driven PCI devices. |
| [Device ownership and driver exit](../../hardware-profiles.md#processor-and-platform-requirements) | Give each isolatable group one security owner. On driver exit, quiesce the device, stop interrupts, revoke DMA mappings and quarantine anything that cannot be safely reclaimed. |
| [HW-16](../../hardware-profiles.md#moving-an-installation) | Discover the current hardware at each boot and recheck dependencies even when a replacement occupies the same slot. |
| [HW-12](../../hardware-profiles.md#gpu-driver-strategy) | GPU drivers are native user-space services that can reuse outside components, and each stays replaceable by a fully custom driver. |
| [HW-15](../../hardware-profiles.md#hardware-acceleration) | Qualify compute and media capabilities separately from graphics. Bound each client's work and memory, and verify safe reclamation on device loss. |
| [Keyboard](../../hardware-profiles.md#window-focus-and-keyboard-input) | Exercise a virtual keyboard before xHCI and USB HID. |

## Missing and open

- **General discovery.** No general firmware roots, service-facing inventory, installed driver matching or live hardware replacement.
- **Configuration access.** No ECAM, so extended PCIe capabilities are out of reach.
- **Interrupts.** One vector per device.
- **Device classes.** No USB, hotplug or physical device drivers.
- **Driver restart.** Block drivers stay offline after exit. Paired input recovery uses a distinct spare and keeps failed device resources quarantined ([manual 9.12](../../../manual/09-init-and-supervision.md#912-what-is-not-supervised-yet)).
- **Concurrency.** One outstanding request per storage volume, and one volume per controller.

## Related topics

[11 · DMA and IOMMU](11-dma-and-iommu.md) · [13 · Storage stack](../c-data/13-storage-stack.md) · [27 · Graphics stack](../f-user-facing/27-graphics-stack.md) · [28 · Input](../f-user-facing/28-input.md) · [39 · Firmware and platform tables](39-firmware-and-platform-tables.md) · [41 · Hardware errors and device health](41-hardware-errors-and-device-health.md)

## Where to look

- **Source.** [`kernel/pci_resources.odin`](../../../../kernel/pci_resources.odin), [`kernel/pci_claim.odin`](../../../../kernel/pci_claim.odin), [`kernel/pci.odin`](../../../../kernel/pci.odin), [`kernel/device.odin`](../../../../kernel/device.odin), [`kernel/virtio_gpu.odin`](../../../../kernel/virtio_gpu.odin), [`shared/virtio/`](../../../../shared/virtio/), drivers under [`user/`](../../../../user/).
- **Tests.** [`shared/drivers/resources_test.odin`](../../../../shared/drivers/resources_test.odin), [`kernel/pci_resources_test.odin`](../../../../kernel/pci_resources_test.odin), [`shared/drivers/reset_test.odin`](../../../../shared/drivers/reset_test.odin), [`kernel/pci_claim_test.odin`](../../../../kernel/pci_claim_test.odin), [`shared/drivers/match_test.odin`](../../../../shared/drivers/match_test.odin), [`kernel/pci_test.odin`](../../../../kernel/pci_test.odin), [`tools/test_pci.py`](../../../../tools/test_pci.py), [`tools/test_storage.py`](../../../../tools/test_storage.py), [`tools/test_pointer.py`](../../../../tools/test_pointer.py), [`kernel/boot_test.odin`](../../../../kernel/boot_test.odin).
- **Manual.** [Devices and drivers](../../../manual/10-devices-and-drivers.md), [What is not supervised yet](../../../manual/09-init-and-supervision.md#912-what-is-not-supervised-yet).

<!-- decision-index -->
## Decision coverage

[Code, checks and obligations](../../coverage.md) · Run `python3 tools/decisions.py lookup topic:10` for the full list.

**Live**

- [003 · Separate mechanism from policy](../../decisions.md#003--separate-mechanism-from-policy)
- [044 · Schedule key repeat in the input service](../../decisions.md#044--schedule-key-repeat-in-the-input-service)
- [059 · Sample queued key releases before repeating](../../decisions.md#059--sample-queued-key-releases-before-repeating)
- [082 · Retry a stopped desktop through the boot devices](../../decisions.md#082--retry-a-stopped-desktop-through-the-boot-devices)
- [087 · Present complete images through Virtio-GPU 2D](../../decisions.md#087--present-complete-images-through-virtio-gpu-2d)

**Partial**

- [024 · Qualify hardware by profile](../../decisions.md#024--qualify-hardware-by-profile)
- [025 · Publish complete saves and preserve volume bindings](../../decisions.md#025--publish-complete-saves-and-preserve-volume-bindings)
- [034 · Run a dedicated input service per graphical session](../../decisions.md#034--run-a-dedicated-input-service-per-graphical-session)
- [085 · Release each buffer after its last use](../../decisions.md#085--release-each-buffer-after-its-last-use)
- [126 · Bind storage to the selected installation](../../decisions.md#126--bind-storage-to-the-selected-installation)
- [131 · Keep PCI ownership checks in the kernel](../../decisions.md#131--keep-pci-ownership-checks-in-the-kernel)
- [132 · Select drivers from approved declarations](../../decisions.md#132--select-drivers-from-approved-declarations)
- [133 · Identify live PCI functions by lifetime](../../decisions.md#133--identify-live-pci-functions-by-lifetime)
- [134 · Keep one security owner per isolation group](../../decisions.md#134--keep-one-security-owner-per-isolation-group)
- [138 · Coordinate resets across affected owners](../../decisions.md#138--coordinate-resets-across-affected-owners)
- [142 · Reserve device resources before activation](../../decisions.md#142--reserve-device-resources-before-activation)
- [146 · Protect boot storage at command submission](../../decisions.md#146--protect-boot-storage-at-command-submission)
- [147 · Preserve the origin of the opened boot volume](../../decisions.md#147--preserve-the-origin-of-the-opened-boot-volume)
- [148 · Separate driver ownership from coordination](../../decisions.md#148--separate-driver-ownership-from-coordination)
- [149 · Stage essential boot drivers before firmware exit](../../decisions.md#149--stage-essential-boot-drivers-before-firmware-exit)
- [151 · Check physical ranges and live claims together](../../decisions.md#151--check-physical-ranges-and-live-claims-together)
- [152 · Size frame stacks by admitted memory](../../decisions.md#152--size-frame-stacks-by-admitted-memory)
- [153 · Map managed RAM through a sparse supervisor region](../../decisions.md#153--map-managed-ram-through-a-sparse-supervisor-region)
- [154 · Limit device addresses to verified paths](../../decisions.md#154--limit-device-addresses-to-verified-paths)
- [155 · Preserve independent evidence for each regression case](../../decisions.md#155--preserve-independent-evidence-for-each-regression-case)
- [157 · Recover a stalled pointer without replaying input](../../decisions.md#157--recover-a-stalled-pointer-without-replaying-input)
- [158 · Keep a spare pointer available on paired Q35](../../decisions.md#158--keep-a-spare-pointer-available-on-paired-q35)
- [159 · Recover the desktop with a standby keyboard](../../decisions.md#159--recover-the-desktop-with-a-standby-keyboard)
- [160 · Identify standby input by a dedicated Q35 port](../../decisions.md#160--identify-standby-input-by-a-dedicated-q35-port)
- [162 · Retire a persistently unresponsive primary keyboard driver](../../decisions.md#162--retire-a-persistently-unresponsive-primary-keyboard-driver)
- [164 · Acknowledge host input interruptions independently](../../decisions.md#164--acknowledge-host-input-interruptions-independently)
- [165 · Warn outside a failed guest display](../../decisions.md#165--warn-outside-a-failed-guest-display)
- [166 · Bound v0.2.0 to one desktop and an installed editor](../../decisions.md#166--bound-v020-to-one-desktop-and-an-installed-editor)
- [171 · Account for work in hierarchical resource groups](../../decisions.md#171--account-for-work-in-hierarchical-resource-groups)
- [175 · Back committed memory and reclaim idle caches by agreement](../../decisions.md#175--back-committed-memory-and-reclaim-idle-caches-by-agreement)
- [HW-01 · Modern hardware](../../hardware-profiles.md#accepted-choices)
- [HW-04 · Processor system features](../../hardware-profiles.md#accepted-choices)
- [HW-12 · GPU driver strategy](../../hardware-profiles.md#accepted-choices)
- [HW-13 · GPU hardware](../../hardware-profiles.md#accepted-choices)
- [HW-16 · Hardware changes and installation portability](../../hardware-profiles.md#accepted-choices)

**Design**

- [172 · Guarantee approved minimums and share spare capacity](../../decisions.md#172--guarantee-approved-minimums-and-share-spare-capacity)
- [176 · Share accelerators fairly and bound interactive preference](../../decisions.md#176--share-accelerators-fairly-and-bound-interactive-preference)
- [177 · Share storage I/O fairly and advance urgent dependencies](../../decisions.md#177--share-storage-io-fairly-and-advance-urgent-dependencies)
- [178 · Reserve timed service and verify end-to-end bounds separately](../../decisions.md#178--reserve-timed-service-and-verify-end-to-end-bounds-separately)
- [179 · Negotiate complete resource configurations for each job](../../decisions.md#179--negotiate-complete-resource-configurations-for-each-job)
- [187 · Recover recording segments independently of the selected edit](../../decisions.md#187--recover-recording-segments-independently-of-the-selected-edit)
- [188 · Pursue atomic incremental file revisions](../../decisions.md#188--pursue-atomic-incremental-file-revisions)
- [HW-05 · Platform](../../hardware-profiles.md#accepted-choices)
- [HW-15 · Hardware acceleration](../../hardware-profiles.md#accepted-choices)

**Tentative**

- [136 · Share audio devices while protecting active streams](../../decisions.md#136--share-audio-devices-while-protecting-active-streams)
- [137 · Negotiate audio streams through one native interface](../../decisions.md#137--negotiate-audio-streams-through-one-native-interface)
- [139 · Preserve user choices when audio devices change](../../decisions.md#139--preserve-user-choices-when-audio-devices-change)
- [145 · Relate independent audio clocks to a common timeline](../../decisions.md#145--relate-independent-audio-clocks-to-a-common-timeline)

<!-- /decision-index -->
