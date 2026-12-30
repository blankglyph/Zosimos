# 41 · Hardware errors and device health

[Design by topic](../README.md) › [B · Hardware](README.md) · Previous: [40 · Processor features and topology](40-processor-features-and-topology.md) · Next: [13 · Storage stack](../c-data/13-storage-stack.md)

**Status · Partial.** Paired Q35 handles two spurious vectors. General hardware error handling is open.

## Overview

Hardware can fail without failing completely. Memory flips a bit, a drive wears out, a cable corrupts transfers or a device stops answering. A PC reports such problems in several ways:

- **Machine check.** The processor reports an error in itself, its caches or memory.
- **Non-maskable interrupt (NMI).** This interrupt arrives even when others are masked. Platforms use it for serious faults, watchdogs and debugging.
- **PCIe error reporting.** Devices and links report corrected and uncorrected transfer errors.
- **Drive health.** Drives report wear, temperature and failed sectors through SMART or an NVMe health log.
- **Silence.** A device that is gone often reads as all ones or never completes a request.

The useful response depends on whether the hardware corrected the error and how far the damage reached. This diagram is general background and not a Zosimos design:

```mermaid
flowchart TD
    E["Hardware reports an error"] --> C{"Corrected<br/>by hardware?"}
    C -->|"yes"| L["Record it<br/>and watch for a trend"]
    C -->|"no"| K{"Is the damage<br/>known and contained?"}
    K -->|"yes"| O["Fail only the affected<br/>memory, device or request"]
    K -->|"no"| S["Stop before bad data<br/>spreads or is saved"]
```

An error of this kind is nobody's bug. If the OS blames whichever program was running, the user loses work and the real cause stays hidden.

## How it works

