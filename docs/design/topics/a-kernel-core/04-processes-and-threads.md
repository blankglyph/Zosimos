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
