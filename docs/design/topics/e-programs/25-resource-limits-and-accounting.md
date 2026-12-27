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

**Fixed limits.** The kernel allows 32 tasks, 32 handles per task, 32 readiness methods per service and eight offers per call. It allocates the initial address space eagerly, so insufficient memory for those pages prevents launch. Later operations can still run out of resources. See [current limits](../../../manual/18-roadmap-and-limits.md#184-fixed-limits).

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

<!-- decision-index -->
## Decision coverage

[Code, checks and obligations](../../coverage.md) · Run `python3 tools/decisions.py lookup topic:25` for the full list.

**Live**

- [039 · Allocate private memory separately at launch](../../decisions.md#039--allocate-private-memory-separately-at-launch)
- [049 · Charge system calls to the calling task](../../decisions.md#049--charge-system-calls-to-the-calling-task)
- [056 · Reserve recovery capacity for each supervised role](../../decisions.md#056--reserve-recovery-capacity-for-each-supervised-role)
- [061 · Contain repeated view failures](../../decisions.md#061--contain-repeated-view-failures)
- [066 · Protect one foreground command per terminal](../../decisions.md#066--protect-one-foreground-command-per-terminal)
- [086 · Bound each output to one pending presentation](../../decisions.md#086--bound-each-output-to-one-pending-presentation)

**Partial**

- [004 · Allocate at launch and take turns](../../decisions.md#004--allocate-at-launch-and-take-turns)
- [022 · Store extents inline and grow into a tree](../../decisions.md#022--store-extents-inline-and-grow-into-a-tree)
- [041 · Keep controls responsive when input queues fill](../../decisions.md#041--keep-controls-responsive-when-input-queues-fill)
- [042 · Let recipients read input when ready](../../decisions.md#042--let-recipients-read-input-when-ready)
- [084 · Use protected memory objects and bounded copies](../../decisions.md#084--use-protected-memory-objects-and-bounded-copies)
- [109 · Bound protected allocation and recovery work](../../decisions.md#109--bound-protected-allocation-and-recovery-work)
- [130 · Secure capacity through resource owners](../../decisions.md#130--secure-capacity-through-resource-owners)
- [142 · Reserve device resources before activation](../../decisions.md#142--reserve-device-resources-before-activation)
- [149 · Stage essential boot drivers before firmware exit](../../decisions.md#149--stage-essential-boot-drivers-before-firmware-exit)
- [150 · Separate kernel virtual addresses from boot placement](../../decisions.md#150--separate-kernel-virtual-addresses-from-boot-placement)
- [151 · Check physical ranges and live claims together](../../decisions.md#151--check-physical-ranges-and-live-claims-together)
- [152 · Size frame stacks by admitted memory](../../decisions.md#152--size-frame-stacks-by-admitted-memory)
- [153 · Map managed RAM through a sparse supervisor region](../../decisions.md#153--map-managed-ram-through-a-sparse-supervisor-region)
- [154 · Limit device addresses to verified paths](../../decisions.md#154--limit-device-addresses-to-verified-paths)
- [155 · Preserve independent evidence for each regression case](../../decisions.md#155--preserve-independent-evidence-for-each-regression-case)
- [157 · Recover a stalled pointer without replaying input](../../decisions.md#157--recover-a-stalled-pointer-without-replaying-input)
- [158 · Keep a spare pointer available on paired Q35](../../decisions.md#158--keep-a-spare-pointer-available-on-paired-q35)
- [159 · Recover the desktop with a standby keyboard](../../decisions.md#159--recover-the-desktop-with-a-standby-keyboard)
- [161 · Let the scene controller collect pending targeting questions](../../decisions.md#161--let-the-scene-controller-collect-pending-targeting-questions)
- [162 · Retire a persistently unresponsive primary keyboard driver](../../decisions.md#162--retire-a-persistently-unresponsive-primary-keyboard-driver)
- [165 · Warn outside a failed guest display](../../decisions.md#165--warn-outside-a-failed-guest-display)
- [166 · Bound v0.2.0 to one desktop and an installed editor](../../decisions.md#166--bound-v020-to-one-desktop-and-an-installed-editor)
- [HW-08 · Minimum memory](../../hardware-profiles.md#accepted-choices)
- [HW-09 · Minimum storage](../../hardware-profiles.md#accepted-choices)
- [HW-10 · Graphics, resolution, memory](../../hardware-profiles.md#accepted-choices)

**Diagnostic**

- [107 · Budget protected window buffers on demand](../../decisions.md#107--budget-protected-window-buffers-on-demand)
- [112 · Share desktop capacity and protect essential operations](../../decisions.md#112--share-desktop-capacity-and-protect-essential-operations)

**Design**

- [HW-07 · Unified memory · Design objective](../../hardware-profiles.md#accepted-choices)
- [HW-15 · Hardware acceleration](../../hardware-profiles.md#accepted-choices)

**Tentative**

- [136 · Share audio devices while protecting active streams](../../decisions.md#136--share-audio-devices-while-protecting-active-streams)
- [143 · Protect time-sensitive audio with bounded CPU reservations](../../decisions.md#143--protect-time-sensitive-audio-with-bounded-cpu-reservations)

<!-- /decision-index -->
