# 39 · Firmware and platform tables

[Design by topic](../README.md) › [B · Hardware](README.md) · Previous: [12 · Power and thermal](12-power-and-thermal.md) · Next: [40 · Processor features and topology](40-processor-features-and-topology.md)

**Status: Partial.** The loader reads what Q35 needs from three static ACPI tables. Nothing interprets ACPI bytecode, uses UEFI runtime services or loads microcode or device firmware.

## Overview

*Firmware* is software that comes with the machine and its devices. An OS deals with it in several forms:

- **UEFI boot services** load the OS and disappear when it takes over.
- **UEFI runtime services** stay callable afterwards, for example to change boot entries.
- **ACPI static tables** are fixed-layout data describing processors, interrupt controllers and buses.
- **ACPI bytecode** (AML) consists of small programs from the manufacturer that the OS must interpret. They describe and control parts of the machine that no bus can enumerate.
- **Microcode and device firmware** are updates that the OS may have to load into the processor or a device at each start.

Static tables are easy to read. Bytecode is harder, because a method can ask to read or write physical memory, I/O ports and PCI configuration space. Zosimos gives each program narrow grants, so it matters where such code runs and who checks those requests.

The table shows where a typical PC describes common needs. This is general background from the [ACPI specification](https://uefi.org/specs/ACPI/6.5/).

| Needed for | Usual source | Form |
|---|---|---|
| Processors and interrupt controllers | MADT | Static table |
| PCIe configuration space | MCFG | Static table |
| IOMMUs | DMAR on Intel, IVRS on AMD | Static table |
| Power management ports, PM timer, reset register | FADT | Static table |
| Values that turn the machine off | `\_S5` object | Bytecode tables |
| PCI host bridge bus numbers and address windows | `_CRS` | Bytecode tables |
| Battery, lid, thermal zones, embedded controller | Device objects and methods | Bytecode tables |
| Touchpads attached over I2C and their interrupt pins | Device objects and methods | Bytecode tables |

## How it works

**Table discovery.** The [loader](../../../../loader/acpi.odin) finds the ACPI 2.0 tables before it leaves boot services. It accepts a table only inside a suitable firmware memory region, at most 64 KiB long and with a valid checksum ([manual 3.7](../../../manual/03-boot.md#37-platform-discovery)). It keeps four values:

| Table | Value kept | Use in the kernel |
|---|---|---|
| MCFG | ECAM base for segment 0 from bus 0 | Its presence helps select the Q35 timer. [Paired grants](../../../../kernel/paired_pci.odin) also require a single 256-bus allocation matching the live Q35 bridge. Configuration reads still use legacy ports. |
| FADT | PM timer port | Clock calibration and a check before a guest power change |
| MADT | Local APIC address | Local timer setup |
| MADT | Number of enabled processors | None yet |

```mermaid
flowchart LR
    subgraph FW["Firmware"]
        direction TB
        st["Static tables<br/>MCFG, FADT, MADT"]
        aml["Bytecode tables<br/>DSDT, SSDT"]
        rts["Runtime services"]
    end
    st -->|"validated fields"| L["Loader"]
    L -->|"Boot record"| K["Kernel"]
    aml -.->|"not read"| X["No consumer today"]
    rts -.->|"not called"| X
```

The `Boot` record carries these values and no pointer to the tables. Nothing after the loader can look up another table.

**Power control.** The Q35 power path uses QEMU's known power-off value after [checking the chipset](../../../../kernel/power.odin). A physical machine describes its own value in bytecode.

**State left by firmware.** The kernel uses the PCI register addresses that firmware assigned. It changes a device's decoding and bus mastering only when that device is granted to a driver. Any other device keeps the state firmware left it in.

### What a design must decide

These questions are open. No decision has been recorded.

- **Bytecode.** Does the first physical target run AML? If not, which machines and functions does that rule out, and what does the user see? If so, which functions need it first?
- **Bytecode authority.** What narrow operations can a user-space interpreter request, and how can the kernel check each against current memory, port and PCI ownership? What happens when a method asks for memory that belongs to the kernel, a driver or an application?
- **Interpreter source.** Adapt an existing interpreter or write one? How is it tested against tables from real machines?
- **Access to tables.** Should the loader keep extracting fields, or pass validated tables to a user-space platform service? Who may read them?
- **Runtime services.** Should Zosimos call them at all? They run firmware code with kernel privilege. What replaces them for boot entries, the clock and firmware updates?
- **Physical power control.** How does a machine power off or reset if its preferred method is missing or fails?
- **Handoff.** Which devices may still be performing DMA when the kernel starts, and when are they stopped? How does this order relate to enabling the [IOMMU](11-dma-and-iommu.md)?
- **Device firmware.** Where are firmware files kept, who verifies them and who loads them? What happens when a file is missing or may not be redistributed?
- **Microcode.** Rely on the version the firmware loaded, or load a newer one? When in startup must that happen, on every processor?
- **Moving an installation.** Which firmware files does an installation carry for a PC it has not seen yet?
- **Other platforms.** What supplies the same facts on a machine without ACPI?

## Design decisions

No record covers bytecode, runtime services, microcode or firmware files. These choices already set boundaries:

| Record | Choice |
|---|---|
| [ADR 131](../../decisions.md#131--keep-pci-ownership-checks-in-the-kernel) | The kernel validates the PCI roots and ownership facts it relies on. Firmware bytecode stays in user space. |
| [HW-01](../../hardware-profiles.md#accepted-choices) | Define hardware by discoverable capabilities. |
| [Boot and discovery](../../hardware-profiles.md#processor-and-platform-requirements) | Require 64-bit UEFI, a usable memory map, the ACPI XSDT, MADT, FADT, MCFG and the applicable DMAR or IVRS. |
| [I/O](../../hardware-profiles.md#processor-and-platform-requirements) | Use PCIe ECAM. |
| [Q35 guest power](../../hardware-profiles.md#processor-and-platform-requirements) | Only the supported QEMU grid uses the built-in power-off value. Physical machines need their own discovery and qualification. |
| [HW-12](../../hardware-profiles.md#gpu-driver-strategy) | Manage GPU firmware in user-space device services where protection permits. Hardware may still require vendor firmware. |
| [HW-16](../../hardware-profiles.md#moving-an-installation) | Discover the current hardware at each boot. Preparing the old machine must not be a prerequisite for moving. |

## Missing and open

- **Tables.** No DMAR, IVRS or bytecode tables are read. MCFG support covers one PCI segment that starts at bus 0.
- **Configuration access.** ECAM is recorded but not used for PCI configuration.
- **Runtime firmware.** No runtime services, microcode updates or device firmware loading.
- **Physical machines.** Table handling has not been qualified outside QEMU.

## Related topics

[2 · Boot and startup](../a-kernel-core/02-boot-and-startup.md) · [10 · Device discovery and drivers](10-device-discovery-and-drivers.md) · [12 · Power and thermal](12-power-and-thermal.md) · [20 · Trusted boot and integrity](../d-security/20-trusted-boot-and-integrity.md) · [38 · Portability](../g-lifecycle/38-portability.md)

## Where to look

- **Source.** [`loader/acpi.odin`](../../../../loader/acpi.odin), [`kernel/power.odin`](../../../../kernel/power.odin), [`kernel/device.odin`](../../../../kernel/device.odin), the `Boot` record in [`shared/abi/abi.odin`](../../../../shared/abi/abi.odin).
- **Manual.** [Platform discovery](../../../manual/03-boot.md#37-platform-discovery), [The boot handoff](../../../manual/03-boot.md#35-the-boot-handoff).

<!-- decision-index -->
## Decision coverage

[Code, checks and obligations](../../coverage.md) · Run `python3 tools/decisions.py lookup topic:39` for the full list.

**Live**

- [001 · Own the kernel and boot path](../../decisions.md#001--own-the-kernel-and-boot-path)
- [002 · One reproducible machine shape](../../decisions.md#002--one-reproducible-machine-shape)

**Partial**

- [131 · Keep PCI ownership checks in the kernel](../../decisions.md#131--keep-pci-ownership-checks-in-the-kernel)
- [147 · Preserve the origin of the opened boot volume](../../decisions.md#147--preserve-the-origin-of-the-opened-boot-volume)
- [149 · Stage essential boot drivers before firmware exit](../../decisions.md#149--stage-essential-boot-drivers-before-firmware-exit)
- [150 · Separate kernel virtual addresses from boot placement](../../decisions.md#150--separate-kernel-virtual-addresses-from-boot-placement)
- [151 · Check physical ranges and live claims together](../../decisions.md#151--check-physical-ranges-and-live-claims-together)
- [154 · Limit device addresses to verified paths](../../decisions.md#154--limit-device-addresses-to-verified-paths)
- [166 · Bound v0.2.0 to one desktop and an installed editor](../../decisions.md#166--bound-v020-to-one-desktop-and-an-installed-editor)
- [HW-01 · Modern hardware](../../hardware-profiles.md#accepted-choices)
- [HW-04 · Processor system features](../../hardware-profiles.md#accepted-choices)
- [HW-12 · GPU driver strategy](../../hardware-profiles.md#accepted-choices)
- [HW-16 · Hardware changes and installation portability](../../hardware-profiles.md#accepted-choices)

<!-- /decision-index -->
