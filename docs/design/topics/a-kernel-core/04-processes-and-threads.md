# 4 · Processes and threads

[Design by topic](../README.md) › [A · Kernel core](README.md) · Previous: [3 · Interrupts, exceptions and system calls](03-interrupts-exceptions-and-system-calls.md) · Next: [5 · CPU scheduling](05-cpu-scheduling.md)

**Status: Partial.** Each task is one thread with its own address space. Multiple threads per task are not supported.

## Overview

A *process* is a running program with its own memory and resources. A *thread* is one flow of execution inside it. Most operating systems allow many threads per process, sharing its memory. The OS creates processes, tracks their state, reports how they ended and cleans up after them.

Zosimos calls a process a *task*. Today every task has exactly one thread.

## How it works

**The task record.** A task is one address space, one thread, one saved CPU state and one 32-slot capability table. The kernel has a fixed pool of 32 task records ([manual 5.1](../../../manual/05-tasks-scheduling-interrupts.md#51-the-task-record)).

**Lifecycle.**

1. **Building.** Init calls CREATE through its Factory capability and gets a control handle. While the child is building, init maps its image page by page, grants its startup capabilities and, for authorized roles, adds private memory or devices. Construction is eager: if anything fails, ABORT releases everything.
2. **Running.** START makes the task runnable. It then moves between Ready and blocked states (Calling, Receiving, Watching, Sleeping, Waiting) as it uses the kernel ([task states](../../../manual/05-tasks-scheduling-interrupts.md#52-task-states)).
3. **Exited.** EXIT or a fault frees the task's memory and handles at once. Only a small completion record remains, and only while someone holds a control or wait handle for it.
4. **Free.** Once the record is collected or abandoned, the slot can be reused.

```mermaid
stateDiagram-v2
    [*] --> Free
    Free --> Building: CREATE by init
    Building --> Free: ABORT or construction fails
    Building --> Ready: START
    Ready --> Calling: CALL
    Calling --> Ready: reply, peer lost or call revoked
    Ready --> Receiving: RECEIVE with nothing pending
    Receiving --> Ready: a client calls
    Ready --> Watching: WAIT_ANY with nothing ready
    Watching --> Ready: readiness, closure or deadline
    Ready --> Waiting: WAIT on a running child
    Waiting --> Ready: child exits or faults
    Ready --> Exited: EXIT, fault or termination
    Exited --> Free: record collected or abandoned
```

The diagram leaves out SLEEP_TICK, which parks a task until the next 10 ms boundary.

**Launching a program.** A program never creates tasks itself. It sends a launch request to init: a selector, up to 255 arguments and up to eight named grants, all in one 512-byte message ([launch protocol](../../../manual/09-init-and-supervision.md#95-the-launch-protocol)). Init validates the request and builds the child. It then converts its control handle into a one-use *wait handle* for the caller.

```mermaid
sequenceDiagram
    participant P as Parent, such as the shell
    participant I as Init
    participant K as Kernel
    participant C as Child
    P->>I: LAUNCH selector, arguments, grant offers
    I->>I: validate the request, find the image
    I->>K: CREATE
    K-->>I: control handle
    loop each image page
        I->>K: MAP the page with its permissions
    end
    I->>K: GRANT the startup capabilities
    I->>K: START
    I->>K: MAKE_WAIT
    I-->>P: reply with the one-use wait handle
    Note over C: runs with only its grants
    C->>K: EXIT 0
    P->>K: WAIT
    K-->>P: status OK and a record: exited with 0
```

**How a task ends.** WAIT consumes the wait handle and returns a tagged record: a voluntary exit code, a fault (vector, RIP and CR2 for page faults) or a termination. The record is separate from WAIT's own status, so a failed wait is never confused with a program's exit code ([ADR 012](../../decisions.md#012--separate-wait-errors-from-process-outcomes)).

**Stopping a task.** Waiting and stopping are separate rights. During construction, init can derive inspection and termination rights to the child. The graphical shells use them for `ps`, `stop ID` and Ctrl+C on the command running in each terminal ([ADR 063](../../decisions.md#063--limit-process-control-to-authorized-commands)).

**Essential tasks.** Init and the serial console are marked essential. If one exits or faults, the kernel prints a diagnostic and halts.

## Design decisions

| Record | Choice |
|---|---|
| [ADR 004](../../decisions.md#004--allocate-at-launch-and-take-turns) | 32 task records, each with one thread, a private address space and 32 handle slots. Construction is eager and aborts cleanly on failure. |
| [ADR 006](../../decisions.md#006--keep-recovery-observable) | A fault ends only the offending task and frees its memory and handles. |
| [ADR 008](../../decisions.md#008--separate-the-executable-name-from-arguments), [ADR 015](../../decisions.md#015--derive-argument-limits-from-the-launch-format) | A launch carries a counted selector and arguments, up to 255 arguments within 512 bytes. Only the shell parses quoting. |
| [ADR 010](../../decisions.md#010--copy-request-endpoints-and-move-reply-handles), [ADR 012](../../decisions.md#012--separate-wait-errors-from-process-outcomes) | Exit status survives only while a control or wait handle exists. WAIT returns a tagged exit, fault or termination record. |
| [ADR 063](../../decisions.md#063--limit-process-control-to-authorized-commands) | Inspection and termination are separate rights. A wait handle or numeric ID cannot stop a task. |

## Missing and open

- **Threads.** A task cannot have more than one thread. Per-task records such as the wait result area would need revisiting first ([ADR 012](../../decisions.md#012--separate-wait-errors-from-process-outcomes), [ADR 051](../../decisions.md#051--return-wait-results-in-the-private-buffer-page)).
- **Jobs.** Background jobs and multiprocess job control are outside v0.1.0 ([manual 18.6](../../../manual/18-roadmap-and-limits.md#186-outside-the-release-scope)).
- **Table size.** The 32-task pool is fixed.

## Related topics

[5 · CPU scheduling](05-cpu-scheduling.md) · [22 · Program loading](../e-programs/22-program-loading.md) · [25 · Resource limits and accounting](../e-programs/25-resource-limits-and-accounting.md)

## Where to look

- **Source.** [`kernel/task.odin`](../../../../kernel/task.odin), [`kernel/process.odin`](../../../../kernel/process.odin), [`user/init/process.odin`](../../../../user/init/process.odin).
- **Manual.** [Tasks, scheduling and interrupts](../../../manual/05-tasks-scheduling-interrupts.md), [Launching children](../../../manual/08-native-runtime-and-apps.md#87-launching-children).

<!-- decision-index -->
## Decision coverage

[Code, checks and obligations](../../coverage.md) · Run `python3 tools/decisions.py lookup topic:4` for the full list.

**Live**

- [006 · Keep recovery observable](../../decisions.md#006--keep-recovery-observable)
- [008 · Separate the executable name from arguments](../../decisions.md#008--separate-the-executable-name-from-arguments)
- [010 · Copy request endpoints and move reply handles](../../decisions.md#010--copy-request-endpoints-and-move-reply-handles)
- [012 · Separate wait errors from process outcomes](../../decisions.md#012--separate-wait-errors-from-process-outcomes)
- [015 · Derive argument limits from the launch format](../../decisions.md#015--derive-argument-limits-from-the-launch-format)
- [033 · Give each terminal one foreground job at a time](../../decisions.md#033--give-each-terminal-one-foreground-job-at-a-time)
- [035 · Separate exit monitoring from desktop recovery policy](../../decisions.md#035--separate-exit-monitoring-from-desktop-recovery-policy)
- [039 · Allocate private memory separately at launch](../../decisions.md#039--allocate-private-memory-separately-at-launch)
- [051 · Return wait results in the private buffer page](../../decisions.md#051--return-wait-results-in-the-private-buffer-page)
- [058 · Reject the operation that would close a circular wait](../../decisions.md#058--reject-the-operation-that-would-close-a-circular-wait)
- [063 · Limit process control to authorized commands](../../decisions.md#063--limit-process-control-to-authorized-commands)
- [064 · Control foreground work from preparation through completion](../../decisions.md#064--control-foreground-work-from-preparation-through-completion)
- [066 · Protect one foreground command per terminal](../../decisions.md#066--protect-one-foreground-command-per-terminal)

**Partial**

- [004 · Allocate at launch and take turns](../../decisions.md#004--allocate-at-launch-and-take-turns)
- [037 · Keep init minimal and responsive](../../decisions.md#037--keep-init-minimal-and-responsive)
- [111 · Close a window independently of its process](../../decisions.md#111--close-a-window-independently-of-its-process)
- [112 · Share desktop capacity and protect essential operations](../../decisions.md#112--share-desktop-capacity-and-protect-essential-operations)
- [130 · Secure capacity through resource owners](../../decisions.md#130--secure-capacity-through-resource-owners)
- [152 · Size frame stacks by admitted memory](../../decisions.md#152--size-frame-stacks-by-admitted-memory)
- [153 · Map managed RAM through a sparse supervisor region](../../decisions.md#153--map-managed-ram-through-a-sparse-supervisor-region)
- [166 · Bound v0.2.0 to one desktop and an installed editor](../../decisions.md#166--bound-v020-to-one-desktop-and-an-installed-editor)
- [168 · Share window records across terminal and application owners](../../decisions.md#168--share-window-records-across-terminal-and-application-owners)
- [170 · Protect complete RGB24 application images and recovery capacity](../../decisions.md#170--protect-complete-rgb24-application-images-and-recovery-capacity)
- [171 · Account for work in hierarchical resource groups](../../decisions.md#171--account-for-work-in-hierarchical-resource-groups)
- [175 · Back committed memory and reclaim idle caches by agreement](../../decisions.md#175--back-committed-memory-and-reclaim-idle-caches-by-agreement)
- [185 · Run the system picker independently of the file manager](../../decisions.md#185--run-the-system-picker-independently-of-the-file-manager)
- [186 · Protect interactive progress during slow operations](../../decisions.md#186--protect-interactive-progress-during-slow-operations)

**Design**

- [172 · Guarantee approved minimums and share spare capacity](../../decisions.md#172--guarantee-approved-minimums-and-share-spare-capacity)
- [173 · Share CPU time fairly and bound interactive preference](../../decisions.md#173--share-cpu-time-fairly-and-bound-interactive-preference)
- [174 · Balance work automatically with soft CPU affinity](../../decisions.md#174--balance-work-automatically-with-soft-cpu-affinity)
- [176 · Share accelerators fairly and bound interactive preference](../../decisions.md#176--share-accelerators-fairly-and-bound-interactive-preference)
- [177 · Share storage I/O fairly and advance urgent dependencies](../../decisions.md#177--share-storage-io-fairly-and-advance-urgent-dependencies)
- [178 · Reserve timed service and verify end-to-end bounds separately](../../decisions.md#178--reserve-timed-service-and-verify-end-to-end-bounds-separately)
- [179 · Negotiate complete resource configurations for each job](../../decisions.md#179--negotiate-complete-resource-configurations-for-each-job)
- [191 · Admit terminals and applications by available resources](../../decisions.md#191--admit-terminals-and-applications-by-available-resources)

**Tentative**

- [141 · Isolate audio processing by authority and failure impact](../../decisions.md#141--isolate-audio-processing-by-authority-and-failure-impact)

<!-- /decision-index -->
