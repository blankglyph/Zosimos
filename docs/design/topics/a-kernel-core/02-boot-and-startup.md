# 2 · Boot and startup

[Design by topic](../README.md) › [A · Kernel core](README.md) · Previous: [1 · Kernel architecture](01-kernel-architecture.md) · Next: [3 · Interrupts, exceptions and system calls](03-interrupts-exceptions-and-system-calls.md)

**Status: Partial.** The UEFI loader starts the kernel, and init brings up the shell or graphical desktop. The main Q35 shells can restart and power off the guest. The [graphical walkthrough](../../../guides/getting-started.md) uses the same boot and data images across reboot. Run `make test-mvp` for the [continuous acceptance scenario](../../../manual/18-roadmap-and-limits.md#185-acceptance-test).

## Overview

Booting gets a machine from power-on to a usable system. Firmware initializes the hardware and loads a bootloader. The bootloader loads the kernel and describes the machine to it. The kernel sets up the CPU and memory, then starts the first user process, which starts everything else. At shutdown or reboot, the graphical shell waits for storage. Init rechecks foreground jobs, retained drafts and provider readiness before the platform power change.

Each stage trusts the one before it. A secure design limits what each stage parses and passes on, so a later stage depends on as little as possible.

## How it works

**Chain of stages.** Each stage parses only what the next one needs ([manual 3.1](../../../manual/03-boot.md#31-responsibilities)):

| Stage | Parses | Hands over |
|---|---|---|
| OVMF firmware | The FAT boot volume | The loader image and boot services |
| [Loader](../../../../loader/main.odin) | Kernel and init ELF headers, the ustar index, ACPI tables, the display mode | A versioned `Boot` record with page recipes, never firmware pointers |
| [Kernel](../../../../kernel/main.odin) | Only the `Boot` record and the UEFI memory map | A running init with read-only access to the boot bundle |
| [Init](../../../../user/init/main.odin) | The application index and later boot executables | Services and applications with scoped grants |
| [Installed program loader](../../../../user/appload/main.odin) | The selected installed build | A checked load plan and executable bytes for init |

```mermaid
sequenceDiagram
    participant FW as OVMF firmware
    participant L as Loader
    participant K as Kernel
    participant I as Init
    participant S as Services
    FW->>L: start BOOTX64.EFI
    L->>FW: read KERNEL.ELF, BOOT.TAR, BOOT.CRC
    L->>L: check CRC32, validate kernel and init images
    L->>FW: display mode, ACPI tables, memory map
    L->>FW: ExitBootServices
    L->>K: jump with the Boot record
    Note over FW: firmware services are gone from here on
    K->>K: CPU tables, NX and WP, page tables
    K->>K: build init with FACTORY, PORT, FRAME_STATS
    K->>K: calibrate the local APIC timer on Q35
    K->>I: enter ring 3
    I->>I: validate the application index
    I->>S: start display, storage, input, terminals, desktop and shells
```

**Loader.** The UEFI loader `BOOTX64.EFI` runs while firmware services are still available:

1. Require NX support, then open the volume it was loaded from.
2. Allocate early buffers and transition tables below 256 MiB.
3. [Record the opened volume](../../../manual/03-boot.md#boot-origin-evidence) before reading `KERNEL.ELF`, `BOOT.TAR` and `BOOT.CRC`. Recheck it after the reads. Check the bundle’s CRC32 and validate the kernel and init images.
4. [Place the segments](../../../../loader/placement.odin) in available physical runs, keeping the linked addresses. Record the GOP mode.
5. Fetch the final memory map, check coverage and permissions, rebuild the temporary supervisor tables, read ACPI tables (MCFG, FADT, MADT) and call `ExitBootServices`, retrying up to three times if the map changed.
6. Switch to those tables and enter the kernel with the handoff record at its supervisor address.

**Kernel.** The kernel installs its GDT, task state segment and interrupt table, and enables NX and write protection. It then builds the frame allocator and page tables and creates init in task slot 0 with three bootstrap capabilities: `FACTORY`, `PORT` and `FRAME_STATS`. Init is *essential*, so its failure halts the machine. On Q35 the kernel calibrates a local APIC timer to replace the PIT, then enters the scheduler.

**Init.** Init validates the application index. The paired kit starts temporary storage, checks the selected devices and reserves essential capacity before attaching the display. See the [boot sequence](../../../manual/09-init-and-supervision.md#94-boot-sequence).

- **Graphical path.** The grid needs a display of at least 660 × 344, its boot programs and a keyboard that answers with an active grant. Init starts the input service, two terminal sessions and the desktop supervisor, then supervises both shells. COM1 is unnecessary.
- **Serial path.** Serial profiles use an essential console and one supervised shell. After a paired startup refusal, init requires a [verified UART](../../../manual/10-devices-and-drivers.md#107-serial-console) to reach this path. The normal paired launcher disconnects COM1, so init continues supervising storage without an interactive shell.

```mermaid
flowchart TD
    A["Check the ABI version,<br/>validate the application index"] -->|invalid| X["Init exits:<br/>the system halts"]
    A --> D["Check startup requirements<br/>and try the display"]
    D --> Q{"Display at least 660 × 344,<br/>grid programs present,<br/>keyboard answers?"}
    Q -->|yes| G["Graphical path:<br/>storage, input service,<br/>two terminal sessions,<br/>desktop, two shells"]
    Q -->|no| P{"Paired build without<br/>a verified console?"}
    P -->|yes| N["Supervise storage<br/>without a shell"]
    P -->|no| S["Serial path:<br/>essential console,<br/>storage, one shell"]
    G --> L["Supervision loop<br/>for the rest of the boot"]
    S --> L
```

The separate Virtio-GPU console uses the serial path. The [paired Virtio-GPU image](../../../manual/11-graphics-and-display.md#paired-scanout) follows the graphical path.

## Design decisions

| Record | Choice |
|---|---|
| [ADR 001](../../decisions.md#001--own-the-kernel-and-boot-path) | The loader reads the kernel and a read-only boot bundle, validates the initial images, takes the final memory map, exits boot services and passes a versioned handoff. |
| [ADR 147](../../decisions.md#147--preserve-the-origin-of-the-opened-boot-volume) | Preserve the actual boot source before firmware exit. Resolve it in isolated user space and check the live binding before granting writes. |
| [ADR 149](../../decisions.md#149--stage-essential-boot-drivers-before-firmware-exit) | Stage every essential route before firmware exit and keep restart sources independent of mounted storage. |
| [ADR 002](../../decisions.md#002--one-reproducible-machine-shape) | Diagnostic QEMU machines: PC with PIT and serial, Q35 without PIT and HPET. The kernel links at virtual 64 MiB. |
| [ADR 014](../../decisions.md#014--separate-executable-selection-from-boot-packaging) | A read-only boot index maps public command selectors to archive keys. |
| [ADR 037](../../decisions.md#037--keep-init-minimal-and-responsive) | Init bootstraps trusted services, holds process creation authority and distributes explicit grants. |
| [ADR 078](../../decisions.md#078--require-a-live-storage-barrier-before-guest-power-changes) | Verify current providers and commands before reboot or shutdown. |
| [HW-01, HW-04](../../hardware-profiles.md#processor-and-platform-requirements) | Normal use requires native 64-bit UEFI, ACPI and GOP, and no dependence on BIOS, VGA text, PS/2, PIC, PIT or HPET. |

## Missing and open

- **Unavailable boot devices.** [Init](../../../../user/init/probe.odin) can continue without a graphical device. The fallback needs an attached serial console for user interaction.
- **Authenticated boot.** See [20 · Trusted boot and integrity](../d-security/20-trusted-boot-and-integrity.md).
- **Physical machines.** No physical PC has been qualified.

## Related topics

[3 · Interrupts, exceptions and system calls](03-interrupts-exceptions-and-system-calls.md) · [12 · Power and thermal](../b-hardware/12-power-and-thermal.md) · [32 · Service management](../g-lifecycle/32-service-management.md)

## Where to look

- **Source.** [`loader/`](../../../../loader/), [`kernel/main.odin`](../../../../kernel/main.odin), [`user/init/main.odin`](../../../../user/init/main.odin).
- **Manual.** [Boot](../../../manual/03-boot.md), [Init and supervision](../../../manual/09-init-and-supervision.md), [Boot and memory guide](../../../guides/boot-and-memory.md).

<!-- decision-index -->
## Decision coverage

[Code, checks and obligations](../../coverage.md) · Run `python3 tools/decisions.py lookup topic:2` for the full list.

**Live**

- [001 · Own the kernel and boot path](../../decisions.md#001--own-the-kernel-and-boot-path)
- [002 · One reproducible machine shape](../../decisions.md#002--one-reproducible-machine-shape)
- [014 · Separate executable selection from boot packaging](../../decisions.md#014--separate-executable-selection-from-boot-packaging)
- [031 · Freeze the v0.1.0 MVP](../../decisions.md#031--freeze-the-v010-mvp)
- [078 · Require a live storage barrier before guest power changes](../../decisions.md#078--require-a-live-storage-barrier-before-guest-power-changes)

**Partial**

- [024 · Qualify hardware by profile](../../decisions.md#024--qualify-hardware-by-profile)
- [037 · Keep init minimal and responsive](../../decisions.md#037--keep-init-minimal-and-responsive)
- [104 · Ship one paired kit with two host windows](../../decisions.md#104--ship-one-paired-kit-with-two-host-windows)
- [126 · Bind storage to the selected installation](../../decisions.md#126--bind-storage-to-the-selected-installation)
- [131 · Keep PCI ownership checks in the kernel](../../decisions.md#131--keep-pci-ownership-checks-in-the-kernel)
- [132 · Select drivers from approved declarations](../../decisions.md#132--select-drivers-from-approved-declarations)
- [147 · Preserve the origin of the opened boot volume](../../decisions.md#147--preserve-the-origin-of-the-opened-boot-volume)
- [148 · Separate driver ownership from coordination](../../decisions.md#148--separate-driver-ownership-from-coordination)
- [149 · Stage essential boot drivers before firmware exit](../../decisions.md#149--stage-essential-boot-drivers-before-firmware-exit)
- [150 · Separate kernel virtual addresses from boot placement](../../decisions.md#150--separate-kernel-virtual-addresses-from-boot-placement)
- [151 · Check physical ranges and live claims together](../../decisions.md#151--check-physical-ranges-and-live-claims-together)
- [152 · Size frame stacks by admitted memory](../../decisions.md#152--size-frame-stacks-by-admitted-memory)
- [153 · Map managed RAM through a sparse supervisor region](../../decisions.md#153--map-managed-ram-through-a-sparse-supervisor-region)
- [154 · Limit device addresses to verified paths](../../decisions.md#154--limit-device-addresses-to-verified-paths)
- [155 · Preserve independent evidence for each regression case](../../decisions.md#155--preserve-independent-evidence-for-each-regression-case)
- [156 · Recognize a VM disk image by its file and last clean close](../../decisions.md#156--recognize-a-vm-disk-image-by-its-file-and-last-clean-close)
- [160 · Identify standby input by a dedicated Q35 port](../../decisions.md#160--identify-standby-input-by-a-dedicated-q35-port)
- [166 · Bound v0.2.0 to one desktop and an installed editor](../../decisions.md#166--bound-v020-to-one-desktop-and-an-installed-editor)
- [169 · Keep one exact native ABI and version application interfaces separately](../../decisions.md#169--keep-one-exact-native-abi-and-version-application-interfaces-separately)
- [HW-01 · Modern hardware](../../hardware-profiles.md#accepted-choices)
- [HW-02 · Instruction set](../../hardware-profiles.md#accepted-choices)
- [HW-04 · Processor system features](../../hardware-profiles.md#accepted-choices)
- [HW-16 · Hardware changes and installation portability](../../hardware-profiles.md#accepted-choices)

**Design**

- [174 · Balance work automatically with soft CPU affinity](../../decisions.md#174--balance-work-automatically-with-soft-cpu-affinity)

<!-- /decision-index -->
