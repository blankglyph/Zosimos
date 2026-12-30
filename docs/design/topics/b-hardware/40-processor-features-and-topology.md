# 40 · Processor features and topology

[Design by topic](../README.md) › [B · Hardware](README.md) · Previous: [39 · Firmware and platform tables](39-firmware-and-platform-tables.md) · Next: [41 · Hardware errors and device health](41-hardware-errors-and-device-health.md)

**Status: Partial.** The required processor features are accepted. The current system checks only NX, enables a small part of the set and schedules one CPU.

## Overview

Two processors that run the same programs can differ in ways an OS must handle:

- **Instructions.** Newer processors add faster ones, such as AVX2. Programs built for them fail on older machines.
- **Protection.** Features such as SMEP and SMAP help only after the kernel turns them on.
- **State.** Wider registers must be saved and restored when the CPU switches programs. Otherwise programs corrupt or read each other's data.
- **Topology.** One chip can combine several cores, two hardware threads per core (SMT), and cores of different speeds.
- **Flaws.** Some processors have errata, or *side channels* that let a program infer data it is not allowed to read. Many need a workaround in the OS.

The OS therefore has to detect what each CPU offers, decide whether that is enough, enable it and preserve its state.

## How it works

**Accepted rule.** The [hardware profiles](../../hardware-profiles.md#processor-and-platform-requirements) require the full baseline on every CPU that runs applications. A missing mandatory feature stops normal startup with a diagnostic. Optional features are exposed only where the OS can preserve their state.

```mermaid
flowchart TD
    A["A processor starts"] --> B{"Has every<br/>mandatory feature?"}
    B -->|"no"| F["Stop normal startup<br/>with a diagnostic"]
    B -->|"yes"| C["Enable protection<br/>and extended state"]
    C --> D["Eligible to run applications"]
    D --> E["Optional features offered<br/>only if state is preserved"]
```

The diagram shows the accepted rule. Today only the NX check exists.

**Today.** The [loader](../../../../loader/entry.asm) uses CPUID to check for NX and refuses to boot without it. The kernel makes no CPUID checks. [`setup_cpu`](../../../../arch/x86_64/cpu.asm) prepares one processor ([manual 3.9](../../../manual/03-boot.md#39-cpu-setup)).

| Feature | Production requirement | Today |
|---|---|---|
| NX, CR0.WP | Required | Enabled |
| SMEP, SMAP | Required | Not enabled |
| Extended state | XSAVE for every enabled component | FXSAVE for x87 and SSE only |
| x86-64-v3 programs | Native application baseline | AVX state is not enabled, so AVX code cannot run |
| Address-space switching | PCID and INVPCID | Not enabled |
| Timestamp counter | Validated as invariant | Calibrated at boot. Invariance is not checked. |
| Timer | TSC-deadline | Local APIC one-shot timer on Q35 |
| Interrupt controller | x2APIC | xAPIC on Q35 |

**Topology.** The loader counts enabled processors in the ACPI MADT. The kernel does not use the count and schedules only the processor that booted.

**Planned placement.** [ADR 174](../../decisions.md#174--balance-work-automatically-with-soft-cpu-affinity) uses verified topology and core capabilities to guide automatic placement. Prefer locality where measured benefits justify it. A hardware thread sharing a physical core may have less capacity than an independent core. Check every candidate processor's eligibility and preserve all enabled state when moving a task.

**Side channels.** Every address space contains the kernel's [sparse direct map](../../../manual/04-memory.md#42-the-kernels-view) of managed RAM, marked supervisor-only. That blocks ordinary access from programs. On processors affected by Meltdown, speculative execution can still leak data through such mappings. Some of those processors meet x86-64-v3. Linux addresses this with [page table isolation](https://docs.kernel.org/arch/x86/pti.html), and documents [other processor vulnerabilities](https://docs.kernel.org/admin-guide/hw-vuln/index.html) separately. Zosimos neither detects nor mitigates any of them.

### What a design must decide

These questions are open. No decision has been recorded.

- **Meltdown.** Separate the kernel's page tables, map less memory into each program, or exclude affected processors? The answer affects kernel placement, how the kernel reaches physical memory and the use of PCID.
- **Other side channels.** Which attacks are in scope between two programs, and between a program and the kernel? What work is acceptable on each switch or kernel entry?
- **Hardware threads.** May two programs that do not trust each other share a core at the same time?
- **Different core speeds.** How should the scheduler measure capacity and energy costs on a particular machine? What can an application learn or request?
- **Timer requirement.** Does every processor meant for production offer the TSC-deadline timer, including both physical graphics references? If not, should production allow the validated one-shot timer that development already allows?
- **Detection.** Do the checks belong in the loader, the kernel or both? How does the user learn which requirement failed?
- **Extended state.** The state size varies by processor and enabled feature. Who pays for each task's save area, and are large optional components granted on request?
- **Errata.** Is there a minimum microcode revision or a list of excluded processors? Who maintains it?
- **Optional protection.** Which later features, such as shadow stacks, should be used when present without becoming requirements?
- **Moving an installation.** What happens to applications and settings that relied on an optional feature the new PC lacks?

## Design decisions

| Record | Choice |
|---|---|
| [ADR 004](../../decisions.md#004--allocate-at-launch-and-take-turns) | Keep CPU execution state local to each processor. Prototype on two active CPUs when a contract depends on concurrent ordering or one CPU cannot keep up. |
| [ADR 174](../../decisions.md#174--balance-work-automatically-with-soft-cpu-affinity) | Use automatic placement with soft affinity on eligible processors. |
| [HW-01](../../hardware-profiles.md#accepted-choices) | Define hardware by discoverable capabilities and design for multicore systems. |
| [HW-02](../../hardware-profiles.md#accepted-choices) | Use x86-64-v3 for native applications. Add faster paths only when the processor and OS support their state. |
| [HW-04](../../hardware-profiles.md#processor-and-platform-requirements) | Follow the production and development requirement table. Processor protection is mandatory in both. |
| [CPU eligibility](../../hardware-profiles.md#processor-and-platform-requirements) | Validate the baseline on every CPU that runs applications. Keep the loader and early diagnostics usable before features are enabled. |
| [HW-16](../../hardware-profiles.md#moving-an-installation) | Reassess capabilities on each machine. |

## Missing and open

- **Detection.** No check of the x86-64-v3 baseline or any other requirement except NX.
- **Protection and state.** SMEP, SMAP, XSAVE and PCID are not enabled ([known gaps](../../../manual/15-security-model.md#155-known-gaps)).
- **Side channels.** No policy, detection or mitigation.
- **Multicore.** One active CPU, with no model of cores, hardware threads or core types.

## Related topics

[3 · Interrupts, exceptions and system calls](../a-kernel-core/03-interrupts-exceptions-and-system-calls.md) · [5 · CPU scheduling](../a-kernel-core/05-cpu-scheduling.md) · [6 · Memory management](../a-kernel-core/06-memory-management.md) · [9 · Time](../a-kernel-core/09-time.md) · [19 · Exploit mitigations](../d-security/19-exploit-mitigations.md)

## Where to look

- **Source.** [`arch/x86_64/cpu.asm`](../../../../arch/x86_64/cpu.asm), [`loader/entry.asm`](../../../../loader/entry.asm), [`kernel/clock.odin`](../../../../kernel/clock.odin), [`kernel/memory.odin`](../../../../kernel/memory.odin).
- **Manual.** [CPU setup](../../../manual/03-boot.md#39-cpu-setup), [Interrupt controllers and timers](../../../manual/03-boot.md#310-interrupt-controllers-and-timers), [The kernel's view of memory](../../../manual/04-memory.md#42-the-kernels-view).

<!-- decision-index -->
## Decision coverage

[Code, checks and obligations](../../coverage.md) · Run `python3 tools/decisions.py lookup topic:40` for the full list.

**Live**

- [002 · One reproducible machine shape](../../decisions.md#002--one-reproducible-machine-shape)
- [046 · Arm the timer for the earliest required wakeup](../../decisions.md#046--arm-the-timer-for-the-earliest-required-wakeup)
- [091 · Qualify graphical performance on KVM](../../decisions.md#091--qualify-graphical-performance-on-kvm)

**Partial**

- [004 · Allocate at launch and take turns](../../decisions.md#004--allocate-at-launch-and-take-turns)
- [024 · Qualify hardware by profile](../../decisions.md#024--qualify-hardware-by-profile)
- [150 · Separate kernel virtual addresses from boot placement](../../decisions.md#150--separate-kernel-virtual-addresses-from-boot-placement)
- [151 · Check physical ranges and live claims together](../../decisions.md#151--check-physical-ranges-and-live-claims-together)
- [152 · Size frame stacks by admitted memory](../../decisions.md#152--size-frame-stacks-by-admitted-memory)
- [153 · Map managed RAM through a sparse supervisor region](../../decisions.md#153--map-managed-ram-through-a-sparse-supervisor-region)
- [160 · Identify standby input by a dedicated Q35 port](../../decisions.md#160--identify-standby-input-by-a-dedicated-q35-port)
- [166 · Bound v0.2.0 to one desktop and an installed editor](../../decisions.md#166--bound-v020-to-one-desktop-and-an-installed-editor)
- [HW-01 · Modern hardware](../../hardware-profiles.md#accepted-choices)
- [HW-02 · Instruction set](../../hardware-profiles.md#accepted-choices)
- [HW-03 · Architecture](../../hardware-profiles.md#accepted-choices)
- [HW-04 · Processor system features](../../hardware-profiles.md#accepted-choices)
- [HW-16 · Hardware changes and installation portability](../../hardware-profiles.md#accepted-choices)

**Design**

- [173 · Share CPU time fairly and bound interactive preference](../../decisions.md#173--share-cpu-time-fairly-and-bound-interactive-preference)
- [174 · Balance work automatically with soft CPU affinity](../../decisions.md#174--balance-work-automatically-with-soft-cpu-affinity)
- [175 · Back committed memory and reclaim idle caches by agreement](../../decisions.md#175--back-committed-memory-and-reclaim-idle-caches-by-agreement)
- [178 · Reserve timed service and verify end-to-end bounds separately](../../decisions.md#178--reserve-timed-service-and-verify-end-to-end-bounds-separately)
- [HW-05 · Platform](../../hardware-profiles.md#accepted-choices)
- [HW-06 · Mobile support](../../hardware-profiles.md#accepted-choices)

**Tentative**

- [143 · Protect time-sensitive audio with bounded CPU reservations](../../decisions.md#143--protect-time-sensitive-audio-with-bounded-cpu-reservations)

<!-- /decision-index -->
