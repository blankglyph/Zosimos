# 38 · Portability

[Design by topic](../README.md) › [G · Lifecycle and operations](README.md) · Previous: [37 · Virtualization and compatibility](37-virtualization-and-compatibility.md) · Next: [Cross-cutting qualities](../cross-cutting.md)

**Status: Partial.** The design targets several architectures, but only x86-64 exists.

## Overview

Portability means supporting several CPU architectures (x86-64, ARM64, RISC-V) and platforms (PCs, phones, servers) from shared code. The usual approach confines architecture-specific code behind a narrow layer: boot, interrupts, page tables, timers and device discovery. Everything else is written once. Applications should see the same API everywhere, though binaries are rebuilt per architecture.

## How it works

**One architecture today.** Code in [`arch/x86_64/`](../../../../arch/x86_64/) holds CPU entry, the interrupt table and context switching ([`cpu.asm`](../../../../arch/x86_64/cpu.asm)), the system-call stub ([`syscall.asm`](../../../../arch/x86_64/syscall.asm)) and linker scripts. Other x86 specifics live directly in kernel files, so no portability layer separates them yet:

- TSC and local APIC calibration in [`kernel/clock.odin`](../../../../kernel/clock.odin).
- PCI configuration access in [`kernel/device.odin`](../../../../kernel/device.odin).
- UEFI x64 and ACPI parsing in the [loader](../../../../loader/).

```mermaid
flowchart TB
    subgraph NEUTRAL["Mostly architecture-neutral"]
        direction TB
        apps["Applications and the native runtime"]
        svc["Services: init, storage, terminal, compositor"]
        kcore["Kernel logic: capabilities, IPC,<br/>scheduling decisions"]
    end
    subgraph X86["x86-64 specific today"]
        direction TB
        asm["arch/x86_64: entry, interrupt table,<br/>context switch, system-call stub"]:::arch
        clk["kernel/clock.odin:<br/>TSC and local APIC"]:::arch
        dev["kernel/device.odin:<br/>PCI configuration"]:::arch
        ldr["loader: UEFI x64 and ACPI"]:::arch
    end
    kcore --- asm
    kcore --- clk
    kcore --- dev
    classDef arch fill:#ffca28,color:#000000,stroke:#c79100
```

A port would need its own version of every yellow box. Separating those pieces behind one interface has not started.

**Toolchain.** Firmware code uses Odin's Win64 freestanding target. The kernel and applications use its System V freestanding target, with NASM for privileged instructions ([ADR 001](../../decisions.md#001--own-the-kernel-and-boot-path)). The [Makefile](../../../../Makefile) builds images for the QEMU PC and Q35 profiles ([Build and run](../../../manual/02-build-and-run.md)).

