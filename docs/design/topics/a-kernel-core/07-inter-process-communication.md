# 7 · Inter-process communication

[Design by topic](../README.md) › [A · Kernel core](README.md) · Previous: [6 · Memory management](06-memory-management.md) · Next: [8 · Synchronization and concurrency](08-synchronization-and-concurrency.md)

**Status: Implemented** for synchronous calls and readiness. Asynchronous submission supports up to two guarded requests to independent servers.

## Overview

Inter-process communication (IPC) is how separate processes exchange requests and data. Common forms are messages, pipes, shared memory and signals. In a microkernel, IPC carries almost everything: opening a file, drawing a window or reading a key is a message to another process. Its speed, safety and failure behavior shape the whole system.

## How it works

**Endpoints.** An endpoint capability names one target task, one 64-bit *method* and one *reply contract* (a value or exactly one handle). Holding the endpoint is the authority. The method number is not secret and grants nothing by itself. The kernel checks that the method matches but never interprets it. Services define what each method means ([manual 6.3](../../../manual/06-capabilities-and-ipc.md#63-endpoints-methods-and-reply-contracts)).

**A synchronous call.**

1. The server waits in RECEIVE.
2. The client calls CALL with a message of up to 512 bytes and up to eight offered endpoints. The kernel checks the endpoint, method, length and offers. For a handle contract, it also reserves a free slot in the caller's table so the reply is sure to fit.
3. The kernel copies the message into the server's buffer page and wakes it. The client blocks.
4. The server may accept offered endpoints one by one, then calls REPLY with a status or one handle to move.
5. The kernel copies the reply back and wakes the client.

```mermaid
sequenceDiagram
    participant C as Client
    participant K as Kernel
    participant S as Server
    S->>K: RECEIVE
    Note over S: waiting for a call
    C->>K: CALL endpoint, message, offers
    K->>K: check handle, method, length and offers<br/>reserve a reply slot for a handle contract
    K->>S: copy the message, report the offer count
    Note over C: blocked
    opt endpoints were offered
        S->>K: ACCEPT_ENDPOINT for each one it wants
    end
    alt server replies
        S->>K: REPLY with a status or one handle
        K-->>C: copy the reply, wake with the result
    else server dies first
        K-->>C: wake with CLOSED
    end
```

**Failure.** If the server dies, every caller blocked on it or queued for it wakes with CLOSED. If the client dies after its call was accepted, the server's REPLY returns ABANDONED. There is no call timeout, so a server that never replies stalls its callers. That is why services avoid blocking on behalf of a client ([manual 6.4](../../../manual/06-capabilities-and-ipc.md#64-synchronous-calls)).

**Readiness instead of blocking.** A service that owns queued data publishes level-triggered readiness per method, and clients read only when ready. An empty read returns WOULD_BLOCK at once. WAIT_ANY watches up to 32 handles together and reports, in one observation, which are ready, which endpoints closed and whether an absolute deadline expired ([readiness and waiting](../../../manual/06-capabilities-and-ipc.md#69-readiness-and-waiting)).

```mermaid
sequenceDiagram
    participant R as Reader
    participant K as Kernel
    participant P as Producer service
    R->>P: READ
    P-->>R: WOULD_BLOCK, nothing queued
    R->>K: WAIT_ANY on the read endpoint, with a deadline
    Note over R: blocked, while the producer stays free for other clients
    P->>K: SET_READY for the read method
    K-->>R: wake: endpoint ready
    R->>P: READ
    P-->>R: queued data
```

**Choosing a mechanism.** [ADR 052](../../decisions.md#052--combine-synchronous-calls-with-waitable-operations) picks the mechanism by who owns the work and who must keep making progress if the peer stops responding:

```mermaid
flowchart TD
    Q{"Who owns the work?"}
    Q -->|"caller wants a short result<br/>and can safely wait"| C["Synchronous CALL,<br/>RECEIVE and REPLY"]
    Q -->|"producer owns changing state<br/>or queued data"| R["Publish readiness.<br/>The recipient reads when ready."]
    Q -->|"caller starts slow work<br/>and must stay responsive"| W["Waitable request:<br/>submit, keep working,<br/>collect the completion"]
    Q -->|"bulk transfer"| B["Specialized transport,<br/>only with a measured need"]
```

**Ordering and deadlock.** A server accepts the oldest eligible call across all its methods. The kernel refuses, with DEADLOCK, the operation that would close a circular chain of calls or child waits.

**Delegation and revocation.** Copying an endpoint creates a child linked to its source. A grantor can revoke descendants of one retained copy without disturbing other branches. A revoked endpoint becomes a tombstone that keeps its slot until local close ([ancestry and revocation](../../../manual/06-capabilities-and-ipc.md#67-ancestry-and-revocation)). Here a [command delegates output to a helper](../../../guides/capabilities.md#give-a-child-access).

```mermaid
flowchart TD
    root["Terminal WRITE root,<br/>kept by init for this shell slot"]
    sh["Shell's output grant"]
    branch["Copy the shell retains for one command"]
    c["Command's copy"]
    h["Helper's copy"]
    root --> sh
    sh --> branch
    branch --> c
    c --> h
    branch -.->|"shell revokes descendants"| x["Even if the command has exited,<br/>the helper loses output.<br/>The shell can still print."]
```

**Waitable requests.** For slow work, a task can submit guarded requests to two independent servers, keep handling other events and collect either completion first. Before acceptance the request can be withdrawn. After acceptance the outcome may be unknown, and callers must treat it that way ([waitable operations](../../../manual/06-capabilities-and-ipc.md#614-waitable-operations)).

## Design decisions

| Record | Choice |
|---|---|
| [ADR 005](../../decisions.md#005--give-applications-narrow-handles) | Synchronous CALL, RECEIVE and REPLY on task-local handles. Bounded copies and one outstanding reply. No global lookup, call timeout or priority donation. |
| [ADR 007](../../decisions.md#007--keep-service-methods-in-user-space) | The kernel compares methods and reply contracts. A handle-returning call reserves its slot before delivery. |
| [ADR 009](../../decisions.md#009--wait-for-readiness-outside-a-call), [ADR 050](../../decisions.md#050--report-each-closed-endpoint-in-a-wait), [ADR 051](../../decisions.md#051--return-wait-results-in-the-private-buffer-page) | Level-triggered readiness. WAIT_ANY reports ready handles, each closed endpoint and deadline expiry together, in the private buffer page. |
| [ADR 010](../../decisions.md#010--copy-request-endpoints-and-move-reply-handles), [ADR 011](../../decisions.md#011--name-startup-grants-and-report-io-progress) | Offered endpoints are copied on explicit acceptance. Replies move. Startup grants have names. |
| [ADR 013](../../decisions.md#013--track-endpoint-ancestry-and-handle-generations) | Endpoint ancestry allows selective revocation. Generations distinguish slot occupants. |
| [ADR 052](../../decisions.md#052--combine-synchronous-calls-with-waitable-operations) | Pick the mechanism by who owns the work: calls for short requests, readiness for producer-owned state, waitable submission for slow work. A task may have two requests outstanding, to different servers. Bulk transport needs a demonstrated workload. |
| [ADR 054](../../decisions.md#054--construct-related-grants-from-one-authorized-session) | One trusted issuer constructs a set of related grants. |
| [ADR 057](../../decisions.md#057--accept-the-oldest-eligible-call-first), [ADR 058](../../decisions.md#058--reject-the-operation-that-would-close-a-circular-wait) | Accept the oldest eligible call. Refuse the operation that would close a circular wait. |
| [ADR 064](../../decisions.md#064--control-foreground-work-from-preparation-through-completion), [ADR 070](../../decisions.md#070--move-documents-atomically-within-a-volume) | A submitted request can be withdrawn before the server accepts it. ACCEPT_LOCAL authenticates an offer without creating a handle. |

## Missing and open

- **Asynchronous submission.** Every task has capacity for two submissions to different servers, subject to local handle space. Further expansion needs a concrete use ([ADR 052](../../decisions.md#052--combine-synchronous-calls-with-waitable-operations)).
- **Bulk transfer.** Every message is copied. The paired grid lends [protected images](../../decisions.md#088--transfer-window-damage-in-bulk) read-only, but there is no general bulk transport.
- **Not decided.** Call timeouts and priority donation.
- **By design.** No global service registry. Programs reach services only through grants.

## Related topics

[1 · Kernel architecture](01-kernel-architecture.md) · [5 · CPU scheduling](05-cpu-scheduling.md) · [17 · Access control](../d-security/17-access-control.md)

## Where to look

- **Source.** [`kernel/events.odin`](../../../../kernel/events.odin), [`kernel/capability.odin`](../../../../kernel/capability.odin), [`kernel/request.odin`](../../../../kernel/request.odin), runtime in [`shared/native/`](../../../../shared/native/).
- **Tests.** [`kernel/ipc_test.odin`](../../../../kernel/ipc_test.odin), [`kernel/deadlock_test.odin`](../../../../kernel/deadlock_test.odin), [`user/exercise/`](../../../../user/exercise/).
- **Manual.** [Capabilities and IPC](../../../manual/06-capabilities-and-ipc.md), [System call reference](../../../manual/07-system-call-reference.md), [Native ABI](../../../code/abi.md).

<!-- decision-index -->
## Decision coverage

[Code, checks and obligations](../../coverage.md) · Run `python3 tools/decisions.py lookup topic:7` for the full list.

**Live**

- [005 · Give applications narrow handles](../../decisions.md#005--give-applications-narrow-handles)
- [007 · Keep service methods in user space](../../decisions.md#007--keep-service-methods-in-user-space)
- [009 · Wait for readiness outside a call](../../decisions.md#009--wait-for-readiness-outside-a-call)
- [010 · Copy request endpoints and move reply handles](../../decisions.md#010--copy-request-endpoints-and-move-reply-handles)
- [011 · Name startup grants and report I/O progress](../../decisions.md#011--name-startup-grants-and-report-io-progress)
- [012 · Separate wait errors from process outcomes](../../decisions.md#012--separate-wait-errors-from-process-outcomes)
- [013 · Track endpoint ancestry and handle generations](../../decisions.md#013--track-endpoint-ancestry-and-handle-generations)
- [045 · Wait for events until an absolute deadline](../../decisions.md#045--wait-for-events-until-an-absolute-deadline)
- [048 · Preserve the CPU allowance across blocking](../../decisions.md#048--preserve-the-cpu-allowance-across-blocking)
- [050 · Report each closed endpoint in a wait](../../decisions.md#050--report-each-closed-endpoint-in-a-wait)
- [051 · Return wait results in the private buffer page](../../decisions.md#051--return-wait-results-in-the-private-buffer-page)
- [053 · Bound direct handoffs during synchronous calls](../../decisions.md#053--bound-direct-handoffs-during-synchronous-calls)
- [054 · Construct related grants from one authorized session](../../decisions.md#054--construct-related-grants-from-one-authorized-session)
- [055 · Let providers group scoped grants for revocation](../../decisions.md#055--let-providers-group-scoped-grants-for-revocation)
- [057 · Accept the oldest eligible call first](../../decisions.md#057--accept-the-oldest-eligible-call-first)
- [058 · Reject the operation that would close a circular wait](../../decisions.md#058--reject-the-operation-that-would-close-a-circular-wait)
- [062 · Scope terminal output to the command](../../decisions.md#062--scope-terminal-output-to-the-command)
- [064 · Control foreground work from preparation through completion](../../decisions.md#064--control-foreground-work-from-preparation-through-completion)
- [070 · Move documents atomically within a volume](../../decisions.md#070--move-documents-atomically-within-a-volume)
- [088 · Transfer window damage in bulk](../../decisions.md#088--transfer-window-damage-in-bulk)
- [090 · Keep output staging and commit asynchronous](../../decisions.md#090--keep-output-staging-and-commit-asynchronous)
- [183 · Keep the terminal editor open on Save](../../decisions.md#183--keep-the-terminal-editor-open-on-save)

**Partial**

- [042 · Let recipients read input when ready](../../decisions.md#042--let-recipients-read-input-when-ready)
- [043 · Publish input status separately from queued keys](../../decisions.md#043--publish-input-status-separately-from-queued-keys)
- [052 · Combine synchronous calls with waitable operations](../../decisions.md#052--combine-synchronous-calls-with-waitable-operations)
- [084 · Use protected memory objects and bounded copies](../../decisions.md#084--use-protected-memory-objects-and-bounded-copies)
- [110 · Grant the renderer independent read access to surfaces](../../decisions.md#110--grant-the-renderer-independent-read-access-to-surfaces)
- [112 · Share desktop capacity and protect essential operations](../../decisions.md#112--share-desktop-capacity-and-protect-essential-operations)
- [130 · Secure capacity through resource owners](../../decisions.md#130--secure-capacity-through-resource-owners)
- [153 · Map managed RAM through a sparse supervisor region](../../decisions.md#153--map-managed-ram-through-a-sparse-supervisor-region)
- [157 · Recover a stalled pointer without replaying input](../../decisions.md#157--recover-a-stalled-pointer-without-replaying-input)
- [161 · Let the scene controller collect pending targeting questions](../../decisions.md#161--let-the-scene-controller-collect-pending-targeting-questions)
- [162 · Retire a persistently unresponsive primary keyboard driver](../../decisions.md#162--retire-a-persistently-unresponsive-primary-keyboard-driver)
- [164 · Acknowledge host input interruptions independently](../../decisions.md#164--acknowledge-host-input-interruptions-independently)
- [166 · Bound v0.2.0 to one desktop and an installed editor](../../decisions.md#166--bound-v020-to-one-desktop-and-an-installed-editor)
- [168 · Share window records across terminal and application owners](../../decisions.md#168--share-window-records-across-terminal-and-application-owners)
- [169 · Keep one exact native ABI and version application interfaces separately](../../decisions.md#169--keep-one-exact-native-abi-and-version-application-interfaces-separately)
- [170 · Protect complete RGB24 application images and recovery capacity](../../decisions.md#170--protect-complete-rgb24-application-images-and-recovery-capacity)
- [171 · Account for work in hierarchical resource groups](../../decisions.md#171--account-for-work-in-hierarchical-resource-groups)
- [175 · Back committed memory and reclaim idle caches by agreement](../../decisions.md#175--back-committed-memory-and-reclaim-idle-caches-by-agreement)
- [181 · Select a replacement before resolving unsaved work](../../decisions.md#181--select-a-replacement-before-resolving-unsaved-work)
- [184 · Combine exact filename entry with optional browsing](../../decisions.md#184--combine-exact-filename-entry-with-optional-browsing)
- [185 · Run the system picker independently of the file manager](../../decisions.md#185--run-the-system-picker-independently-of-the-file-manager)
- [186 · Protect interactive progress during slow operations](../../decisions.md#186--protect-interactive-progress-during-slow-operations)

**Design**

- [172 · Guarantee approved minimums and share spare capacity](../../decisions.md#172--guarantee-approved-minimums-and-share-spare-capacity)
- [173 · Share CPU time fairly and bound interactive preference](../../decisions.md#173--share-cpu-time-fairly-and-bound-interactive-preference)
- [174 · Balance work automatically with soft CPU affinity](../../decisions.md#174--balance-work-automatically-with-soft-cpu-affinity)
- [176 · Share accelerators fairly and bound interactive preference](../../decisions.md#176--share-accelerators-fairly-and-bound-interactive-preference)
- [177 · Share storage I/O fairly and advance urgent dependencies](../../decisions.md#177--share-storage-io-fairly-and-advance-urgent-dependencies)
- [178 · Reserve timed service and verify end-to-end bounds separately](../../decisions.md#178--reserve-timed-service-and-verify-end-to-end-bounds-separately)
- [179 · Negotiate complete resource configurations for each job](../../decisions.md#179--negotiate-complete-resource-configurations-for-each-job)
- [189 · Compose capabilities per application action](../../decisions.md#189--compose-capabilities-per-application-action)
- [191 · Admit terminals and applications by available resources](../../decisions.md#191--admit-terminals-and-applications-by-available-resources)

**Tentative**

- [144 · Use one audio buffer lifecycle across transports](../../decisions.md#144--use-one-audio-buffer-lifecycle-across-transports)

<!-- /decision-index -->
