# D · Security and isolation

[Design by topic](../README.md) · Previous group: [C · Data](../c-data/README.md) · Next group: [E · Running programs](../e-programs/README.md)

Who may do what, and how the system resists misuse. Capability-based access control is the foundation of Zosimos and is implemented. Users, authenticated boot and auditing have not started. The [security model](../../../manual/15-security-model.md) lists the trusted base and known gaps. Statuses use the [legend in the topic index](../README.md#status-labels).

| # | Topic | Status | In brief |
|---|---|---|---|
| 16 | [Identity and authentication](16-identity-and-authentication.md) | Not started | One local user, no login. |
| 17 | [Access control](17-access-control.md) | Implemented | Capabilities only. Names and paths confer nothing. |
| 18 | [Sandboxing and app isolation](18-sandboxing-and-app-isolation.md) | Partial | Every process confined to its grants. Per-app profiles are design only. |
| 19 | [Exploit mitigations](19-exploit-mitigations.md) | Partial | NX, WP, W^X and guard pages. No SMEP, SMAP or randomization. |
| 20 | [Trusted boot and integrity](20-trusted-boot-and-integrity.md) | Not started | No authenticated boot or publisher signing. |
| 21 | [Auditing](21-auditing.md) | Not started | Nothing yet. |