**Accepted direction.** One source tree, one native application API and one release version, with architecture-specific implementations and separate binaries. Processor architecture, platform and form factor are chosen independently. A future AArch64 or mobile port supplies its own boot, interrupt and device implementations under the same isolation guarantees ([ADR 024](../../decisions.md#024--qualify-hardware-by-profile)).

## Design decisions

| Record | Choice |
|---|---|
| [ADR 024](../../decisions.md#024--qualify-hardware-by-profile) | One source tree and native application API with separate builds per architecture. Target modern multicore x86-64 PCs first. |
| [HW-03](../../hardware-profiles.md#accepted-choices) | Shared native API and release version, architecture-specific implementations and separate 64-bit binaries. Choose the AArch64 baseline with a future port. |
| [HW-06](../../hardware-profiles.md#accepted-choices) | Select processor architecture, platform and form factor independently. Defer mobile hardware. |
| [HW-02](../../hardware-profiles.md#accepted-choices) | x86-64-v3 for native applications, with safe early boot before that state is enabled. |
| [ADR 001](../../decisions.md#001--own-the-kernel-and-boot-path) | Odin's freestanding targets plus standalone NASM for privileged code. |

## Missing and open

- **Architectures.** No AArch64 or mobile port. ARM and mobile ports are outside v0.1.0 ([manual 18.6](../../../manual/18-roadmap-and-limits.md#186-outside-the-release-scope)).
- **Separation.** No layer yet separates architecture-specific kernel code from the rest.
- **Hardware.** No qualification on physical machines.

## Related topics

[2 · Boot and startup](../a-kernel-core/02-boot-and-startup.md) · [10 · Device discovery and drivers](../b-hardware/10-device-discovery-and-drivers.md) · [23 · System libraries and ABI](../e-programs/23-system-libraries-and-abi.md)

## Where to look

- **Source.** [`arch/x86_64/`](../../../../arch/x86_64/), [`Makefile`](../../../../Makefile).
- **Manual.** [Build and run](../../../manual/02-build-and-run.md), [Hardware profiles](../../hardware-profiles.md).

<!-- decision-index -->
## Decision coverage

[Code, checks and obligations](../../coverage.md) · Run `python3 tools/decisions.py lookup topic:38` for the full list.

**Live**

- [001 · Own the kernel and boot path](../../decisions.md#001--own-the-kernel-and-boot-path)

**Partial**

- [024 · Qualify hardware by profile](../../decisions.md#024--qualify-hardware-by-profile)
- [126 · Bind storage to the selected installation](../../decisions.md#126--bind-storage-to-the-selected-installation)
- [149 · Stage essential boot drivers before firmware exit](../../decisions.md#149--stage-essential-boot-drivers-before-firmware-exit)
- [150 · Separate kernel virtual addresses from boot placement](../../decisions.md#150--separate-kernel-virtual-addresses-from-boot-placement)
- [156 · Recognize a VM disk image by its file and last clean close](../../decisions.md#156--recognize-a-vm-disk-image-by-its-file-and-last-clean-close)
- [169 · Keep one exact native ABI and version application interfaces separately](../../decisions.md#169--keep-one-exact-native-abi-and-version-application-interfaces-separately)
- [175 · Back committed memory and reclaim idle caches by agreement](../../decisions.md#175--back-committed-memory-and-reclaim-idle-caches-by-agreement)
- [HW-01 · Modern hardware](../../hardware-profiles.md#accepted-choices)
- [HW-02 · Instruction set](../../hardware-profiles.md#accepted-choices)
- [HW-03 · Architecture](../../hardware-profiles.md#accepted-choices)
- [HW-08 · Minimum memory](../../hardware-profiles.md#accepted-choices)
- [HW-09 · Minimum storage](../../hardware-profiles.md#accepted-choices)
- [HW-10 · Graphics, resolution, memory](../../hardware-profiles.md#accepted-choices)
- [HW-13 · GPU hardware](../../hardware-profiles.md#accepted-choices)
- [HW-16 · Hardware changes and installation portability](../../hardware-profiles.md#accepted-choices)

**Design**

- [167 · Use a custom Odin compiler for applications only](../../decisions.md#167--use-a-custom-odin-compiler-for-applications-only)
- [174 · Balance work automatically with soft CPU affinity](../../decisions.md#174--balance-work-automatically-with-soft-cpu-affinity)
- [176 · Share accelerators fairly and bound interactive preference](../../decisions.md#176--share-accelerators-fairly-and-bound-interactive-preference)
- [177 · Share storage I/O fairly and advance urgent dependencies](../../decisions.md#177--share-storage-io-fairly-and-advance-urgent-dependencies)
- [178 · Reserve timed service and verify end-to-end bounds separately](../../decisions.md#178--reserve-timed-service-and-verify-end-to-end-bounds-separately)
- [179 · Negotiate complete resource configurations for each job](../../decisions.md#179--negotiate-complete-resource-configurations-for-each-job)
- [HW-06 · Mobile support](../../hardware-profiles.md#accepted-choices)
- [HW-07 · Unified memory · Design objective](../../hardware-profiles.md#accepted-choices)

<!-- /decision-index -->
