# 25 · Resource limits and accounting

[Design by topic](../README.md) › [E · Running programs](README.md) · Previous: [24 · Application platform](24-application-platform.md) · Next: [26 · Console, terminal and shell](../f-user-facing/26-console-terminal-and-shell.md)

**Status: Partial.** Recovery and foreground reservations are live. [Application and job accounting](#application-and-job-accounting) and [guarantees](#guarantees-and-spare-capacity) are accepted designs. General quotas remain unimplemented.

## Overview

An OS must stop one program from starving others of CPU time, memory, handles or storage. The usual tools are:

- **Limits.** For example, a maximum number of open files.
- **Quotas.** Per user or per group of processes, such as Linux cgroups.
- **Accounting.** Recording who used what.
- **Policy.** What happens when resources run out, from refusing a request to killing a process.

A subtler need is keeping enough in reserve that recovery itself can still run when everything else is full.

## How it works

**Fixed limits.** The kernel allows 32 tasks, 32 handles per task, 32 readiness methods per service and eight offers per call. It allocates the initial address space eagerly, so insufficient memory for those pages prevents launch. Later operations can still run out of resources. See [current limits](../../../manual/18-roadmap-and-limits.md#184-fixed-limits).

**CPU.** Preemptive round robin gives each ready task a turn. Each task pays for its own code and direct system calls. The [scheduler](../a-kernel-core/05-cpu-scheduling.md) excludes interrupt handling and does not yet combine the usage of an application's workers.

**Reservations for recovery.** Before init starts a supervised role (a shell, view, display, storage provider, input service, desktop or compositor), it reserves that role's task record, a control slot and its frame balance with the kernel. An ordinary launch cannot consume the reservation, even while the role is between instances. This protects capacity for a replacement within the role's restart policy ([ADR 056](../../decisions.md#056--reserve-recovery-capacity-for-each-supervised-role), [recovery capacity](../../../manual/09-init-and-supervision.md#914-recovery-capacity)).

**Reservations for the user.** Each graphical terminal also has one control slot and 31 frames for a bounded foreground command. Only that terminal's execution ticket can use them. Larger commands and the loader for installed programs need ordinary capacity ([ADR 066](../../decisions.md#066--protect-one-foreground-command-per-terminal)).

```mermaid
flowchart TD
    a["Launch request"] --> b{"Who is asking?"}
    b -->|"init, for a supervised role"| r["Use that role's reservation:<br/>task record, control slot, frames"]
    b -->|"a terminal's execution ticket,<br/>and the image fits"| f["Use that terminal's<br/>foreground reservation"]
    b -->|"anyone else"| o{"Free task slot and<br/>frames in the ordinary pool?"}
    o -->|yes| ok["Build the task"]
    o -->|no| no["Refuse with NO_SPACE,<br/>reported apart from a child's failure"]
    r --> ok
    f --> ok
```

**Private memory budgets.** Init alone decides how much private launch memory a role gets. A requested size grants nothing ([ADR 039](../../decisions.md#039--allocate-private-memory-separately-at-launch)).

**Visibility.** Init can read the free-frame count through its `FRAME_STATS` capability.

## Application and job accounting

[ADR 171](../../decisions.md#171--account-for-work-in-hierarchical-resource-groups) assigns work to hierarchical resource groups. On the desktop a simple application gets its own group and one default job. An authorized project group can span several programs, and separate projects can use the same tool without sharing its budget. A game can manage play and a background asset build separately. The build's workers count toward the build and the game's total. Starting more workers cannot give the game a larger claim against another application.

Charge a shared cache once and roll the charge up through its owning group. Application and job reports can describe the same work without duplicating the cost. If the user cancels the build while a reader still holds a buffer, the buffer stays charged until its last use ends. The jobs keep separate access rights. The design preserves [session limits](../../decisions.md#112--share-desktop-capacity-and-protect-essential-operations) and [protected capacity](../../decisions.md#130--secure-capacity-through-resource-owners).

## Guarantees and spare capacity

Ordinary applications use resources on demand in the [intended design](../../decisions.md#172--guarantee-approved-minimums-and-share-spare-capacity). A limit sets the most a job may use. An approved minimum sets what it can rely on for an agreed period. The job can use spare resources up to its limit. A child job's guarantee comes out of its parent group's allocation.

Suppose a game has a 6 GiB memory guarantee and currently uses 2 GiB. Its remaining 4 GiB can serve as disposable cache only if the owner can reclaim those pages in time without the borrower's cooperation. A request to pin them for a device can therefore fail even when the memory appears idle. This example illustrates the rule. No sizes have been selected.

## Memory pressure

Private memory draws automatically on the application's default account. Prefer a supplied buffer or approval for one operation when costs are predictable. A service that chooses allocations independently can receive a bounded share assigned in advance for that work. Count the share against its parent once. Closing it returns unused allowance and stops new spending. Existing charges survive through actual release. Transferring access leaves the payer unchanged. See the [decoder example](../../../manual/04-memory.md#growth-and-memory-pressure). These are design rules. The first memory exercise covers private growth, refusal, return and accounting. Delegation follows later.

Under [ADR 175](../../decisions.md#175--back-committed-memory-and-reclaim-idle-caches-by-agreement), bounded notifications let applications free memory voluntarily. The OS can also reclaim [explicitly discardable idle entries](../a-kernel-core/06-memory-management.md#intended-memory-policy) without waiting for a reply. Keep ordinary committed data intact and approved resident pages in RAM. Count physical storage once and keep it charged until safe retirement, even after cancellation.

When optional growth cannot fit, unwind the request and report the limiting resource. Keep existing work, promised capacity and recovery available. The application can retry with a smaller request. Leave unrelated applications running.

## Accelerator sharing

[ADR 176](../../decisions.md#176--share-accelerators-fairly-and-bound-interactive-preference) applies fair sharing to each contended engine. Account for a job across all its queues, including transfers, device-local storage and competition for shared bandwidth. Protect essential operations and approved commitments. A service can advance an imminent visible response within a bounded allowance. Charge the work to the same job. Keep other jobs progressing.

## Storage I/O

Under [ADR 177](../../decisions.md#177--share-storage-io-fairly-and-advance-urgent-dependencies), bound requests, bytes, buffers and estimated service time across all helpers and volumes sharing a device. A job can spend a bounded part of its share earlier on the [work needed to finish an immediate operation](../c-data/13-storage-stack.md#intended-scheduling-policy). Protect approved commitments even when the application is hidden. Retain charges for outstanding device access after cancellation.

## Time-sensitive work

[ADR 178](../../decisions.md#178--reserve-timed-service-and-verify-end-to-end-bounds-separately) adds service intervals and deadlines to approved resource commitments. Each owner must secure the required capacity before the system accepts the path. For example, a recorder needs enough buffering to survive the longest admitted gap in storage service and enough bandwidth to catch up. Hiding the window leaves the commitment intact. An overrunning effect cannot consume the recorder's allowance.

Only a separately verified complete path can promise a worst-case delay between named endpoints. The prototype provides [best effort](../../../manual/05-tasks-scheduling-interrupts.md#timing-guarantees) only.

## Resource requests and adaptation

Ordinary work uses the defaults. A demanding job can offer a bounded list of acceptable configurations under [ADR 179](../../decisions.md#179--negotiate-complete-resource-configurations-for-each-job). For example, a game might require protected audio with either a 6 GiB or a 3 GiB texture set. A preview may indicate that both fit. If an export grows before activation and only 4 GiB remains available after allowing for the transition, secure the smaller set and the required audio together. These sizes are illustrative.

If neither choice fits, report the limiting resource and preserve the current mode while safe. Return the selected configuration and actual guarantees on success. Automatic changes must stay within the authorized choices. Cancellation releases unused holds. Outstanding work remains charged until it finishes.

## Design decisions

| Record | Choice |
|---|---|
| [ADR 004](../../decisions.md#004--allocate-at-launch-and-take-turns) | Fixed tables: 32 tasks and 32 handles per task. |
| [ADR 039](../../decisions.md#039--allocate-private-memory-separately-at-launch) | Init authorizes each private memory budget. |
| [ADR 049](../../decisions.md#049--charge-system-calls-to-the-calling-task) | Charge CPU time for user code and direct system calls to the caller. |
| [ADR 056](../../decisions.md#056--reserve-recovery-capacity-for-each-supervised-role) | Reserve each supervised role's task, memory and handle needs before launch. Application-wide quotas remain a separate question. |
| [ADR 066](../../decisions.md#066--protect-one-foreground-command-per-terminal) | Protect capacity for one foreground command per terminal. |
| [ADR 171](../../decisions.md#171--account-for-work-in-hierarchical-resource-groups) | Group jobs by application by default. Support authorized groups across applications. |
| [ADR 172](../../decisions.md#172--guarantee-approved-minimums-and-share-spare-capacity) | Protect approved minimums and share spare capacity within limits. |
| [ADR 175](../../decisions.md#175--back-committed-memory-and-reclaim-idle-caches-by-agreement) | Allow growth within commitments and limits. Reclaim only safe storage under pressure. |
| [ADR 176](../../decisions.md#176--share-accelerators-fairly-and-bound-interactive-preference) | Bound accelerator interference and charge earlier execution against the usual share. |
| [ADR 177](../../decisions.md#177--share-storage-io-fairly-and-advance-urgent-dependencies) | Bound storage queues and advance verified dependencies within the job's share. |
| [ADR 178](../../decisions.md#178--reserve-timed-service-and-verify-end-to-end-bounds-separately) | Protect specific stages and contain overruns. Reserve hard timing claims for qualified paths. |
| [ADR 179](../../decisions.md#179--negotiate-complete-resource-configurations-for-each-job) | Secure one acceptable configuration in full before changing modes. |
| [HW-08](../../hardware-profiles.md#accepted-choices) | Budget graphics dynamically and preserve memory for critical services. |

## Missing and open

- **Enforcement.** The hierarchy is unimplemented. Job authorization and attribution across shared services remain open. There are [no general application, user or storage quotas](../../../manual/15-security-model.md#155-known-gaps).
- **Allocation.** Application negotiation is unimplemented. Interface details, numeric limits and proofs of timely return for each resource remain open.
- **Memory pressure.** The prototype can refuse a request. Notifications, cache reclamation and residency guarantees remain unimplemented. Thresholds and reclamation order remain open.
- **Accelerators.** Service accounting, admission bounds and enforcement remain unimplemented on all profiles.
- **Storage.** Queue limits, cross-provider accounting and device-specific stream bounds remain open.
- **Timing.** Recurring reservations, admission tests and end-to-end qualification remain unimplemented.
- **Exhaustion tests.** Recovery under full exhaustion still needs integrated tests ([known issues](../../../manual/18-roadmap-and-limits.md#183-known-issues)).

## Related topics

[4 · Processes and threads](../a-kernel-core/04-processes-and-threads.md) · [6 · Memory management](../a-kernel-core/06-memory-management.md) · [32 · Service management](../g-lifecycle/32-service-management.md) · [36 · Reliability and recovery](../g-lifecycle/36-reliability-and-recovery.md)

## Where to look

- **Source.** [`kernel/reservation.odin`](../../../../kernel/reservation.odin), [`user/init/main.odin`](../../../../user/init/main.odin).
- **Tests.** [`kernel/reservation_test.odin`](../../../../kernel/reservation_test.odin), [`tools/test_grid.py`](../../../../tools/test_grid.py).
- **Manual.** [Recovery capacity](../../../manual/09-init-and-supervision.md#914-recovery-capacity), [Fixed limits](../../../manual/18-roadmap-and-limits.md#184-fixed-limits).

<!-- decision-index -->
## Decision coverage

[Code, checks and obligations](../../coverage.md) · Run `python3 tools/decisions.py lookup topic:25` for the full list.

**Live**

- [039 · Allocate private memory separately at launch](../../decisions.md#039--allocate-private-memory-separately-at-launch)
- [049 · Charge system calls to the calling task](../../decisions.md#049--charge-system-calls-to-the-calling-task)
- [056 · Reserve recovery capacity for each supervised role](../../decisions.md#056--reserve-recovery-capacity-for-each-supervised-role)
- [061 · Contain repeated view failures](../../decisions.md#061--contain-repeated-view-failures)
- [066 · Protect one foreground command per terminal](../../decisions.md#066--protect-one-foreground-command-per-terminal)
- [086 · Bound each output to one pending presentation](../../decisions.md#086--bound-each-output-to-one-pending-presentation)

**Partial**

- [004 · Allocate at launch and take turns](../../decisions.md#004--allocate-at-launch-and-take-turns)
- [022 · Store extents inline and grow into a tree](../../decisions.md#022--store-extents-inline-and-grow-into-a-tree)
- [041 · Keep controls responsive when input queues fill](../../decisions.md#041--keep-controls-responsive-when-input-queues-fill)
- [042 · Let recipients read input when ready](../../decisions.md#042--let-recipients-read-input-when-ready)
- [084 · Use protected memory objects and bounded copies](../../decisions.md#084--use-protected-memory-objects-and-bounded-copies)
- [107 · Budget protected window buffers on demand](../../decisions.md#107--budget-protected-window-buffers-on-demand)
- [109 · Bound protected allocation and recovery work](../../decisions.md#109--bound-protected-allocation-and-recovery-work)
- [112 · Share desktop capacity and protect essential operations](../../decisions.md#112--share-desktop-capacity-and-protect-essential-operations)
- [130 · Secure capacity through resource owners](../../decisions.md#130--secure-capacity-through-resource-owners)
- [142 · Reserve device resources before activation](../../decisions.md#142--reserve-device-resources-before-activation)
- [149 · Stage essential boot drivers before firmware exit](../../decisions.md#149--stage-essential-boot-drivers-before-firmware-exit)
- [150 · Separate kernel virtual addresses from boot placement](../../decisions.md#150--separate-kernel-virtual-addresses-from-boot-placement)
- [151 · Check physical ranges and live claims together](../../decisions.md#151--check-physical-ranges-and-live-claims-together)
- [152 · Size frame stacks by admitted memory](../../decisions.md#152--size-frame-stacks-by-admitted-memory)
- [153 · Map managed RAM through a sparse supervisor region](../../decisions.md#153--map-managed-ram-through-a-sparse-supervisor-region)
- [154 · Limit device addresses to verified paths](../../decisions.md#154--limit-device-addresses-to-verified-paths)
- [155 · Preserve independent evidence for each regression case](../../decisions.md#155--preserve-independent-evidence-for-each-regression-case)
- [157 · Recover a stalled pointer without replaying input](../../decisions.md#157--recover-a-stalled-pointer-without-replaying-input)
- [158 · Keep a spare pointer available on paired Q35](../../decisions.md#158--keep-a-spare-pointer-available-on-paired-q35)
- [159 · Recover the desktop with a standby keyboard](../../decisions.md#159--recover-the-desktop-with-a-standby-keyboard)
- [161 · Let the scene controller collect pending targeting questions](../../decisions.md#161--let-the-scene-controller-collect-pending-targeting-questions)
- [162 · Retire a persistently unresponsive primary keyboard driver](../../decisions.md#162--retire-a-persistently-unresponsive-primary-keyboard-driver)
- [165 · Warn outside a failed guest display](../../decisions.md#165--warn-outside-a-failed-guest-display)
- [166 · Bound v0.2.0 to one desktop and an installed editor](../../decisions.md#166--bound-v020-to-one-desktop-and-an-installed-editor)
- [168 · Share window records across terminal and application owners](../../decisions.md#168--share-window-records-across-terminal-and-application-owners)
- [169 · Keep one exact native ABI and version application interfaces separately](../../decisions.md#169--keep-one-exact-native-abi-and-version-application-interfaces-separately)
- [170 · Protect complete RGB24 application images and recovery capacity](../../decisions.md#170--protect-complete-rgb24-application-images-and-recovery-capacity)
- [171 · Account for work in hierarchical resource groups](../../decisions.md#171--account-for-work-in-hierarchical-resource-groups)
- [175 · Back committed memory and reclaim idle caches by agreement](../../decisions.md#175--back-committed-memory-and-reclaim-idle-caches-by-agreement)
- [180 · Use an immediate-mode API with selectively retained state](../../decisions.md#180--use-an-immediate-mode-api-with-selectively-retained-state)
- [181 · Select a replacement before resolving unsaved work](../../decisions.md#181--select-a-replacement-before-resolving-unsaved-work)
- [182 · Restore the previous application build offline](../../decisions.md#182--restore-the-previous-application-build-offline)
- [184 · Combine exact filename entry with optional browsing](../../decisions.md#184--combine-exact-filename-entry-with-optional-browsing)
- [185 · Run the system picker independently of the file manager](../../decisions.md#185--run-the-system-picker-independently-of-the-file-manager)
- [186 · Protect interactive progress during slow operations](../../decisions.md#186--protect-interactive-progress-during-slow-operations)
- [HW-08 · Minimum memory](../../hardware-profiles.md#accepted-choices)
- [HW-09 · Minimum storage](../../hardware-profiles.md#accepted-choices)
- [HW-10 · Graphics, resolution, memory](../../hardware-profiles.md#accepted-choices)
- [HW-14 · Display server and compositor, recovery, focus, keyboard, input service placement](../../hardware-profiles.md#accepted-choices)

**Design**

- [167 · Use a custom Odin compiler for applications only](../../decisions.md#167--use-a-custom-odin-compiler-for-applications-only)
- [172 · Guarantee approved minimums and share spare capacity](../../decisions.md#172--guarantee-approved-minimums-and-share-spare-capacity)
- [173 · Share CPU time fairly and bound interactive preference](../../decisions.md#173--share-cpu-time-fairly-and-bound-interactive-preference)
- [174 · Balance work automatically with soft CPU affinity](../../decisions.md#174--balance-work-automatically-with-soft-cpu-affinity)
- [176 · Share accelerators fairly and bound interactive preference](../../decisions.md#176--share-accelerators-fairly-and-bound-interactive-preference)
- [177 · Share storage I/O fairly and advance urgent dependencies](../../decisions.md#177--share-storage-io-fairly-and-advance-urgent-dependencies)
- [178 · Reserve timed service and verify end-to-end bounds separately](../../decisions.md#178--reserve-timed-service-and-verify-end-to-end-bounds-separately)
- [179 · Negotiate complete resource configurations for each job](../../decisions.md#179--negotiate-complete-resource-configurations-for-each-job)
- [187 · Recover recording segments independently of the selected edit](../../decisions.md#187--recover-recording-segments-independently-of-the-selected-edit)
- [188 · Pursue atomic incremental file revisions](../../decisions.md#188--pursue-atomic-incremental-file-revisions)
- [189 · Compose capabilities per application action](../../decisions.md#189--compose-capabilities-per-application-action)
- [191 · Admit terminals and applications by available resources](../../decisions.md#191--admit-terminals-and-applications-by-available-resources)
- [HW-07 · Unified memory · Design objective](../../hardware-profiles.md#accepted-choices)
- [HW-15 · Hardware acceleration](../../hardware-profiles.md#accepted-choices)

**Tentative**

- [136 · Share audio devices while protecting active streams](../../decisions.md#136--share-audio-devices-while-protecting-active-streams)
- [143 · Protect time-sensitive audio with bounded CPU reservations](../../decisions.md#143--protect-time-sensitive-audio-with-bounded-cpu-reservations)

<!-- /decision-index -->
