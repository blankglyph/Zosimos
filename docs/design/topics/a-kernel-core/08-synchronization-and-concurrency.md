# 8 · Synchronization and concurrency

[Design by topic](../README.md) › [A · Kernel core](README.md) · Previous: [7 · Inter-process communication](07-inter-process-communication.md) · Next: [9 · Time](09-time.md)

**Status: Partial.** One CPU and single-threaded tasks make mutual exclusion simple today. The rules for concurrent kernel entry are accepted but not built. User-space locks have no design.

## Overview

When several things can run at once, shared data needs coordination. That includes several CPUs, an interrupt arriving mid-operation and several threads in one process. Operating systems use locks, atomic instructions, lock-free structures and memory-ordering rules. Mistakes cause *races*, where the result depends on timing, and *deadlocks*, where tasks wait on each other forever. Multicore kernels need this throughout, along with *TLB shootdown* to tell other CPUs that a page mapping changed.

## How it works

**In the kernel.** There is one CPU, and every interrupt gate masks interrupts on entry. A kernel handler therefore runs to completion without being interrupted or racing another CPU, and the kernel needs no locks. All handlers share one 64 KiB ring 0 stack ([manual 5.4](../../../manual/05-tasks-scheduling-interrupts.md#54-scheduling)).

```mermaid
sequenceDiagram
    participant U as User task
    participant K as Kernel handler
    participant HW as Timer or device
    U->>K: int 0x80, interrupts now masked
    HW--)K: interrupt raised
    Note over K: the interrupt stays pending<br/>while the handler finishes
    K->>U: return to user mode, interrupts enabled
    HW--)K: the pending interrupt is taken now
```
 Kernel tables such as capability ancestry and the call queue use bounded scans over 32 task records. Those scans assume nothing else changes the tables meanwhile ([ADR 013](../../decisions.md#013--track-endpoint-ancestry-and-handle-generations), [ADR 057](../../decisions.md#057--accept-the-oldest-eligible-call-first)).

**The idle race.** One subtle case remains even on one CPU. When an interrupt wakes the halted idle loop, the entry stub clears the interrupt flag in the saved idle state before returning. A second interrupt therefore cannot overwrite the first vector before it is handled ([manual 5.6](../../../manual/05-tasks-scheduling-interrupts.md#56-traps-and-interrupts)).

**In user space.** Every task is single-threaded, so a program never races itself. Concurrency between programs goes through IPC. A service handles one request or event at a time in its own loop around RECEIVE or WAIT_ANY. The storage provider, for example, serializes all operations on its volume ([ADR 025](../../decisions.md#025--publish-complete-saves-and-preserve-volume-bindings)). The kernel detects the simplest cross-task deadlock, a circular chain of calls or child waits, and refuses it ([ADR 058](../../decisions.md#058--reject-the-operation-that-would-close-a-circular-wait)).

```mermaid
flowchart LR
    A["Task A"] -->|"CALL, blocked"| B["Task B"]
    B -->|"CALL, blocked"| C["Task C"]
    C -.->|"a CALL to A would close the cycle:<br/>refused with DEADLOCK"| A
```

The refused task keeps everything it had and can answer its original caller. The check also follows indefinite waits on two requests when neither peer can progress independently. Mixed wake sources and arbitrary service hangs remain outside that check.

### Accepted rules for several CPUs

[ADR 004](../../decisions.md#004--allocate-at-launch-and-take-turns) sets these rules. Concurrent kernel entry remains open. [v0.2.0 qualification](../../../manual/18-roadmap-and-limits.md#multicore-and-multiple-displays) requires active multicore work and retains single-CPU contention.

- **Local state.** Each processor keeps its own execution state.
- **One shared lock first.** Concurrent kernel entry starts with a single lock. Split it only where independent work can overlap safely and measurements show a material gain.
- **Common protection.** Scheduling, waits, IPC and grant changes stay under the same protection where they share the task graph. Define a lock order before splitting it.
- **Withdraw before reuse.** Remove access, establish the last use and invalidate affected translations. Recheck the lifetime under protection before reusing storage.
- **No lock across a wait.** Never hold a shared lock across a user reply, a device wait or unbounded cleanup.

### What a design must decide

These questions are open.

- **Lock details.** The kind of lock, how long it may be held and the order to use once it is split.
- **Mapping changes.** How one CPU tells the others to drop a translation (TLB shootdown), and how the kernel verifies that before a frame is reused.
- **Threads.** Whether tasks gain threads, and which user-space primitives they would get, such as futex-style waits or atomics in the runtime. [ADR 052](../../decisions.md#052--combine-synchronous-calls-with-waitable-operations) tries a reusable helper process first.
- **Scans.** How the bounded table scans change under concurrent mutation.

## Design decisions

| Record | Choice |
|---|---|
| [ADR 004](../../decisions.md#004--allocate-at-launch-and-take-turns) | Kernel handlers run with ordinary interrupts masked on one CPU. For several CPUs, keep execution state local, start with one shared lock and invalidate translations before reuse. |
| [ADR 013](../../decisions.md#013--track-endpoint-ancestry-and-handle-generations), [ADR 057](../../decisions.md#057--accept-the-oldest-eligible-call-first) | Bounded table scans rely on the single CPU. Larger tables or concurrent mutation require revisiting them. |
| [ADR 058](../../decisions.md#058--reject-the-operation-that-would-close-a-circular-wait) | The kernel refuses circular waits between tasks. |

## Missing and open

- **SMP.** The accepted rules are not implemented. Kernel entry still relies on one CPU.
- **User primitives.** No synchronization primitives beyond IPC and waits.
- **Memory ordering.** No documented rules.

## Related topics

[3 · Interrupts, exceptions and system calls](03-interrupts-exceptions-and-system-calls.md) · [4 · Processes and threads](04-processes-and-threads.md) · [5 · CPU scheduling](05-cpu-scheduling.md)

## Where to look

- **Source.** [`kernel/task.odin`](../../../../kernel/task.odin), [`arch/x86_64/cpu.asm`](../../../../arch/x86_64/cpu.asm).
- **Tests.** [`kernel/deadlock_test.odin`](../../../../kernel/deadlock_test.odin).

<!-- decision-index -->
## Decision coverage

[Code, checks and obligations](../../coverage.md) · Run `python3 tools/decisions.py lookup topic:8` for the full list.

**Live**

- [009 · Wait for readiness outside a call](../../decisions.md#009--wait-for-readiness-outside-a-call)
- [013 · Track endpoint ancestry and handle generations](../../decisions.md#013--track-endpoint-ancestry-and-handle-generations)
- [050 · Report each closed endpoint in a wait](../../decisions.md#050--report-each-closed-endpoint-in-a-wait)
- [053 · Bound direct handoffs during synchronous calls](../../decisions.md#053--bound-direct-handoffs-during-synchronous-calls)
- [057 · Accept the oldest eligible call first](../../decisions.md#057--accept-the-oldest-eligible-call-first)
- [058 · Reject the operation that would close a circular wait](../../decisions.md#058--reject-the-operation-that-would-close-a-circular-wait)
- [070 · Move documents atomically within a volume](../../decisions.md#070--move-documents-atomically-within-a-volume)
- [090 · Keep output staging and commit asynchronous](../../decisions.md#090--keep-output-staging-and-commit-asynchronous)

**Partial**

- [004 · Allocate at launch and take turns](../../decisions.md#004--allocate-at-launch-and-take-turns)
- [025 · Publish complete saves and preserve volume bindings](../../decisions.md#025--publish-complete-saves-and-preserve-volume-bindings)
- [041 · Keep controls responsive when input queues fill](../../decisions.md#041--keep-controls-responsive-when-input-queues-fill)
- [042 · Let recipients read input when ready](../../decisions.md#042--let-recipients-read-input-when-ready)
- [052 · Combine synchronous calls with waitable operations](../../decisions.md#052--combine-synchronous-calls-with-waitable-operations)
- [085 · Release each buffer after its last use](../../decisions.md#085--release-each-buffer-after-its-last-use)
- [127 · Reconcile presentation after window closure](../../decisions.md#127--reconcile-presentation-after-window-closure)
- [129 · Checkpoint the layout that reached the display](../../decisions.md#129--checkpoint-the-layout-that-reached-the-display)
- [166 · Bound v0.2.0 to one desktop and an installed editor](../../decisions.md#166--bound-v020-to-one-desktop-and-an-installed-editor)
- [168 · Share window records across terminal and application owners](../../decisions.md#168--share-window-records-across-terminal-and-application-owners)
- [170 · Protect complete RGB24 application images and recovery capacity](../../decisions.md#170--protect-complete-rgb24-application-images-and-recovery-capacity)
- [171 · Account for work in hierarchical resource groups](../../decisions.md#171--account-for-work-in-hierarchical-resource-groups)
- [175 · Back committed memory and reclaim idle caches by agreement](../../decisions.md#175--back-committed-memory-and-reclaim-idle-caches-by-agreement)
- [186 · Protect interactive progress during slow operations](../../decisions.md#186--protect-interactive-progress-during-slow-operations)

**Design**

- [173 · Share CPU time fairly and bound interactive preference](../../decisions.md#173--share-cpu-time-fairly-and-bound-interactive-preference)
- [174 · Balance work automatically with soft CPU affinity](../../decisions.md#174--balance-work-automatically-with-soft-cpu-affinity)
- [176 · Share accelerators fairly and bound interactive preference](../../decisions.md#176--share-accelerators-fairly-and-bound-interactive-preference)
- [177 · Share storage I/O fairly and advance urgent dependencies](../../decisions.md#177--share-storage-io-fairly-and-advance-urgent-dependencies)
- [178 · Reserve timed service and verify end-to-end bounds separately](../../decisions.md#178--reserve-timed-service-and-verify-end-to-end-bounds-separately)
- [179 · Negotiate complete resource configurations for each job](../../decisions.md#179--negotiate-complete-resource-configurations-for-each-job)
- [187 · Recover recording segments independently of the selected edit](../../decisions.md#187--recover-recording-segments-independently-of-the-selected-edit)
- [188 · Pursue atomic incremental file revisions](../../decisions.md#188--pursue-atomic-incremental-file-revisions)
- [191 · Admit terminals and applications by available resources](../../decisions.md#191--admit-terminals-and-applications-by-available-resources)

<!-- /decision-index -->
