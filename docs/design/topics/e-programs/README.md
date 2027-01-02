# E · Running programs

[Design by topic](../README.md) · Previous group: [D · Security and isolation](../d-security/README.md) · Next group: [F · User-facing](../f-user-facing/README.md)

How programs are loaded, what interface they build on and how resources are shared between them. Statuses use the [legend in the topic index](../README.md#status-labels).

| # | Topic | Status | In brief |
|---|---|---|---|
| 22 | [Program loading](22-program-loading.md) | Implemented | Validated static ELF. No dynamic linking. |
| 23 | [System libraries and ABI](23-system-libraries-and-abi.md) | Partial | Odin runtime on ABI 22. Unstable by policy, optional application heap. |
| 24 | [Application platform](24-application-platform.md) | Partial | Terminal document actions and an experimental window API. Notepad uses optional immediate-mode controls. |
| 25 | [Resource limits and accounting](25-resource-limits-and-accounting.md) | Partial | Recovery and foreground reservations. No general quotas. |
