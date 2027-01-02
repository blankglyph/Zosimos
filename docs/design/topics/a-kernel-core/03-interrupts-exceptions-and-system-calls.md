# 3 · Interrupts, exceptions and system calls

[Design by topic](../README.md) › [A · Kernel core](README.md) · Previous: [2 · Boot and startup](02-boot-and-startup.md) · Next: [4 · Processes and threads](04-processes-and-threads.md)

**Status: Partial.** Exceptions, device interrupts and system calls work on one CPU. The fast system-call path and production interrupt controllers are not implemented.

## Overview

The CPU leaves user code and enters the kernel in three ways:

- **Interrupt.** A device or timer needs attention.
- **Exception.** The program did something the CPU will not allow, such as touching an unmapped page.
- **System call.** The program deliberately asks the kernel for a service.

Each lands in a kernel handler through a table of entry points. The handler saves the program's state, does its work and then resumes that program or switches to another.

## How it works

**Entry table.** All 256 vectors are interrupt gates at privilege 0, so interrupts are masked on entry. Only vector 128 (`int 0x80`) can be invoked from ring 3. A double fault switches to a separate emergency stack ([manual 3.9](../../../manual/03-boot.md#39-cpu-setup)).

| Vector | Source |
|---|---|
| 0–31 | CPU exceptions |
| 32 | Scheduler timer: PIT on PC, local APIC on Q35 |
| 39, 255 | [Spurious interrupts](../b-hardware/41-hardware-errors-and-device-health.md) from the primary PIC and the local APIC |
| 35 | [Host window notices](../../../../kernel/host_notice.odin) through IRQ3 on paired Q35 |
| 36 | COM1 through the PIC |
| 48–55 | MSI or MSI-X from the [Q35 device roles](../../../manual/appendix-a-reference-tables.md#interrupt-vectors), including standby input |
| 128 | System call |

**Common path.** Vectors 39 and 255 count the event and return directly. Every other stub pushes an error code and the vector number, then jumps to `trap_entry`. That saves the general registers and the x87/SSE state and calls [`trap`](../../../../kernel/task.odin) ([manual 5.6](../../../manual/05-tasks-scheduling-interrupts.md#56-traps-and-interrupts)):

| Condition | Action |
|---|---|
| Exception in the kernel | Report the stop to the paired launcher, print the vector, RIP and CR2, then halt. A kernel bug is fatal. |
| Timer or device interrupt from user code | Save the task, service the interrupt and pick the next task. |
| `int 0x80` | Run the system call and put the result in RAX. |
| Any other exception from user code | End the task with a fault record for whoever waits on it. |

```mermaid
flowchart TD
    E["CPU enters vector N<br/>with interrupts masked"] --> S["Stub pushes an error code and N"]
    S --> T["trap_entry saves registers<br/>and x87/SSE state"]
    T --> Q1{"Was the CPU<br/>in kernel mode?"}
    Q1 -->|"yes: exception"| H["Print vector, RIP, CR2<br/>and halt"]
    Q1 -->|"yes: woke from idle"| IDLE["Return the vector<br/>to the idle loop"]
    Q1 -->|"no: user code"| Q2{"Which vector?"}
    Q2 -->|"32: timer"| TM["Check deadlines<br/>and CPU allowance"]
    Q2 -->|"35, 36, 48–55: device"| DV["Mark the interrupt pending,<br/>acknowledge the controller"]
    Q2 -->|"128: system call"| SC["Run the call,<br/>put the result in RAX"]
    Q2 -->|"other: exception"| FT["End the task<br/>with a fault record"]
    TM --> DIS["Dispatch the next task"]
    DV --> DIS
    SC --> DIS
    FT --> DIS
```

**System calls.** The user stub [`invoke`](../../../../arch/x86_64/syscall.asm) puts the call number in RAX and up to four arguments in RDI, RSI, RDX and RCX, then executes `int 0x80`. The kernel writes a signed result back to RAX. Larger data travels through the task's private buffer page ([system call reference](../../../manual/07-system-call-reference.md)).

**Device interrupts.** Drivers never run inside an interrupt handler. The kernel marks the interrupt pending and acknowledges the controller. The owning driver holds a Device_IRQ capability and notices the event through an ordinary WAIT_ANY. Interrupt-time code stays small, and a slow driver delays only itself.

```mermaid
sequenceDiagram
    participant Dev as Device
    participant K as Kernel
    participant Drv as Driver task
    Drv->>K: WAIT_ANY on its Device_IRQ and its request endpoint
    Note over Drv: blocked
    Dev->>K: MSI or MSI-X interrupt on vector 48–55
    K->>K: mark pending, acknowledge the APIC
    K-->>Drv: wake: interrupt ready
    Drv->>Dev: read status registers, finish the request
    Drv->>K: clear the interrupt, WAIT_ANY again
```

**Faults.** A user exception becomes a completion record: the vector, RIP and, for page faults only, CR2. The kernel captures CR2 only for page faults because other exceptions may leave another task's address there ([ADR 012](../../decisions.md#012--separate-wait-errors-from-process-outcomes)).

The [accepted memory design](../../decisions.md#preparing-memory-and-handling-faults) keeps v0.2.0 growth eager. Later the kernel may resolve a valid first touch of a committed private page. Memory requests must remain safe even if caller memory is inaccessible.

## Design decisions

| Record | Choice |
|---|---|
| [ADR 003](../../decisions.md#003--separate-mechanism-from-policy) | Interrupts, exceptions and device grants stay privileged so the kernel can enforce port access, register mappings and interrupt ownership. |
| [ADR 005](../../decisions.md#005--give-applications-narrow-handles) | Keep system calls flat and wrap user-space protocols in Odin. |
| [ADR 012](../../decisions.md#012--separate-wait-errors-from-process-outcomes) | A fault becomes a tagged completion record for the waiter. |
| [ADR 019](../../decisions.md#019--define-native-tools-by-their-actions) | Enter the kernel through `int 0x80` and return with `iretq`. Zosimos defines its own call numbers. |
| [HW-04, HW-05](../../hardware-profiles.md#processor-and-platform-requirements) | Production needs x2APIC, MSI-X or MSI, interrupt remapping and SYSCALL/SYSRET capability. A required capability does not by itself select the entry path. |

## Missing and open

- **Fast entry.** SYSCALL/SYSRET is not used.
- **Modern controllers.** No x2APIC or interrupt remapping. COM1 still routes through the legacy PIC on Q35.
- **Multicore.** All handlers share one kernel stack with interrupts masked. Entry from several CPUs at once needs per-CPU stacks and locking ([8 · Synchronization](08-synchronization-and-concurrency.md)).

## Related topics

[5 · CPU scheduling](05-cpu-scheduling.md) · [9 · Time](09-time.md) · [10 · Device discovery and drivers](../b-hardware/10-device-discovery-and-drivers.md)

## Where to look

- **Source.** [`arch/x86_64/cpu.asm`](../../../../arch/x86_64/cpu.asm), [`arch/x86_64/syscall.asm`](../../../../arch/x86_64/syscall.asm), [`kernel/syscall.odin`](../../../../kernel/syscall.odin), [`kernel/task.odin`](../../../../kernel/task.odin).
- **Manual.** [Traps and interrupts](../../../manual/05-tasks-scheduling-interrupts.md#56-traps-and-interrupts), [System call reference](../../../manual/07-system-call-reference.md), [Native ABI](../../../code/abi.md).

<!-- decision-index -->
## Decision coverage

[Code, checks and obligations](../../coverage.md) · Run `python3 tools/decisions.py lookup topic:3` for the full list.

**Live**

- [003 · Separate mechanism from policy](../../decisions.md#003--separate-mechanism-from-policy)
- [005 · Give applications narrow handles](../../decisions.md#005--give-applications-narrow-handles)
- [012 · Separate wait errors from process outcomes](../../decisions.md#012--separate-wait-errors-from-process-outcomes)
- [019 · Define native tools by their actions](../../decisions.md#019--define-native-tools-by-their-actions)
- [046 · Arm the timer for the earliest required wakeup](../../decisions.md#046--arm-the-timer-for-the-earliest-required-wakeup)
- [049 · Charge system calls to the calling task](../../decisions.md#049--charge-system-calls-to-the-calling-task)

**Partial**

- [162 · Retire a persistently unresponsive primary keyboard driver](../../decisions.md#162--retire-a-persistently-unresponsive-primary-keyboard-driver)
- [164 · Acknowledge host input interruptions independently](../../decisions.md#164--acknowledge-host-input-interruptions-independently)
- [165 · Warn outside a failed guest display](../../decisions.md#165--warn-outside-a-failed-guest-display)
- [166 · Bound v0.2.0 to one desktop and an installed editor](../../decisions.md#166--bound-v020-to-one-desktop-and-an-installed-editor)
- [169 · Keep one exact native ABI and version application interfaces separately](../../decisions.md#169--keep-one-exact-native-abi-and-version-application-interfaces-separately)
- [175 · Back committed memory and reclaim idle caches by agreement](../../decisions.md#175--back-committed-memory-and-reclaim-idle-caches-by-agreement)
- [HW-01 · Modern hardware](../../hardware-profiles.md#accepted-choices)
- [HW-04 · Processor system features](../../hardware-profiles.md#accepted-choices)

**Design**

- [173 · Share CPU time fairly and bound interactive preference](../../decisions.md#173--share-cpu-time-fairly-and-bound-interactive-preference)
- [174 · Balance work automatically with soft CPU affinity](../../decisions.md#174--balance-work-automatically-with-soft-cpu-affinity)
- [178 · Reserve timed service and verify end-to-end bounds separately](../../decisions.md#178--reserve-timed-service-and-verify-end-to-end-bounds-separately)
- [HW-05 · Platform](../../hardware-profiles.md#accepted-choices)

<!-- /decision-index -->
