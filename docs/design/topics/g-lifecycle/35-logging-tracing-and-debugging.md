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
- **Launcher status.** The paired guest has no serial console. The kernel sends one fixed code for the first fatal cause and the [host launcher warns the user](../../../guides/getting-started.md#if-zosimos-stops-while-you-are-working). The code carries no registers or stack.
- **Fault records.** When a program faults, its waiter receives the vector, RIP and, for page faults, the address. The shell prints `Command faulted. Check for changes.` ([ADR 012](../../decisions.md#012--separate-wait-errors-from-process-outcomes)).
- **Supervision messages.** Init keeps a bounded diagnostic queue for each terminal, such as `init: shell faulted`. The terminal pulls messages through a private grant, so an unread queue never stalls recovery ([ADR 017](../../decisions.md#017--supervise-the-shell-in-init)).

```mermaid
flowchart LR
    K["Kernel"] -->|"boot progress, fatal errors"| SER[("Serial port")]
    SER --> LOG["Host: build/*.log transcripts"]
    K -->|"paired kit: startup and fatal codes"| LCH["Host launcher<br/>warnings"]
    I["Init"] -->|"init: shell faulted"| Q["Per-terminal<br/>diagnostic queue"]
    Q -->|"pulled through a private grant"| T["Terminal"]
    C["Faulting program"] -->|"fault record:<br/>vector, RIP, CR2"| W["Its waiter,<br/>usually the shell"]
    W -->|"Command faulted.<br/>Check for changes."| T
```

**On the host** ([testing and debugging](../../../manual/08-native-runtime-and-apps.md#811-testing-and-debugging-your-program)):

- QEMU transcripts in `build/*.log` record serial output for each test run ([serial logs](../../../guides/lab.md)).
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

<!-- decision-index -->
## Decision coverage

[Code, checks and obligations](../../coverage.md) · Run `python3 tools/decisions.py lookup topic:35` for the full list.

**Live**

- [005 · Give applications narrow handles](../../decisions.md#005--give-applications-narrow-handles)
- [006 · Keep recovery observable](../../decisions.md#006--keep-recovery-observable)
- [012 · Separate wait errors from process outcomes](../../decisions.md#012--separate-wait-errors-from-process-outcomes)
- [017 · Supervise the shell in init](../../decisions.md#017--supervise-the-shell-in-init)
- [019 · Define native tools by their actions](../../decisions.md#019--define-native-tools-by-their-actions)
- [049 · Charge system calls to the calling task](../../decisions.md#049--charge-system-calls-to-the-calling-task)

**Partial**

- [027 · Manage installations in user space](../../decisions.md#027--manage-installations-in-user-space)
- [089 · Verify presentation by displayed content](../../decisions.md#089--verify-presentation-by-displayed-content)
- [155 · Preserve independent evidence for each regression case](../../decisions.md#155--preserve-independent-evidence-for-each-regression-case)
- [166 · Bound v0.2.0 to one desktop and an installed editor](../../decisions.md#166--bound-v020-to-one-desktop-and-an-installed-editor)
- [168 · Share window records across terminal and application owners](../../decisions.md#168--share-window-records-across-terminal-and-application-owners)
- [169 · Keep one exact native ABI and version application interfaces separately](../../decisions.md#169--keep-one-exact-native-abi-and-version-application-interfaces-separately)
- [171 · Account for work in hierarchical resource groups](../../decisions.md#171--account-for-work-in-hierarchical-resource-groups)
- [175 · Back committed memory and reclaim idle caches by agreement](../../decisions.md#175--back-committed-memory-and-reclaim-idle-caches-by-agreement)
- [182 · Restore the previous application build offline](../../decisions.md#182--restore-the-previous-application-build-offline)

**Diagnostic**

- [093 · Trace host delivery by content](../../decisions.md#093--trace-host-delivery-by-content)
- [096 · Measure the persistent candidate with an ordinary application](../../decisions.md#096--measure-the-persistent-candidate-with-an-ordinary-application)
- [097 · Trace the installed workload on the host](../../decisions.md#097--trace-the-installed-workload-on-the-host)
- [098 · Evaluate a separate host presenter](../../decisions.md#098--evaluate-a-separate-host-presenter)
- [099 · Screen host Vulkan before interactive qualification](../../decisions.md#099--screen-host-vulkan-before-interactive-qualification)

**Design**

- [167 · Use a custom Odin compiler for applications only](../../decisions.md#167--use-a-custom-odin-compiler-for-applications-only)
- [173 · Share CPU time fairly and bound interactive preference](../../decisions.md#173--share-cpu-time-fairly-and-bound-interactive-preference)
- [176 · Share accelerators fairly and bound interactive preference](../../decisions.md#176--share-accelerators-fairly-and-bound-interactive-preference)
- [177 · Share storage I/O fairly and advance urgent dependencies](../../decisions.md#177--share-storage-io-fairly-and-advance-urgent-dependencies)
- [178 · Reserve timed service and verify end-to-end bounds separately](../../decisions.md#178--reserve-timed-service-and-verify-end-to-end-bounds-separately)
- [179 · Negotiate complete resource configurations for each job](../../decisions.md#179--negotiate-complete-resource-configurations-for-each-job)
- [187 · Recover recording segments independently of the selected edit](../../decisions.md#187--recover-recording-segments-independently-of-the-selected-edit)
- [189 · Compose capabilities per application action](../../decisions.md#189--compose-capabilities-per-application-action)
- [191 · Admit terminals and applications by available resources](../../decisions.md#191--admit-terminals-and-applications-by-available-resources)

**Tentative**

- [145 · Relate independent audio clocks to a common timeline](../../decisions.md#145--relate-independent-audio-clocks-to-a-common-timeline)

<!-- /decision-index -->
