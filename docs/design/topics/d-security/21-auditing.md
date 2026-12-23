# 21 · Auditing

[Design by topic](../README.md) › [D · Security and isolation](README.md) · Previous: [20 · Trusted boot and integrity](20-trusted-boot-and-integrity.md) · Next: [22 · Program loading](../e-programs/22-program-loading.md)

**Status: Not started.** No record of security-relevant actions exists.

## Overview

An audit log records security-relevant events so they can be reviewed later: logins, permission grants and revocations, denied operations, installations and configuration changes. It differs from ordinary logging in three ways:

- It must be complete for the events it covers.
- It must resist tampering, even by the programs it records.
- Reading it is itself a privileged operation.

## How it works

Nothing runs yet. The system reports failures to whoever waits on them, and init keeps bounded diagnostic queues for the terminals ([35 · Logging, tracing and debugging](../g-lifecycle/35-logging-tracing-and-debugging.md)). Neither is an audit record.

### What a design must decide

These questions are open. No decision has been recorded.

- **Events.** Which events are recorded: grants, revocations, launches, installations, denials or storage changes.
- **Recorders.** Which components record them. The kernel sees every capability check, while services see meaning.
- **Retention.** How records are stored, protected from tampering and bounded in size.
- **Readers.** Who may read them, and how that authority is granted.
- **Cost.** How recording affects performance on common paths.

## Design decisions

No auditing decision exists. These records already set boundaries:

| Record | Boundary already set |
|---|---|
| [ADR 006](../../decisions.md#006--keep-recovery-observable) | Keep recovery observable. Failures are reported to their waiter. |
| [ADR 035](../../decisions.md#035--separate-exit-monitoring-from-desktop-recovery-policy) | Monitoring an exit grants no authority to inspect or terminate a process. |
| [ADR 027 · Private profiles](../../decisions.md#5--private-profiles) | Managed logs are planned. |

## Missing and open

- **Everything.** An audit log and the authority model for reading it.

## Related topics

[17 · Access control](17-access-control.md) · [35 · Logging, tracing and debugging](../g-lifecycle/35-logging-tracing-and-debugging.md)

<!-- decision-index -->
## Decision coverage

[Code, checks and obligations](../../coverage.md) · Run `python3 tools/decisions.py lookup topic:21` for the full list.

**Live**

- [005 · Give applications narrow handles](../../decisions.md#005--give-applications-narrow-handles)
- [006 · Keep recovery observable](../../decisions.md#006--keep-recovery-observable)
- [035 · Separate exit monitoring from desktop recovery policy](../../decisions.md#035--separate-exit-monitoring-from-desktop-recovery-policy)

**Partial**

- [027 · Manage installations in user space](../../decisions.md#027--manage-installations-in-user-space)

**Tentative**

- [140 · Limit audio capture to authorized sources and lifetimes](../../decisions.md#140--limit-audio-capture-to-authorized-sources-and-lifetimes)

<!-- /decision-index -->
