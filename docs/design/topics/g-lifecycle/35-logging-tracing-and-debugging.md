# 35 · Logging, tracing and debugging

[Design by topic](../README.md) › [G · Lifecycle and operations](README.md) · Previous: [34 · Software installation and updates](34-software-installation-and-updates.md) · Next: [36 · Reliability and recovery](36-reliability-and-recovery.md)

**Status: Partial.** Serial diagnostics, structured fault reports and a host debugger connection exist. There is no system log, tracing interface or on-device debugger.

## Overview

When something goes wrong, people need to find out why:

- **Logs** record what happened.
- **Tracing** follows a request or measures timing across components.
- **Profilers** show where time goes.
- **Debuggers** pause a program and inspect its state.
- **Crash dumps** preserve a failed program's state for later analysis.

In a microkernel one user action crosses several processes, so following it across process boundaries matters more than in a monolithic kernel.

## How it works

**Inside the guest:**

- **Kernel serial writer.** Reports boot progress and fatal errors such as a kernel exception or an essential service failure, even when no user-space console runs ([ADR 006](../../decisions.md#006--keep-recovery-observable)).
- **Fault records.** When a program faults, its waiter receives the vector, RIP and, for page faults, the address. The shell prints `Command faulted. Check for changes.` ([ADR 012](../../decisions.md#012--separate-wait-errors-from-process-outcomes)).
- **Supervision messages.** Init keeps a bounded diagnostic queue for each terminal, such as `init: shell faulted`. The terminal pulls messages through a private grant, so an unread queue never stalls recovery ([ADR 017](../../decisions.md#017--supervise-the-shell-in-init)).

```mermaid
flowchart LR
    K["Kernel"] -->|"boot progress, fatal errors"| SER[("Serial port")]
    SER --> LOG["Host: build/*.log transcripts"]
    I["Init"] -->|"init: shell faulted"| Q["Per-terminal<br/>diagnostic queue"]
    Q -->|"pulled through a private grant"| T["Terminal"]
    C["Faulting program"] -->|"fault record:<br/>vector, RIP, CR2"| W["Its waiter,<br/>usually the shell"]
    W -->|"Command faulted.<br/>Check for changes."| T
```

**On the host** ([testing and debugging](../../../manual/08-native-runtime-and-apps.md#811-testing-and-debugging-your-program)):

- QEMU transcripts in `build/*.log` record serial output for each test run ([lab guide](../../../guides/lab.md)).
- `make debug` starts QEMU paused with a GDB socket.
- `addr2line -f -e build/NAME.elf` maps a fault's RIP to a source line.
- Pure logic runs under `odin test` on the host.
- A separate [scheduling trace kernel](../../../../kernel/schedule_trace.odin) checks CPU accounting under contention. `make profile` profiles a workload in a separate TCG run.

## Design decisions

| Record | Choice |
|---|---|
| [ADR 006](../../decisions.md#006--keep-recovery-observable) | Keep a minimal kernel serial writer for early and fatal errors. |
| [ADR 012](../../decisions.md#012--separate-wait-errors-from-process-outcomes) | A wait owner can inspect a fault record without a kernel log or debugger service. |
| [ADR 017](../../decisions.md#017--supervise-the-shell-in-init) | Init keeps a bounded diagnostic queue for each shell. A stalled reader cannot delay other reports. |
| [ADR 019](../../decisions.md#019--define-native-tools-by-their-actions) | The GDB socket belongs to the host development workflow. |
| [ADR 049](../../decisions.md#049--charge-system-calls-to-the-calling-task) | The normal kernel exposes no tracing operation. |

## Missing and open

- **Logs.** No system log service. [ADR 027](../../decisions.md#5--private-profiles) plans managed application logs.
- **On the device.** No tracing or profiling interface and no debugger.
- **Crash dumps.** None.

## Related topics

[21 · Auditing](../d-security/21-auditing.md) · [36 · Reliability and recovery](36-reliability-and-recovery.md) · [Cross-cutting qualities](../cross-cutting.md)

## Where to look

- **Source.** [`user/init/reports.odin`](../../../../user/init/reports.odin), [`kernel/schedule_trace.odin`](../../../../kernel/schedule_trace.odin), [`Makefile`](../../../../Makefile).
- **Manual.** [Testing](../../../manual/16-testing.md), [Diagnostics](../../../code/diagnostics.md).
