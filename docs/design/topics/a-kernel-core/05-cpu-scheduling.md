# 5 · CPU scheduling

[Design by topic](../README.md) › [A · Kernel core](README.md) · Previous: [4 · Processes and threads](04-processes-and-threads.md) · Next: [6 · Memory management](06-memory-management.md)

**Status: Partial.** Equal-priority round robin on one CPU, with careful accounting and deadline handling. There are no priorities and no multicore support.

## Overview

The scheduler decides which ready task runs next and for how long. Every policy trades throughput, fairness and latency. A desktop also needs interactive work, such as echoing a keystroke, to happen quickly even while other programs compute. The usual tools are time slices (*quanta*), preemption by a timer interrupt, priorities and, on multicore machines, load balancing across CPUs.

## How it works

**Round robin.** The [scheduler](../../../../kernel/task.odin) scans the 32 task slots in a circle and resumes the first Ready task. Every task has the same priority. Before choosing, it checks all waits and sleepers, wakes any whose deadline or event has arrived and records the earliest remaining deadline ([manual 5.4](../../../manual/05-tasks-scheduling-interrupts.md#54-scheduling)).

```mermaid
flowchart TD
    A["Timer interrupt, device interrupt<br/>or blocking system call"] --> B["Charge the running task<br/>for its own work only"]
    B --> C["Check every wait and sleeper,<br/>wake those that are due"]
    C --> D{"Synchronous handoff active<br/>and partner eligible?"}
    D -->|yes| E["Run the call partner"]
    D -->|no| F["Scan the slots in a circle,<br/>take the first Ready task"]
    F --> G{"Found one?"}
    G -->|no| H["Halt the CPU until<br/>the next interrupt"]
    G -->|yes| I["Arm the timer for the earliest of:<br/>next deadline, allowance end,<br/>handoff limit"]
    E --> I
    I --> J["Resume the task"]
```

**CPU allowance.** Each task gets a quantum: 375 µs on Q35 and 10 ms on PC. Three accounting rules decide how it is spent:

- **Charged.** User code and the kernel work done directly by its system calls, including denied calls. Charge self-exit and ordinary faults through retirement preparation. A remote stop charges its requester for the direct call ([ADR 049](../../decisions.md#049--charge-system-calls-to-the-calling-task)).
- **Not charged.** Device and timer interrupt handling, the scheduler's own search and idle time.
- **Kept across blocking.** A task that blocks keeps its unused balance. Private cleanup keeps the balance and early-rotation flag until final retirement. Only exhausting the balance and then getting a new ordinary turn renews it, so a stream of short calls cannot keep resetting a full turn ([ADR 048](../../decisions.md#048--preserve-the-cpu-allowance-across-blocking)).

**Timer.** On Q35 the local APIC timer runs in one-shot mode. The kernel arms it for the earliest of the next wait deadline, the end of the running task's allowance and the end of a synchronous handoff chain. During indefinite idle it is disarmed entirely ([ADR 046](../../decisions.md#046--arm-the-timer-for-the-earliest-required-wakeup)). PC keeps a periodic 10 ms PIT tick.

**Waking on a deadline.** When a deadline makes a waiting task runnable, the running task can be rotated out early, but at most once per quantum. This helps the first wakeup, such as the input service generating a key repeat, without letting a stream of staggered timers keep interrupting one worker ([ADR 047](../../decisions.md#047--allow-one-early-rotation-per-quantum)).

**Synchronous handoffs.** When a task calls a service and blocks, the scheduler may run that service next instead of continuing the scan. When the service replies, it may run the caller next. One elapsed-time limit, 1 ms on Q35, bounds the whole chain, including nested calls. Ordinary round robin then resumes from the saved position ([ADR 053](../../decisions.md#053--bound-direct-handoffs-during-synchronous-calls)).

**Idle.** With nothing Ready, the kernel enables interrupts and halts the CPU until the next interrupt.

**Example.** Take an editor that has used 9 ms of a 10 ms allowance and its one early rotation. It resumes with 1 ms and the flag still set, whether it waited microseconds for a reply or five seconds for a key. With another worker ready, a 2 ms edit then spans two turns ([ADR 048](../../decisions.md#048--preserve-the-cpu-allowance-across-blocking)).

**A timeline.** The chart below is illustrative, with 10 ms allowances and a simplified slot order. Two CPU-bound workers share the CPU with an editor and the input service. The editor handles a key in 3 ms and blocks, keeping its other 7 ms. At 36 ms a key-repeat deadline wakes the input service while Worker B is running. B is rotated out early, keeping the rest of its turn and using up its one early rotation. The input service produces the repeat, and the editor resumes on its saved balance. The chart leaves out the terminal session, which passes the key along.

```mermaid
gantt
    title Illustrative CPU timeline with 10 ms allowances
    dateFormat x
    axisFormat %L ms
    section Worker A
    full turn :a1, 0, 10
    full turn :a2, 23, 33
    new turn :a3, 39, 49
    section Worker B
    full turn :b1, 10, 20
    rotated early at the deadline :crit, b2, 33, 36
    section Editor
    key, then blocks with 7 ms left :e1, 20, 23
    repeat on the saved balance :e2, 37, 39
    section Input service
    deadline fires, makes the repeat :i1, 36, 37
```

## Intended scheduling policy

[ADR 173](../../decisions.md#173--share-cpu-time-fairly-and-bound-interactive-preference) gives eligible users, resource groups and jobs fair shares at each level after [approved commitments](../../decisions.md#172--guarantee-approved-minimums-and-share-spare-capacity). Count actual CPU time. An editor handling a keystroke may use some of its share earlier while builds continue. Bound the preference across the system and within each group. An application cannot get extra CPU time by starting workers, repeatedly waking up or switching focus.

The current single-CPU implementation still uses round robin. Compare visible response and completed background work against ordinary fair sharing before relying on a benefit from earlier dispatch.

For multicore execution, [ADR 174](../../decisions.md#174--balance-work-automatically-with-soft-cpu-affinity) favors a previously used core when it can run the task promptly. The scheduler can move work to another eligible processor. Sum execution across all CPUs and preserve balances across migration.

## Design decisions

| Record | Choice |
|---|---|
| [ADR 004](../../decisions.md#004--allocate-at-launch-and-take-turns) | Preempt user code in equal-priority round robin. Scheduling is best effort. |
| [ADR 046](../../decisions.md#046--arm-the-timer-for-the-earliest-required-wakeup) | Arm a one-shot timer for the earliest deadline, quantum end or handoff limit. |
| [ADR 047](../../decisions.md#047--allow-one-early-rotation-per-quantum) | A deadline can force at most one early rotation in a running task's quantum. |
| [ADR 048](../../decisions.md#048--preserve-the-cpu-allowance-across-blocking) | Keep a task's remaining CPU allowance across blocking. |
| [ADR 049](../../decisions.md#049--charge-system-calls-to-the-calling-task) | Charge system call work to the caller and exclude interrupt handling. |
| [ADR 053](../../decisions.md#053--bound-direct-handoffs-during-synchronous-calls) | Tune turn length by hardware profile and bound direct handoffs across a whole synchronous call chain. |
| [ADR 057](../../decisions.md#057--accept-the-oldest-eligible-call-first) | Handoff eligibility follows the same oldest-call-first order a server uses to accept calls. |
| [ADR 173](../../decisions.md#173--share-cpu-time-fairly-and-bound-interactive-preference) | Charge bounded early service for trusted interactions to the ordinary fair share. |
| [ADR 174](../../decisions.md#174--balance-work-automatically-with-soft-cpu-affinity) | Balance work automatically and use soft affinity where it helps. |
| [ADR 178](../../decisions.md#178--reserve-timed-service-and-verify-end-to-end-bounds-separately) | Protect approved stages with enforced budgets and intervals. Qualify end-to-end timing separately. |
| [HW-01](../../hardware-profiles.md#accepted-choices) | Design for multicore systems. |

## Missing and open

- **Multicore.** Running on several CPUs needs per-CPU kernel stacks, locking and TLB invalidation first ([ADR 004](../../decisions.md#004--allocate-at-launch-and-take-turns)).
- **Open choices.** Exact dispatch rules, preference limits, identifying a trusted response across services, user priorities, explicit CPU placement controls and the admission algorithm for [timed service](../../../manual/05-tasks-scheduling-interrupts.md#timing-guarantees). [ADR 047](../../decisions.md#047--allow-one-early-rotation-per-quantum) still governs prototype deadline wakeups.
- **Audio.** [ADR 143](../../decisions.md#143--protect-time-sensitive-audio-with-bounded-cpu-reservations) tentatively proposes CPU reservations for demanding audio paths. The scheduling algorithm and timing bounds remain open.
- **Tuning.** Shorter Q35 turns cost more timer interrupts under load ([ADR 053](../../decisions.md#053--bound-direct-handoffs-during-synchronous-calls)).

## Related topics

[3 · Interrupts, exceptions and system calls](03-interrupts-exceptions-and-system-calls.md) · [7 · Inter-process communication](07-inter-process-communication.md) · [9 · Time](09-time.md) · [28 · Input](../f-user-facing/28-input.md)

## Where to look

- **Source.** [`kernel/task.odin`](../../../../kernel/task.odin), [`kernel/clock.odin`](../../../../kernel/clock.odin), [`kernel/schedule_trace.odin`](../../../../kernel/schedule_trace.odin).
- **Tests.** [`kernel/contention_test.odin`](../../../../kernel/contention_test.odin), [`tools/test_contention.py`](../../../../tools/test_contention.py).
- **Manual.** [Scheduling](../../../manual/05-tasks-scheduling-interrupts.md#54-scheduling), [Accepted timing changes](../../../manual/05-tasks-scheduling-interrupts.md#accepted-timing-changes-for-m2).

<!-- decision-index -->
## Decision coverage

[Code, checks and obligations](../../coverage.md) · Run `python3 tools/decisions.py lookup topic:5` for the full list.

**Live**

- [045 · Wait for events until an absolute deadline](../../decisions.md#045--wait-for-events-until-an-absolute-deadline)
- [046 · Arm the timer for the earliest required wakeup](../../decisions.md#046--arm-the-timer-for-the-earliest-required-wakeup)
- [047 · Allow one early rotation per quantum](../../decisions.md#047--allow-one-early-rotation-per-quantum)
- [048 · Preserve the CPU allowance across blocking](../../decisions.md#048--preserve-the-cpu-allowance-across-blocking)
- [049 · Charge system calls to the calling task](../../decisions.md#049--charge-system-calls-to-the-calling-task)
- [053 · Bound direct handoffs during synchronous calls](../../decisions.md#053--bound-direct-handoffs-during-synchronous-calls)
- [057 · Accept the oldest eligible call first](../../decisions.md#057--accept-the-oldest-eligible-call-first)
- [086 · Bound each output to one pending presentation](../../decisions.md#086--bound-each-output-to-one-pending-presentation)
- [091 · Qualify graphical performance on KVM](../../decisions.md#091--qualify-graphical-performance-on-kvm)

**Partial**

- [004 · Allocate at launch and take turns](../../decisions.md#004--allocate-at-launch-and-take-turns)
- [109 · Bound protected allocation and recovery work](../../decisions.md#109--bound-protected-allocation-and-recovery-work)
- [166 · Bound v0.2.0 to one desktop and an installed editor](../../decisions.md#166--bound-v020-to-one-desktop-and-an-installed-editor)
- [168 · Share window records across terminal and application owners](../../decisions.md#168--share-window-records-across-terminal-and-application-owners)
- [171 · Account for work in hierarchical resource groups](../../decisions.md#171--account-for-work-in-hierarchical-resource-groups)
- [175 · Back committed memory and reclaim idle caches by agreement](../../decisions.md#175--back-committed-memory-and-reclaim-idle-caches-by-agreement)
- [HW-01 · Modern hardware](../../hardware-profiles.md#accepted-choices)

**Diagnostic**

- [101 · Select ready windows before staging](../../decisions.md#101--select-ready-windows-before-staging)

**Design**

- [172 · Guarantee approved minimums and share spare capacity](../../decisions.md#172--guarantee-approved-minimums-and-share-spare-capacity)
- [173 · Share CPU time fairly and bound interactive preference](../../decisions.md#173--share-cpu-time-fairly-and-bound-interactive-preference)
- [174 · Balance work automatically with soft CPU affinity](../../decisions.md#174--balance-work-automatically-with-soft-cpu-affinity)
- [176 · Share accelerators fairly and bound interactive preference](../../decisions.md#176--share-accelerators-fairly-and-bound-interactive-preference)
- [177 · Share storage I/O fairly and advance urgent dependencies](../../decisions.md#177--share-storage-io-fairly-and-advance-urgent-dependencies)
- [178 · Reserve timed service and verify end-to-end bounds separately](../../decisions.md#178--reserve-timed-service-and-verify-end-to-end-bounds-separately)
- [179 · Negotiate complete resource configurations for each job](../../decisions.md#179--negotiate-complete-resource-configurations-for-each-job)
- [191 · Admit terminals and applications by available resources](../../decisions.md#191--admit-terminals-and-applications-by-available-resources)
- [HW-15 · Hardware acceleration](../../hardware-profiles.md#accepted-choices)

**Tentative**

- [143 · Protect time-sensitive audio with bounded CPU reservations](../../decisions.md#143--protect-time-sensitive-audio-with-bounded-cpu-reservations)

<!-- /decision-index -->
