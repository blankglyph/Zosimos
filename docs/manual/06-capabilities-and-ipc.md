# 6 · Capabilities and IPC

A **capability** is a protected reference to a resource together with permission to perform particular operations on it. A running program (a *task*) can use the capabilities it holds. The kernel keeps the actual entries in a private table for each task. A program can ask the kernel to use or copy an entry, but cannot construct one by writing bytes in its own memory.

For example, when you run `echo hello` the shell gives the new task a **grant** for output. The program looks up that grant by its startup label, `os.output`. The resulting **handle** lets it ask the kernel to deliver a `WRITE` message to a specific service. That kind of capability is an **endpoint**. Sending requests and receiving replies across task boundaries is called **inter-process communication** (IPC).

The permission follows the grant. A launcher can direct the same executable to the console, a private output collector or no output at all. Even when the program knows the number for `READ`, it cannot use a `WRITE` grant to receive a keystroke. This is [why input and output are separate](../design/decisions.md#005--give-applications-narrow-handles).

**Where to start**

- [Use capabilities in the shell and write a reader in Odin](../guides/capabilities.md).
- [Find a startup grant](#611-startup-grants-and-names), [call a service](#63-endpoints-methods-and-reply-contracts) or [wait for work](#69-readiness-and-waiting).
- [Give access to another task](#66-passing-capabilities), [withdraw it](#67-ancestry-and-revocation) or [detect the last release](#610-release-watches).
- Look up the [system calls](07-system-call-reference.md) or inspect the kernel's [capability operations](../../kernel/capability.odin), [IPC checks](../../kernel/syscall.odin) and [event handling](../../kernel/events.odin).

## 6.1 Handles

Use the whole handle returned by the runtime. A handle is local to one task. Copying the integer into another variable gives you two ways to refer to the same entry. Closing it through either variable invalidates both. Use `rt.duplicate` on a live endpoint if you need a separately closable copy.

Each table has 32 slots. The low five bits of a handle select a **slot**. The next 58 bits encode a **generation**, a counter that distinguishes successive occupants.

```text
handle = generation × 32 + slot          slot = handle mod 32
```

For example, handle 103 means slot 7 at generation 3. After a local close, the next occupant of slot 7 would have handle 135. A call with 103 now fails with DENIED even if the new entry also points to a `WRITE` method.

The [kernel lookup](../../kernel/syscall.odin) checks the caller's table, a nonzero slot, a positive signed word and the current generation. A slot reserved for a waitable reply is inaccessible until collection. The operation then checks the kind and rights of the entry it finds. Clearing a slot by closing, consuming, moving or converting a handle advances its generation. After the last representable generation (`max(int) / 32`), the kernel retires the slot. [Revocation](#67-ancestry-and-revocation) leaves the generation unchanged until local close.

### Slot assignments

| Slot | Meaning |
|---|---|
| 0 | Never valid. |
| 1 (`abi.SELF`) | The task's own receive capability, installed at START. Cannot be closed or transferred. |
| 2–4 in init | `FACTORY`, `PORT` and `FRAME_STATS`, installed at boot. |
| 2–31 | Startup grants and later acquisitions. Ordinary allocation takes the lowest eligible free slot, skipping reservations and retired slots. |

## 6.2 Capability kinds

**What operation does the task need?** A parent can collect a child's exit status with a Wait handle. Normally, a supervisor needs a separate Task_Access grant to stop that child. Init can retain a stop right for its supervised graphical shells. A numeric process ID alone cannot authorize either operation.

| Kind | Created by | Allows |
|---|---|---|
| **Receive** | START (slot 1) | RECEIVE calls on yourself, MINT_ENDPOINT, REVOKE and SET_READY for your own methods, watching for pending calls. |
| **Endpoint** | [Creation or copying](#65-creating-endpoints), reply transfer | CALL or SUBMIT to one method of one task. Offer, duplicate, use as a guard, revoke descendants, watch for release or inspect with ENDPOINT_INFO. |
| **Control** | CREATE or CREATE_RESERVED | Build a child, issue task access before START, derive endpoints to a live child or convert control of a started nonessential child to a Wait. Cannot be transferred. |
| **Task_Access** | TASK_ACCESS before START | Inspect or terminate one started nonessential task according to the granted bits. Cannot be copied or moved. Expires on exit or abort. |
| **Request** | SUBMIT | Local to one task. Watch with WAIT_ANY, consume with COLLECT or discard with CLOSE. |
| **Wait** | MAKE_WAIT | Collect one child's completion once with WAIT. Observable with WAIT_ANY. Transferable only as a reply. Init’s [private shell control](07-system-call-reference.md#private-build-extensions) retains a stop right in the same slot. |
| **Factory** | Boot (init) | Create tasks, manage launch reservations and authorize supported guest power operations. |
| **Delegate_Port** | Boot (init) | Grant a child COM1 port access or the COM1 interrupt. |
| **Port** | GRANT from Delegate_Port | IN and OUT on COM1 registers `0x3f8–0x3ff` only. |
| **Interrupt** | GRANT from Delegate_Port, method 4 | Observe the COM1 interrupt with WAIT_ANY and rearm it with REARM_SERIAL. |
| **Frame_Stats** | Boot (init), grantable | Read the free-frame count with STATS. |
| **Host_Notice** | Private paired GRANT from Factory | The active owner can wait for and acknowledge [host window notices](07-system-call-reference.md#private-build-extensions) at offset zero. |
| **Device_IRQ** | DEVICE_IRQ by a driver | Observe and clear the owning driver's MSI or MSI-X interrupt. |
| **Closed** | Revocation or loss of the target | A tombstone. The slot records the loss until its holder closes it. |

Every task gets its own Receive at START. The [bootstrap grants](09-init-and-supervision.md#92-inits-starting-authority) give init the means to construct other tasks. Ordinary programs receive external endpoints through startup grants, accepted offers or replies. Some permissions live in other kernel state. For example, accepting a call gives the receiver one implicit right to reply to that caller. It uses no handle slot. The kernel also enforces access through [page mappings](04-memory.md) and [device assignments](10-devices-and-drivers.md#102-device-grants).

## 6.3 Endpoints, methods and reply contracts

An endpoint names exactly one **target task**, one 64-bit **method** and one **reply contract**.

- **CALL checks the method.** The caller puts a method in `message.op`. The kernel requires a live endpoint to another task and an exact match across all 64 bits. Knowing the method number alone grants nothing.
- **Services define meanings.** The kernel never interprets methods. `protocol.WRITE = 2` means "write bytes" only because the console and terminal session implement it that way.
- **The reply contract** is fixed when the endpoint is created. A *value* endpoint returns a status and message bytes. A *handle* endpoint must return exactly one transferred capability on success.
- **Callers can insist on a contract.** For CALL, `expected` can be 0 (either), 1 (`REPLY_VALUE`) or 2 (`REPLY_HANDLE`). A mismatch returns DENIED without contacting the service. The runtime's `rt.try_write` requires a value reply so it can never mistake a transferred handle for a byte count.
- **ENDPOINT_INFO** returns the contract and writes the method into the caller's `message.op` without calling the endpoint. It cannot tell you who runs the service or what rights the service assigned to a session.

### How a service limits what a method can do

One method can represent an entire **session**. Consider a reader opening a note. The [filesystem](../../user/filesystem/main.odin) assigns the session a fresh method and stores the document identity and access mode. The method stays the same for both `Stat` and `Read`. Those actions are fields in the storage message. The [provider checks](../../shared/store/session.odin) which actions the session permits.

| A holder of the read-only note endpoint tries to… | Who decides? |
|---|---|
| Read the current revision | The kernel delivers a matching method. The provider checks the session, revision and range. |
| Begin a replacement with the same method | The provider sees a read-only session and returns DENIED. |
| Send a different session's method number | The kernel rejects the mismatch before delivery. |
| Duplicate the endpoint, then write | The copy reaches the same read-only session. The provider still denies the write. |

To **narrow** access, ask an authorized service for a more restricted binding. For example, a holder of a writable directory can request `fs.open(dir, .Open, "note", write=false)` and give the reader just the result. Duplicating a writable document or changing its startup label would preserve the write right. This separation between [kernel checks](../design/decisions.md#007--keep-service-methods-in-user-space) and [service policy](../design/decisions.md#018--bind-an-object-and-its-rights-to-each-test-session) keeps the kernel independent of storage operations.

## 6.4 Synchronous calls

```mermaid
sequenceDiagram
    participant C as Client
    participant K as Kernel
    participant S as Server
    S->>K: RECEIVE(self)
    Note over S: Receiving
    C->>K: CALL(endpoint, offers, expected)
    K->>K: check endpoint, method, length, offers<br/>reserve reply slot if handle contract
    K->>S: copy message, wake with offer count
    Note over C: Calling
    S->>K: ACCEPT_ENDPOINT (optional, per offer)
    S->>K: REPLY(result, transfer)
    K->>C: copy message back, wake with result or new handle
```

An admitted **CALL** blocks the caller. If the server is waiting in RECEIVE, the kernel delivers the message at once. Otherwise the call queues for that server. A caller with a [submission](#614-waitable-operations) still pending at the same server gets BUSY.

**RECEIVE** accepts one pending call, copies its message into the server's buffer page and returns the number of offered endpoints (0–8). A server must REPLY before it can RECEIVE again (otherwise BUSY). With `RECEIVE_POLL` it returns WOULD_BLOCK when nothing is pending. Poll after WAIT_ANY because a queued call can be revoked between observation and RECEIVE.

**REPLY** sends `result` and the server's current message back.

| Endpoint contract | Success | Failure |
|---|---|---|
| Value | `REPLY(status ≥ 0, 0)`. The caller's CALL returns `status`. | `REPLY(error < 0, 0)` |
| Handle | `REPLY(0, handle)`. The kernel moves the capability into the caller's reserved slot. The caller's CALL returns the new local handle. | `REPLY(error < 0, 0)`. A non-negative result without a handle is rejected with INVALID. |

**Message copy.** The kernel copies the entire 528-byte record in both directions, including unused bytes beyond the declared payload length (0–512). Initialize the whole record before sending. Read only the declared payload. Save any request bytes you still need before a nested call reuses the page. Clear or rebuild the record before replying to avoid exposing data from another client.

**Reserved reply slot.** For a handle-contract call the kernel reserves a free slot in the caller's table **before** delivery, or fails with NO_SPACE. The caller is blocked and single-threaded, so nothing else can take the slot. A service can therefore commit work knowing its reply will fit. Value calls work even with a full table.

**Failures.** If the server dies, all synchronous callers still waiting for it wake with CLOSED. An accepted request may already have taken effect. If the caller dies after delivery, the server's next REPLY returns ABANDONED without moving a handle. CALL has no timeout. A server that never replies can stall a caller indefinitely. [Service design](../design/decisions.md#037--keep-init-minimal-and-responsive) must account for this dependency.

**Ordering.** A server already waiting in RECEIVE accepts the next call immediately. For calls that queue, [ADR 057](../design/decisions.md#057--accept-the-oldest-eligible-call-first) orders valid requests by admission to the receiving task across all its methods. Revoking a queued call removes it. An accepted call keeps its reply. Clients need no extra handle or retry loop to keep their place. A server that stops receiving or replying can still stall them.

**Circular waits.** The kernel rejects the last operation in a [cycle](../code/abi.md#circular-waits). It follows CALL, WAIT and indefinite WAIT_ANY on one child or one or two requests. A pair can progress if either peer has an independent path. A parent serving its child's output should [capture while waiting](../code/abi.md#choosing-output). If WAIT returns DEADLOCK, the wait handle still works. If a callback returns DEADLOCK, the server still owes its original reply. See [ADR 058](../design/decisions.md#058--reject-the-operation-that-would-close-a-circular-wait).

## 6.5 Creating endpoints

To serve a new method, call `rt.mint_endpoint(method)` and give a copy to a client. Pass `reply_cap=true` if success must return a handle. Minting targets **your own task**. You can publish methods for others to call, but minting `WRITE` cannot give you a connection to someone else's terminal. The kernel rejects calls to yourself.

| Operation | Result | Parent link |
|---|---|---|
| `MINT_ENDPOINT(self, method, reply)` | An endpoint to yourself with any method | none (a root) |
| `GRANT(control, slot, source, method)` | Into an empty slot of a building child: an endpoint to the caller (source = Receive) or to a started child the caller controls (source = Control) | none |
| `GRANT_WITH_REPLY_CAP(…)` | The same with a handle contract | none |
| `CONTROL_ENDPOINT(control, method, handle?)` | A local endpoint to a started child | none |
| `DUPLICATE(endpoint)` | A local copy | the source |
| `GRANT_COPY(control, slot, endpoint)` | A copy in an empty slot of a building child | the source |
| `ACCEPT_ENDPOINT(method, expected)` | A local copy of the caller's next offer | the offer |

Holding a child's **control** handle lets you derive an endpoint for *any* method of that child. This is how init wires services together. It is also why control handles never leave the task that created the child, and why init converts the control handle of an ordinary program into a one-use wait handle before handing it to the launcher's caller.

## 6.6 Passing capabilities

Message bytes describe what you want. The kernel separately checks the handles you offer or transfer. The [transfer rules](../design/decisions.md#010--copy-request-endpoints-and-move-reply-handles) determine who keeps each right.

| Goal | Runtime operation | Who holds the capability afterwards? |
|---|---|---|
| Share an endpoint in a call | Offer it, then have the receiver use `rt.accept_endpoint` | Both tasks hold independently closable entries. |
| Prove authority to its issuer | Offer it, then have the receiver use `rt.accept_local` | The sender keeps its entry. The receiver learns the method without acquiring a copy. |
| Hand a result to a client | `rt.try_reply(0, h)` on a handle contract | On success the receiver owns the transferred entry. |
| Give a result and retain a copy | Duplicate the endpoint first, then move the duplicate in the reply | The server retains the original. The client owns a descendant. |

**Offers (copy, client to server).** A CALL may offer up to eight endpoints (`abi.MAX_OFFERS`) by listing full handles at `BUFFER + HANDLES_OFFSET` and passing the count. The kernel checks that each is a live endpoint in the caller's table before queueing the call. RECEIVE reports the count. The server accepts offers **in order**.

- Each ACCEPT_ENDPOINT creates a **copy** in the server's table. The client keeps its original, even if the server dies before replying. A later error reply does not roll back an acceptance.
- A typed acceptance (`method`, `expected`) checks the offered method and contract without invoking it. A mismatch returns DENIED and leaves that offer pending.
- Acceptance rechecks the offer, because a third party may have revoked it since the call. A revoked offer returns CLOSED.
- Offers the server ignores use no receiver slots and disappear when the call completes.

**Accepting a local proof.** With `method, status := rt.accept_local(expected)` the receiver consumes the next live offer only if the endpoint targets itself and the reply kind matches. A foreign endpoint with the same method fails. Success overwrites `message.op`, so preserve the incoming request first. The [filesystem](../design/decisions.md#070--move-documents-atomically-within-a-volume) uses this to authorize a move destination independently of the source. The provider must still check which destination the method represents.

Only endpoints can be offered. Control handles cannot be transferred at all, and wait handles only by reply.

**Reply transfer (move, server to client).** A REPLY can move one endpoint or wait handle into the slot reserved for the caller. A wait handle cannot be moved to the child it watches. Moving an endpoint keeps its descendants attached. A rejected transfer leaves the handle with the server. A malformed reply can be corrected and retried. ABANDONED consumes the reply obligation. In that case `rt.try_reply` leaves cleanup to you and `rt.reply` closes the unsent transfer.

## 6.7 Ancestry and revocation

Every endpoint created by copying (DUPLICATE, GRANT_COPY, ACCEPT_ENDPOINT) records a **parent** pointer to its source, which may be in another task. Together the links form a delegation tree. The service sees which method was called. It cannot tell two branches of that method apart.

Suppose a supervisor wants to let two workers print, then silence just the first. It uses `rt.duplicate(output)` twice and keeps both results, `left` and `right`. Worker A gets a copy of `left` and worker B gets a copy of `right`.

```text
output
├── left  ── worker A ── helper
└── right ── worker B
```

Calling `rt.revoke_descendants(left)` invalidates A's and the helper's copies. The supervisor can still use `left` and B can still print. Revoking descendants of `output` would cut off **both** branches. Closing `left` alone would let A and the helper keep printing. The [lifetime exercise](../../user/exercise/lifetime.odin) tests selective revocation with calls already queued.

- **Close splices.** Closing an endpoint redirects its children to its own parent. If there is no parent, they become independent roots. Init can accept an offer, copy it into a child and close its own copy without breaking the original grantor's control.
- **Exit splices.** A task's exit closes all its capabilities with the same rule.
- **Move redirects.** A reply transfer points the children at the capability's new location.

### Who can invalidate an endpoint?

| Operation | Who may call it | Effect |
|---|---|---|
| `REVOKE(self, method)` | The service, for its own methods | Every endpoint in every task that targets the caller with that method becomes Closed. Queued calls through those slots wake with CLOSED. The method's readiness is cleared. |
| `REVOKE_DESCENDANTS(endpoint)` | Any holder of the endpoint | Every copy derived from this endpoint, at any depth, becomes Closed. The held endpoint itself stays usable. Queued calls through revoked slots wake with CLOSED. |
| Target exit | — | Every endpoint to the dead task becomes Closed. |

A call that the server has already **accepted** survives endpoint revocation. The server still owes a reply. It can even return a newly minted endpoint. The [kernel tracks copies](../design/decisions.md#013--track-endpoint-ancestry-and-handle-generations), so a fresh result has its own ancestry. For example, withdrawing a directory branch leaves independently opened documents usable. A provider can extend withdrawal across separate trees through [scoped sessions](14-storage.md#scoped-access).

If the caller dies after delivery, attempts to accept its remaining offers return CLOSED. Copies the server already accepted follow the usual ancestry rules.

A revoked endpoint becomes a **Closed** tombstone. It keeps its slot until the holder closes it, so a later grant can never silently change what an existing handle calls. CALL and ENDPOINT_INFO return CLOSED. WAIT_ANY reports the closed slot independently.

Revocation scans at most 32 tables of 32 entries. It first discovers the complete subtree, then invalidates it, so allocation stays bounded on one CPU. Larger tables or concurrent mutation would need different algorithms.

## 6.8 Closing handles

Use `rt.close(handle)` when you have finished with a handle. A successful CLOSE clears the slot and advances its generation. The other effects depend on the kind.

| Kind | Effect of closing |
|---|---|
| Endpoint | Children are spliced to its parent. Other copies are unaffected. |
| Closed | Releases the tombstone's slot. |
| Control or Wait | A Building child is destroyed. An Exited child's record is freed. A running child keeps running independently. |
| Task_Access | Release only this grant. The task continues and the grant retains no completion. |
| Request | Discard the result, including any uncollected transfer. Remove queued work or detach from accepted work. Use [COLLECT](#614-waitable-operations) if the outcome matters. |
| Factory, Delegate_Port, Port, Frame_Stats | Drop the local right. |
| Host_Notice | Drop the local handle. The [route owner](../../kernel/host_notice.odin) changes on explicit handoff or task exit. |
| Device_IRQ | Disables the device's interrupt. |
| Interrupt | Masks COM1's IRQ4 and clears the pending flag. |
| Receive, Empty | Not allowed (DENIED). |

## 6.9 Readiness and waiting

An empty console read illustrates why waiting and calling are separate. If the console held the request open until the next keystroke, it could not receive a write. Instead it returns WOULD_BLOCK, **publishes readiness** when data arrives and leaves waiting to the client.

- `SET_READY(self, method, level)` sets or clears a level for one of the caller's own methods. Up to 32 methods can be asserted at once. Levels live on the service, so an endpoint granted later sees the current level.
- `WAIT_ANY(count, time, release_count, mode)` reads the handle list and returns status in RAX. The [24-byte result](../code/abi.md#waitable-events) holds ready slots, closed slots and flags including expiry. Nothing is consumed.

| Watched handle | Ready when |
|---|---|
| Endpoint | Its target has asserted readiness for exactly the endpoint's method. |
| Endpoint as a release watch | No live copy derived from it exists (see [6.10](#610-release-watches)). |
| Receive (own slot 1) | A call is pending. Returns BUSY if the task has accepted a call and not replied. |
| Wait or Control of a started nonessential child | The child has exited, faulted or been stopped and the record is uncollected. WAIT itself requires a Wait handle. |
| Request | A [submission](#614-waitable-operations) has a result to collect. |
| Interrupt | A COM1 interrupt is pending. |
| Host_Notice | The current owner has a pending window notice or link failure. Other holders receive DENIED. |
| Device_IRQ | The device's interrupt is pending. |
| Closed | Sets its closed bit, including on a release watch. |
| Anything else | Returns DENIED. |

The kernel validates the entire set before waiting. An empty list, more than 32 entries, a duplicated slot or an invalid time or mode returns INVALID. A stale or unsuitable handle returns DENIED. Readiness is level-triggered. Another client may take the data before you act. The [runtime's blocking read](../../shared/native/io.odin) uses **try, wait, retry**.

```odin
read_some :: proc "contextless" (input: int, buf: []u8) -> (int, int) {
    for {
        n, rc := rt.try_read(input, buf)
        if rc != abi.WOULD_BLOCK { return n, rc }
        if status := rt.wait_any([]int{input}); status < 0 { return 0, status }
    }
}
```

Choose the [runtime wrapper](../../shared/native/events.odin) according to how you want to handle closure.

- `rt.wait_any` returns a ready mask or a negative status. Any closure produces CLOSED. Use `rt.ready(mask, h)` only with handles from that wait, before reusing slots.
- `events, status := rt.wait_events(handles)` preserves [each closure](../design/decisions.md#050--report-each-closed-endpoint-in-a-wait) alongside readiness. After status zero, test `rt.is_closed(&events, h)` and `rt.is_ready(&events, h)` for the relevant handles. It saves full handles so a later occupant cannot inherit a result.
- `rt.wait_until(handles, due_ns)` uses an [absolute deadline](../design/decisions.md#045--wait-for-events-until-an-absolute-deadline). Check `events.expired` independently. Expiry can coincide with readiness or closure. A wait deadline limits this wait alone.

## 6.10 Release watches

The last `release_count` handles in a WAIT_ANY list are **release watches**. A release watch must be an endpoint the caller holds. It is ready while that endpoint has **no live descendants**, including before it is ever delegated. Because close and exit splice the tree, the kernel only needs to look for direct children.

Release watches let a holder learn that a delegation has ended without any message from the grantee. Local duplicates also count.

- The [filesystem](14-storage.md#144-sessions) mints one endpoint per open session, hands a copy to the client and watches the original. When the client and everyone it shared the session with have closed their copies, the provider discards the session and any reserved disk extent.
- To watch a retained `root` alongside incoming calls, use `events, rc := rt.wait_events([]int{abi.SELF}, released=[]int{root})`. After `rc == 0`, test `rt.is_ready(&events, root)` for release and `rt.is_closed(&events, root)` for loss of the root itself. Finish accepted work before reclaiming its resources.

## 6.11 Startup grants and names

Init puts grants into specific slots of a building child and writes a [name for each grant](../design/decisions.md#011--name-startup-grants-and-report-io-progress) into the startup record. The child finds them by name.

```odin
output := rt.handle(protocol.OUTPUT)   // "os.output"
```

`rt.handle(name)` searches the read-only startup page for the label, then calls `STARTUP_HANDLE(slot)`. The kernel remembers whether the slot still holds its original grant. Looking up a name allocates nothing and says nothing about whether the peer is still alive.

| State of a named endpoint | `rt.handle(name)` | CALL with a saved handle |
|---|---|---|
| Valid label never supplied | NOT_FOUND | No handle was issued. |
| Original grant still live | Original handle | The normal method and contract checks apply. |
| Revoked or target exited | Original handle to a tombstone | CLOSED. Release the slot with `rt.close`. |
| Closed locally or moved away | CLOSED for the rest of this task's life | DENIED, even if the slot now holds a similar endpoint. |

The [launch protocol](09-init-and-supervision.md#95-the-launch-protocol) allows unique labels of 1–31 bytes without NUL. Init reserves `os.`. A caller can select two reserved roles through [dedicated tags](../../shared/protocol/grants.odin). Tag 0 delegates `os.output`. Tag 255 selects `os.document.read.v1`, which requires the [declared document action](../code/abi.md#opening-a-document), output first, exactly two offers and no arguments. Other offers require private labels. Each role still requires an actual offered endpoint.

## 6.12 Example: replacing a terminal view safely

When a view faults on the normal grid, its terminal session can keep running. Three different owners control access to the replacement.

1. **The [desktop supervisor](../../user/compositor/desktop.odin)** observes the exit, clears selection if necessary and collects the view's completion. It revokes its own binding and action methods for that slot. It also revokes descendants of the snapshot grant it holds, preserving its own access to the session. It closes its local paint handle.
2. **The [terminal session](../../user/compositor/terminal_session.odin)** records the failure and tells the desktop whether the window can retry or must display a failure panel.
3. **The [compositor](../../user/compositor/grid_scene.odin)** owns the paint method. It revokes old paint endpoints for the slot before issuing a new one or installing the failure panel. Closing the desktop's copy alone could not enforce this.

On retry, the desktop asks the session to discard any unfinished snapshot transfer and launches a view with snapshot, binding and action grants. The view [fetches its binding](../design/decisions.md#065--keep-window-control-independent-of-renderer-progress) from the desktop, which moves a duplicate of its paint endpoint in the reply. The view redraws from a complete snapshot. [Focus activation](../design/decisions.md#060--activate-input-after-the-selected-frame) requires a matching presentation. A view's permission to paint gives it no authority to read keys.

## 6.13 Design rationale

- **Synchronous calls** use one bounded copy each way and one outstanding reply per server. Pending calls use the callers' task records and private pages. The cost is that a stalled server stalls its callers.
- **No global lookup.** There is no name server in the kernel. A program can reach only what it was given or later received. Discovery is a user-space service (init's launcher and collection resolver today).
- **Copies for requests, moves for replies.** A client never loses authority by offering it, and a server's reply cannot duplicate a unique wait handle.
- **Ancestry and generations** make delegation revocable per branch and make stale handles harmless.
- **Readiness outside calls** lets the owner of a queue keep serving other clients while a consumer waits. Readiness provides no bound on how long the next call will take.

## 6.14 Waitable operations

[ADR 052](../design/decisions.md#052--combine-synchronous-calls-with-waitable-operations) retains direct calls for callers that can safely wait. For producer-owned state, publish readiness and let authorized consumers fetch it. Use retained records for distinct events such as service exits.

[ABI 22](../code/abi.md#waitable-requests) allows up to two outstanding submissions per task to different servers, subject to capacity. Each consumes a separate request handle. Collect each result independently and read its message before collecting another. The [editor](../design/decisions.md#072--keep-the-editor-responsive-during-publication) can wait for a save step and keyboard input together. The [shell](../design/decisions.md#064--control-foreground-work-from-preparation-through-completion) uses a guard endpoint so a stop can interrupt preparation.

**Interactive progress.** A client can use [two records](../../kernel/request.odin) for different servers even when every other task uses both. Keep two handle slots free for a [selected save and frame](../../examples/field/progress.odin) with value replies. A reply that carries a handle requires another slot. [ADR 186](../design/decisions.md#186--protect-interactive-progress-during-slow-operations) requires the runtime to protect essential work from optional traffic. The current example has no competing optional submissions.

1. Prepare the message and call `rt.submit(endpoint, contract, guard)`. Specify the reply kind. The guard is optional. SUBMIT takes no offers. A positive result is a local Request handle. The kernel has saved the message, so the caller may reuse the page.
2. Watch the request with `rt.wait_events` alongside other handles. A timeout leaves the request live. Losing the source endpoint withdraws queued work. Losing a guard can also detach the caller after delivery.
3. Call `result, status := rt.collect(request)`. WOULD_BLOCK leaves the request available. Use `cancel=true` to cancel pending work and learn its disposition. A completed reply wins the race. Successful collection consumes the Request.

| After a successful COLLECT | What the caller knows |
|---|---|
| `.Replied` | The message is available. Check `result.value` for a service error, value or transferred handle. |
| `.Rejected` | The server never accepted this request. |
| `.Unknown` | The server accepted the request and the reply was lost or detached. Check stored state before retrying a mutation. |

## 6.15 Related session grants

[ADR 054](../design/decisions.md#054--construct-related-grants-from-one-authorized-session) assigns one trusted issuer the job of constructing related grants from a single provider and session. The runtime checks the complete set before activation and closes partial copies on failure. The kernel checks each endpoint separately. Matching methods and reply kinds alone cannot establish a common provider.

For example, the terminal needs distinct grants for reading data, observing status and controlling its input target. A full queue can pause reads while status remains observable. The [two-window diagnostic](../../tools/test_grid.py) exercises two routes. The terminal inspects the whole set at startup and uses those methods for reconnection and foreground changes. [Both live terminals](12-terminal-and-input.md#128-recovery) use the same [grant routine](../../shared/native/foreground.odin) during startup and provider replacement. An editor uses the terminal's [foreground grants](12-terminal-and-input.md#changing-the-reader) without managing these provider connections itself.
