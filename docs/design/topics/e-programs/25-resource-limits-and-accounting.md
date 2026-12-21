# 25 · Resource limits and accounting

[Design by topic](../README.md) › [E · Running programs](README.md) · Previous: [24 · Application platform](24-application-platform.md) · Next: [26 · Console, terminal and shell](../f-user-facing/26-console-terminal-and-shell.md)

**Status: Partial.** Recovery and foreground capacity are reserved. General per-application or per-user quotas are undecided.

## Overview

An OS must stop one program from starving others of CPU time, memory, handles or storage. The usual tools are:

- **Limits.** For example, a maximum number of open files.
- **Quotas.** Per user or per group of processes, such as Linux cgroups.
- **Accounting.** Recording who used what.
- **Policy.** What happens when resources run out, from refusing a request to killing a process.

A subtler need is keeping enough in reserve that recovery itself can still run when everything else is full.

## How it works

**Fixed tables.** Every kernel table has a fixed size: 32 tasks, 32 handles per task, 32 readiness methods per service and eight offers per call. Address spaces are built eagerly, so running out of memory makes a launch fail cleanly rather than crash a program later ([fixed limits](../../../manual/18-roadmap-and-limits.md#184-fixed-limits)).

**CPU.** Preemptive round robin stops any program from monopolizing the CPU. Each task's allowance is charged for its own code and system calls, not for interrupts ([5 · CPU scheduling](../a-kernel-core/05-cpu-scheduling.md)).

**Reservations for recovery.** Before init starts a supervised role (a shell, view, display, storage provider, input service, desktop or compositor), it reserves that role's task record, a control slot and its frame balance with the kernel. An ordinary launch cannot consume the reservation, even while the role is between instances. A failed service can therefore always be replaced ([ADR 056](../../decisions.md#056--reserve-recovery-capacity-for-each-supervised-role), [recovery capacity](../../../manual/09-init-and-supervision.md#914-recovery-capacity)).

**Reservations for the user.** Each graphical terminal also has protected capacity for one foreground command: one control slot and 30 frames. Only that terminal's execution ticket can use it. A user can still start the tool they need to finish their work when other programs have filled the ordinary slots ([ADR 066](../../decisions.md#066--protect-one-foreground-command-per-terminal)).

```mermaid
flowchart TD
    a["Launch request"] --> b{"Who is asking?"}
    b -->|"init, for a supervised role"| r["Use that role's reservation:<br/>task record, control slot, frames"]
    b -->|"a terminal's execution ticket,<br/>and the image fits"| f["Use that terminal's<br/>foreground reservation"]
    b -->|"anyone else"| o{"Free task slot and<br/>frames in the ordinary pool?"}
    o -->|yes| ok["Build the task"]
    o -->|no| no["Refuse with NO_SPACE,<br/>reported apart from a child's failure"]
    r --> ok
    f --> ok
```

**Private memory budgets.** Init alone decides how much private launch memory a role gets. A requested size grants nothing ([ADR 039](../../decisions.md#039--allocate-private-memory-separately-at-launch)).

**Visibility.** Init can read the free-frame count through its `FRAME_STATS` capability.

## Design decisions

| Record | Choice |
|---|---|
| [ADR 004](../../decisions.md#004--allocate-at-launch-and-take-turns) | Fixed tables: 32 tasks and 32 handles per task. |
| [ADR 039](../../decisions.md#039--allocate-private-memory-separately-at-launch) | Init authorizes each private memory budget. |
| [ADR 049](../../decisions.md#049--charge-system-calls-to-the-calling-task) | Charge CPU time for user code and direct system calls to the caller. |
| [ADR 056](../../decisions.md#056--reserve-recovery-capacity-for-each-supervised-role) | Reserve each supervised role's task, memory and handle needs before launch. Application-wide quotas remain a separate question. |
| [ADR 066](../../decisions.md#066--protect-one-foreground-command-per-terminal) | Protect capacity for one foreground command per terminal. |
| [HW-08](../../hardware-profiles.md#accepted-choices) | Budget graphics dynamically and preserve memory for critical services. |

## Missing and open

- **Quotas.** None for applications, users or storage. Any launcher holder can consume ordinary task slots and frames ([known gaps](../../../manual/15-security-model.md#155-known-gaps)).
- **Memory pressure.** No handling beyond refusing a request.
- **Exhaustion tests.** Recovery under full exhaustion still needs integrated tests ([known issues](../../../manual/18-roadmap-and-limits.md#183-known-issues)).

## Related topics

[4 · Processes and threads](../a-kernel-core/04-processes-and-threads.md) · [6 · Memory management](../a-kernel-core/06-memory-management.md) · [32 · Service management](../g-lifecycle/32-service-management.md) · [36 · Reliability and recovery](../g-lifecycle/36-reliability-and-recovery.md)

## Where to look

- **Source.** [`kernel/reservation.odin`](../../../../kernel/reservation.odin), [`user/init/main.odin`](../../../../user/init/main.odin).
- **Tests.** [`kernel/reservation_test.odin`](../../../../kernel/reservation_test.odin), [`tools/test_grid.py`](../../../../tools/test_grid.py).
- **Manual.** [Recovery capacity](../../../manual/09-init-and-supervision.md#914-recovery-capacity), [Fixed limits](../../../manual/18-roadmap-and-limits.md#184-fixed-limits).
