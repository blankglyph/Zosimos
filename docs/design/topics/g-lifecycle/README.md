# G · Lifecycle and operations

[Design by topic](../README.md) · Previous group: [F · User-facing](../f-user-facing/README.md) · Next: [Cross-cutting qualities](../cross-cutting.md)

Keeping a system running over time: supervising services, configuring the system, installing software, diagnosing faults and recovering from them. Statuses use the [legend in the topic index](../README.md#status-labels).

| # | Topic | Status | In brief |
|---|---|---|---|
| 32 | [Service management](32-service-management.md) | Partial | Init and desktop supervision with retry budgets. Selected stalls have deadlines. General hang detection remains open. |
| 33 | [Configuration and settings](33-configuration-and-settings.md) | Not started | No settings service. App profile rules are design only. |
| 34 | [Software installation and updates](34-software-installation-and-updates.md) | Partial | Personal file installs, approved replacement and removal work. Repositories and voluntary OS updates are design only. |
| 35 | [Logging, tracing and debugging](35-logging-tracing-and-debugging.md) | Partial | Serial diagnostics, fault records, host GDB. No system log. |
| 36 | [Reliability and recovery](36-reliability-and-recovery.md) | Partial | Bounded graphical recovery under resource pressure. General hang detection and system repair remain open. |
| 37 | [Virtualization and compatibility](37-virtualization-and-compatibility.md) | Not started | Optional isolated environments required. Mechanism undecided. |
| 38 | [Portability](38-portability.md) | Partial | Multi-architecture design. x86-64 only. |