Current handling depends on the source ([manual 5.6](../../../manual/05-tasks-scheduling-interrupts.md#56-traps-and-interrupts)):

| Event | CPU idle or in the kernel | A program is running |
|---|---|---|
| NMI (vector 2) | The kernel prints the vector and halts. | The kernel ends that program as faulted. |
| Machine check (vector 18), if enabled | Same | Same |
| Local APIC spurious vector 255 or primary PIC spurious vector 39 | Count and return. Keep the alarm and retry an idle wait. | Count and resume the interrupted program. |

If a fault terminates an [essential service](../../../manual/05-tasks-scheduling-interrupts.md#essential-tasks), the whole system halts. The kernel leaves the machine-check enable bit as firmware set it.

**Stacks.** Only a double fault switches to a [separate emergency stack](../../../manual/03-boot.md#39-cpu-setup). An NMI or machine check that arrives inside the kernel uses the stack already in use.

**Drives.** An AHCI or NVMe failure makes the block driver exit, which takes the volume out of service until reboot. A virtio driver tries up to two resets ([manual 10.10](../../../manual/10-devices-and-drivers.md#1010-block-drivers)). Damaged document data is [detected by checksum](../../decisions.md#076--verify-document-blocks-before-use) before use. No driver reads a health log.

### What a design must decide

These questions extend beyond the paired vector 39 and 255 requirements in [ADR 166](../../decisions.md#166--bound-v020-to-one-desktop-and-an-installed-editor).

- **Attribution.** How does the kernel tell a hardware event from a program's fault, so an NMI or other unexpected interrupt never ends an unrelated program? What does it do with an NMI it cannot explain?
- **Safe entry.** Which events need their own stacks? An NMI can arrive during another handler or, with a SYSCALL entry path, before the kernel stack is loaded.
- **Containment.** When the processor identifies the damaged memory, can only its owner be stopped? What if it belongs to the kernel, a shared buffer or unsaved work?
- **Stopping.** When is halting safer than continuing, and what must never be written to disk after an uncorrected error?
- **Division of work.** What must the kernel do at once, and what belongs in a user-space health service? How does that service receive reports?
- **PCIe errors.** Who receives them when a driver owns the device but not its bus? When is the device reset, and when is it treated as removed?
- **Failing drives.** Who reads health data, and when is the user warned? Does a warning change where new work is saved?
- **Corrected errors.** What rate or trend matters, and can polling or reporting it disturb interactive work?
- **Explanation.** What does the user see, and how does the cause survive a restart when there is no [system log](../g-lifecycle/35-logging-tracing-and-debugging.md)?
- **Testing.** Which errors can QEMU inject to test these paths before physical hardware is qualified?

## Design decisions

General hardware error policy remains open. The paired profile has a narrower requirement.

| Record | Boundary already set |
|---|---|
| [ADR 006](../../decisions.md#006--keep-recovery-observable) | A fault ends only the offender. A hardware error may have no offender. |
| [ADR 012](../../decisions.md#012--separate-wait-errors-from-process-outcomes) | A fault becomes a tagged record for whoever waits on the program. The record keeps the vector but has no separate kind for a hardware error. |
| [ADR 025](../../decisions.md#025--publish-complete-saves-and-preserve-volume-bindings) | Treat an uncertain save separately from a definite failure. |
| [ADR 076](../../decisions.md#076--verify-document-blocks-before-use) | Verify document blocks before use. |
| [ADR 166](../../decisions.md#166--bound-v020-to-one-desktop-and-an-installed-editor) | Handle [both spurious vectors](../../../../tools/test_spurious.py) separately on paired Q35 and report a fatal kernel stop through the launcher. The [paired stop check](../../../../tools/test_kernel_stop.py) uses an NMI during kernel idle as a controlled fatal exception. General NMI handling remains open. |
| [Isolation](../../hardware-profiles.md#processor-and-platform-requirements) | Require fault reporting from DMA and interrupt isolation. |
| [Driver exit](../../hardware-profiles.md#processor-and-platform-requirements) | Quiesce or contain the device, then quarantine anything that cannot be safely reclaimed. |

## Missing and open

- **Interrupt handling.** Classify NMIs, machine checks and other unexpected interrupts. Before enabling IRQ7 or the IRQ2 cascade, review genuine IRQ7 service and the distinct primary acknowledgement on spurious IRQ15.
- **Reporting.** No machine-check records, PCIe error reports, memory error counts or drive health.
- **Recovery.** AHCI and NVMe volumes have no reset or retry after a failure.
- **Tests.** Physical spurious wakeups, machine checks and PCIe error recovery remain unverified.

## Related topics

[3 · Interrupts, exceptions and system calls](../a-kernel-core/03-interrupts-exceptions-and-system-calls.md) · [10 · Device discovery and drivers](10-device-discovery-and-drivers.md) · [13 · Storage stack](../c-data/13-storage-stack.md) · [35 · Logging, tracing and debugging](../g-lifecycle/35-logging-tracing-and-debugging.md) · [36 · Reliability and recovery](../g-lifecycle/36-reliability-and-recovery.md)

## Where to look

- **Source.** `trap` in [`kernel/task.odin`](../../../../kernel/task.odin), the interrupt table in [`arch/x86_64/cpu.asm`](../../../../arch/x86_64/cpu.asm), error handling in [`user/block/main.odin`](../../../../user/block/main.odin).
- **Manual.** [Traps and interrupts](../../../manual/05-tasks-scheduling-interrupts.md#56-traps-and-interrupts), [Faults](../../../manual/05-tasks-scheduling-interrupts.md#59-faults), [Block drivers](../../../manual/10-devices-and-drivers.md#1010-block-drivers).

<!-- decision-index -->
## Decision coverage

[Code, checks and obligations](../../coverage.md) · Run `python3 tools/decisions.py lookup topic:41` for the full list.

**Live**

- [006 · Keep recovery observable](../../decisions.md#006--keep-recovery-observable)
- [012 · Separate wait errors from process outcomes](../../decisions.md#012--separate-wait-errors-from-process-outcomes)
- [074 · Recover the latest committed metadata](../../decisions.md#074--recover-the-latest-committed-metadata)
- [076 · Verify document blocks before use](../../decisions.md#076--verify-document-blocks-before-use)
- [087 · Present complete images through Virtio-GPU 2D](../../decisions.md#087--present-complete-images-through-virtio-gpu-2d)

**Partial**

- [025 · Publish complete saves and preserve volume bindings](../../decisions.md#025--publish-complete-saves-and-preserve-volume-bindings)
- [133 · Identify live PCI functions by lifetime](../../decisions.md#133--identify-live-pci-functions-by-lifetime)
- [138 · Coordinate resets across affected owners](../../decisions.md#138--coordinate-resets-across-affected-owners)
- [148 · Separate driver ownership from coordination](../../decisions.md#148--separate-driver-ownership-from-coordination)
- [151 · Check physical ranges and live claims together](../../decisions.md#151--check-physical-ranges-and-live-claims-together)
- [154 · Limit device addresses to verified paths](../../decisions.md#154--limit-device-addresses-to-verified-paths)
- [166 · Bound v0.2.0 to one desktop and an installed editor](../../decisions.md#166--bound-v020-to-one-desktop-and-an-installed-editor)

**Design**

- [176 · Share accelerators fairly and bound interactive preference](../../decisions.md#176--share-accelerators-fairly-and-bound-interactive-preference)
- [177 · Share storage I/O fairly and advance urgent dependencies](../../decisions.md#177--share-storage-io-fairly-and-advance-urgent-dependencies)
- [178 · Reserve timed service and verify end-to-end bounds separately](../../decisions.md#178--reserve-timed-service-and-verify-end-to-end-bounds-separately)
- [187 · Recover recording segments independently of the selected edit](../../decisions.md#187--recover-recording-segments-independently-of-the-selected-edit)
- [188 · Pursue atomic incremental file revisions](../../decisions.md#188--pursue-atomic-incremental-file-revisions)

**Tentative**

- [145 · Relate independent audio clocks to a common timeline](../../decisions.md#145--relate-independent-audio-clocks-to-a-common-timeline)

<!-- /decision-index -->
