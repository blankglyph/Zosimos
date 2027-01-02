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
| Installed window application | Init | The user, through the desktop | Not restarted. Open it again from the prompt. |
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

<!-- decision-index -->
## Decision coverage

[Code, checks and obligations](../../coverage.md) · Run `python3 tools/decisions.py lookup topic:32` for the full list.

**Live**

- [003 · Separate mechanism from policy](../../decisions.md#003--separate-mechanism-from-policy)
- [006 · Keep recovery observable](../../decisions.md#006--keep-recovery-observable)
- [012 · Separate wait errors from process outcomes](../../decisions.md#012--separate-wait-errors-from-process-outcomes)
- [017 · Supervise the shell in init](../../decisions.md#017--supervise-the-shell-in-init)
- [035 · Separate exit monitoring from desktop recovery policy](../../decisions.md#035--separate-exit-monitoring-from-desktop-recovery-policy)
- [054 · Construct related grants from one authorized session](../../decisions.md#054--construct-related-grants-from-one-authorized-session)
- [056 · Reserve recovery capacity for each supervised role](../../decisions.md#056--reserve-recovery-capacity-for-each-supervised-role)
- [061 · Contain repeated view failures](../../decisions.md#061--contain-repeated-view-failures)
- [063 · Limit process control to authorized commands](../../decisions.md#063--limit-process-control-to-authorized-commands)
- [080 · Allow guest power after confirmed temporary provider retirement](../../decisions.md#080--allow-guest-power-after-confirmed-temporary-provider-retirement)
- [081 · Allow one user-requested shell retry in the original terminal](../../decisions.md#081--allow-one-user-requested-shell-retry-in-the-original-terminal)
- [082 · Retry a stopped desktop through the boot devices](../../decisions.md#082--retry-a-stopped-desktop-through-the-boot-devices)
- [083 · Contain session loss to one terminal](../../decisions.md#083--contain-session-loss-to-one-terminal)

**Partial**

- [020 · Use independent filesystem services](../../decisions.md#020--use-independent-filesystem-services)
- [034 · Run a dedicated input service per graphical session](../../decisions.md#034--run-a-dedicated-input-service-per-graphical-session)
- [037 · Keep init minimal and responsive](../../decisions.md#037--keep-init-minimal-and-responsive)
- [052 · Combine synchronous calls with waitable operations](../../decisions.md#052--combine-synchronous-calls-with-waitable-operations)
- [106 · Present final pixels from the isolated renderer](../../decisions.md#106--present-final-pixels-from-the-isolated-renderer)
- [111 · Close a window independently of its process](../../decisions.md#111--close-a-window-independently-of-its-process)
- [125 · Recover the desktop independently of its layout policy](../../decisions.md#125--recover-the-desktop-independently-of-its-layout-policy)
- [129 · Checkpoint the layout that reached the display](../../decisions.md#129--checkpoint-the-layout-that-reached-the-display)
- [130 · Secure capacity through resource owners](../../decisions.md#130--secure-capacity-through-resource-owners)
- [132 · Select drivers from approved declarations](../../decisions.md#132--select-drivers-from-approved-declarations)
- [138 · Coordinate resets across affected owners](../../decisions.md#138--coordinate-resets-across-affected-owners)
- [142 · Reserve device resources before activation](../../decisions.md#142--reserve-device-resources-before-activation)
- [148 · Separate driver ownership from coordination](../../decisions.md#148--separate-driver-ownership-from-coordination)
- [149 · Stage essential boot drivers before firmware exit](../../decisions.md#149--stage-essential-boot-drivers-before-firmware-exit)
- [154 · Limit device addresses to verified paths](../../decisions.md#154--limit-device-addresses-to-verified-paths)
- [157 · Recover a stalled pointer without replaying input](../../decisions.md#157--recover-a-stalled-pointer-without-replaying-input)
- [158 · Keep a spare pointer available on paired Q35](../../decisions.md#158--keep-a-spare-pointer-available-on-paired-q35)
- [159 · Recover the desktop with a standby keyboard](../../decisions.md#159--recover-the-desktop-with-a-standby-keyboard)
- [160 · Identify standby input by a dedicated Q35 port](../../decisions.md#160--identify-standby-input-by-a-dedicated-q35-port)
- [161 · Let the scene controller collect pending targeting questions](../../decisions.md#161--let-the-scene-controller-collect-pending-targeting-questions)
- [162 · Retire a persistently unresponsive primary keyboard driver](../../decisions.md#162--retire-a-persistently-unresponsive-primary-keyboard-driver)
- [164 · Acknowledge host input interruptions independently](../../decisions.md#164--acknowledge-host-input-interruptions-independently)
- [165 · Warn outside a failed guest display](../../decisions.md#165--warn-outside-a-failed-guest-display)
- [166 · Bound v0.2.0 to one desktop and an installed editor](../../decisions.md#166--bound-v020-to-one-desktop-and-an-installed-editor)
- [168 · Share window records across terminal and application owners](../../decisions.md#168--share-window-records-across-terminal-and-application-owners)
- [170 · Protect complete RGB24 application images and recovery capacity](../../decisions.md#170--protect-complete-rgb24-application-images-and-recovery-capacity)
- [171 · Account for work in hierarchical resource groups](../../decisions.md#171--account-for-work-in-hierarchical-resource-groups)
- [175 · Back committed memory and reclaim idle caches by agreement](../../decisions.md#175--back-committed-memory-and-reclaim-idle-caches-by-agreement)
- [185 · Run the system picker independently of the file manager](../../decisions.md#185--run-the-system-picker-independently-of-the-file-manager)
- [186 · Protect interactive progress during slow operations](../../decisions.md#186--protect-interactive-progress-during-slow-operations)
- [HW-14 · Display server and compositor, recovery, focus, keyboard, input service placement](../../hardware-profiles.md#accepted-choices)

**Design**

- [172 · Guarantee approved minimums and share spare capacity](../../decisions.md#172--guarantee-approved-minimums-and-share-spare-capacity)
- [173 · Share CPU time fairly and bound interactive preference](../../decisions.md#173--share-cpu-time-fairly-and-bound-interactive-preference)
- [176 · Share accelerators fairly and bound interactive preference](../../decisions.md#176--share-accelerators-fairly-and-bound-interactive-preference)
- [177 · Share storage I/O fairly and advance urgent dependencies](../../decisions.md#177--share-storage-io-fairly-and-advance-urgent-dependencies)
- [178 · Reserve timed service and verify end-to-end bounds separately](../../decisions.md#178--reserve-timed-service-and-verify-end-to-end-bounds-separately)
- [179 · Negotiate complete resource configurations for each job](../../decisions.md#179--negotiate-complete-resource-configurations-for-each-job)
- [191 · Admit terminals and applications by available resources](../../decisions.md#191--admit-terminals-and-applications-by-available-resources)

<!-- /decision-index -->
