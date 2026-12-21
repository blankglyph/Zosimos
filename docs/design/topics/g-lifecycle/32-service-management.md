# 32 · Service management

[Design by topic](../README.md) › [G · Lifecycle and operations](README.md) · Previous: [31 · Sessions and multi-user](../f-user-facing/31-sessions-and-multi-user.md) · Next: [33 · Configuration and settings](33-configuration-and-settings.md)

**Status: Partial.** Init supervises shells and core desktop services with bounded retries and reserved capacity. Some subsystem policy still sits in init, and there is no general hang detection or driver restart.

## Overview

A service manager starts background services in the right order and restarts them when they fail, without looping forever on a crash. It also tracks dependencies between services and reports their state. On Linux this is systemd or a similar init system.

In a microkernel, where drivers and file systems are services, this is also how the system recovers from component failures.

## How it works

**Init's role.** Init is the persistent root task. It alone can create tasks. It holds the one-use wait handles for essential services, so their exits are observed even if another supervisor dies. It must never wait on a peer's reply: a stalled service cannot stop init from serving unrelated launches or recovering other services ([ADR 037](../../decisions.md#037--keep-init-minimal-and-responsive)).

**Who watches whom** ([ADR 035](../../decisions.md#035--separate-exit-monitoring-from-desktop-recovery-policy), [boot roles](../../../manual/09-init-and-supervision.md#93-boot-roles)):

| Service | Observed by | Recovery decided by | Budget |
|---|---|---|---|
| Command shell | Init | Init | One start plus three automatic replacements per terminal per boot, then explicit retries on the grid |
| Desktop supervisor | Init | Init | One start plus three automatic replacements, then [explicit desktop recovery](../../decisions.md#082--retry-a-stopped-desktop-through-the-boot-devices) |
| Input service, compositor | Init | Desktop supervisor, which asks init for a replacement | Three automatic replacements each, then the same desktop recovery |
| Terminal session | Init | [Explicit fresh start](../../decisions.md#083--contain-session-loss-to-one-terminal) from the desktop | One attempt per numbered gesture |
| Terminal view | Desktop supervisor | Desktop supervisor | Three automatic replacements per terminal |
| Filesystem provider | Init | Init | Three restarts |
| Init, serial console | Kernel | None: the system halts | — |
| Block and keyboard drivers | Nobody | Not restarted | — |

```mermaid
flowchart TD
    K["Kernel"] -->|"halts the system if it fails"| I["Init"]
    K -->|"halts the system if it fails"| CON["Serial console<br/>serial boots only"]
    I -->|"restarts"| SH["Shells"]
    I -->|"restarts"| D["Desktop supervisor"]
    I -->|"restarts"| FS["Filesystem providers"]
    I -->|"watches, reports exits"| IN["Input service"]
    I -->|"watches, reports exits"| C["Compositor"]
    D -.->|"asks init to replace"| IN
    D -.->|"asks init to replace"| C
    D -->|"retries"| V["Terminal views"]
    I -.-x|"not restarted"| DRV["Block and keyboard drivers"]
```

**One loop.** [Init's supervisor](../../../../user/init/supervisor.odin) waits on all its watched services in a single WAIT_ANY. A retry is due after 100 ms of idle time or eight wakeups, whichever comes first. One service's due retry never blocks another's exit ([ADR 017](../../decisions.md#017--supervise-the-shell-in-init)).

A supervised shell moves through these states:

```mermaid
stateDiagram-v2
    [*] --> Running: first start, capacity already reserved
    Running --> Exited: exit or fault
    Exited --> Backoff: replacements left
    Backoff --> Running: retry due, start with fresh grants
    Exited --> Exhausted: three replacements used
    Exhausted --> Running: grid user requests one successful start
    Exhausted --> Exhausted: requested start failed
    Exhausted --> [*]: serial budget spent
```

**Reliable exit reports.** Init keeps a bounded record of each input service or compositor exit until the current desktop supervisor acknowledges it. A replacement supervisor that starts mid-recovery therefore inherits either a live service or a pending report ([manual 9.13](../../../manual/09-init-and-supervision.md#913-responsiveness)).

**Fresh authority.** A restarted service gets new grants. An old handle cannot silently reconnect to a replacement. Clients see CLOSED and reacquire ([ADR 006](../../decisions.md#006--keep-recovery-observable)).

**Reserved capacity.** A supervised role keeps its share of task, memory and handle capacity across automatic and manual retries ([25 · Resource limits](../e-programs/25-resource-limits-and-accounting.md)).

## Design decisions

| Record | Choice |
|---|---|
| [ADR 006](../../decisions.md#006--keep-recovery-observable) | Restarted services need fresh grants. An old handle cannot silently reconnect to a replacement. |
| [ADR 017](../../decisions.md#017--supervise-the-shell-in-init) | Init supervises each shell with one initial attempt and three automatic replacements per boot. [ADR 081](../../decisions.md#081--allow-one-user-requested-shell-retry-in-the-original-terminal) allows manual retries on the grid. |
| [ADR 035](../../decisions.md#035--separate-exit-monitoring-from-desktop-recovery-policy) | Init observes exits of core services. The desktop supervisor decides graphical recovery. |
| [ADR 037](../../decisions.md#037--keep-init-minimal-and-responsive) | Init stays minimal and never waits on a peer's reply. Subsystems own their configuration, dependencies and recovery decisions. |
| [ADR 052](../../decisions.md#052--combine-synchronous-calls-with-waitable-operations) | Keep events that must survive, such as unacknowledged exits, in bounded records at their owner. |
| [ADR 056](../../decisions.md#056--reserve-recovery-capacity-for-each-supervised-role) | Reserve each supervised role's resources so a replacement can always start. |
| [ADR 061](../../decisions.md#061--contain-repeated-view-failures) | Each terminal view has its own retry budget. An exhausted view shows a retry panel. |

## Missing and open

- **Policy still in init.** Init still knows volume bindings and selects boot devices through bounded queries ([ADR 037](../../decisions.md#037--keep-init-minimal-and-responsive)).
- **Drivers.** Block and keyboard drivers are not restarted ([manual 9.12](../../../manual/09-init-and-supervision.md#912-what-is-not-supervised-yet)).
- **Not decided.** General hang detection, and declarative service configuration or dependencies.

## Related topics

[25 · Resource limits and accounting](../e-programs/25-resource-limits-and-accounting.md) · [27 · Graphics stack](../f-user-facing/27-graphics-stack.md) · [36 · Reliability and recovery](36-reliability-and-recovery.md)

## Where to look

- **Source.** [`user/init/`](../../../../user/init/), [`user/compositor/desktop.odin`](../../../../user/compositor/desktop.odin).
- **Tests.** [`tools/test.py`](../../../../tools/test.py), [`tools/test_grid.py`](../../../../tools/test_grid.py).
- **Manual.** [Init and supervision](../../../manual/09-init-and-supervision.md).
