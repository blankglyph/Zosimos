# System calls and message delivery

A handle identifies a slot and generation in one task's capability table. The kernel keeps the actual target and authorized operation. A message contains ordinary bytes. For a launch, `reply` separately installs a wait capability in the receiving task and returns its new handle.

## [kernel/syscall.odin](../../kernel/syscall.odin)

### [`syscall`](../../kernel/syscall.odin#L200)

Decodes a user request from a saved `Frame`. The assembly wrapper puts the request number in `RAX` and the four arguments in `RDI`, `RSI`, `RDX` and `RCX`. [Lines 201–203](../../kernel/syscall.odin#L201-L203) call them `a` through `d` and look up `a` as a potential handle. Some operations use it as a plain value instead.

```odin
f := &task.frame
a, b, c, d := f.rdi, f.rsi, f.rdx, f.rcx
cap := lookup(task, a)
```

**[Lines 178–195](../../kernel/syscall.odin#L178-L195)** handle version, exit, messaging, creation, waiting and [capability operations](../../kernel/capability.odin). `SYS_EXIT` never comes back. For calls that block, `trap` records a temporary result and `wake` supplies the final one later.

```odin
switch f.rax {
case abi.SYS_VERSION: return abi.VERSION
case abi.SYS_EXIT: finish(task, abi.Completion{kind=.Exited, exit_code=int(a)})
case abi.SYS_CALL:
	if b > abi.MAX_OFFERS { return abi.INVALID }
	return call(task, a, handle_list(task)[:b], c)
case abi.SYS_STARTUP_HANDLE: return startup_handle(task, a)
case abi.SYS_RECEIVE: return receive(task, cap, b)
case abi.SYS_REPLY: return reply(task, int(a), b)
case abi.SYS_CREATE: return create(task, cap)
case abi.SYS_MAKE_WAIT: return make_wait(task, a)
case abi.SYS_WAIT: return wait_child(task, a)
case abi.SYS_CLOSE: return close_handle(task, a)
case abi.SYS_DUPLICATE: return duplicate(task, resolve(task, a))
case abi.SYS_MINT_ENDPOINT: return mint_endpoint(task, cap, b, c)
case abi.SYS_ACCEPT_ENDPOINT: return accept_endpoint(task, a, b)
case abi.SYS_REVOKE_DESCENDANTS: return revoke_descendants(task, a, tasks[:])
case abi.SYS_REVOKE: return revoke(task, cap, b, tasks[:])
```

**[Lines 196–204](../../kernel/syscall.odin#L196-L204)** require a control handle to a child still in `.Building`. MAP validates the image address and copies a full page from the parent's buffer.

```odin
case abi.SYS_MAP, abi.SYS_GRANT_COPY, abi.SYS_GRANT, abi.SYS_GRANT_WITH_REPLY_CAP, abi.SYS_START, abi.SYS_ABORT:
	if cap.kind != .Control || cap.target.state != .Building { return abi.DENIED }
	child := cap.target
	switch f.rax {
	case abi.SYS_MAP:
		if b >= abi.IMAGE_LIMIT || b < abi.USER_BASE || b%abi.PAGE != 0 { return abi.INVALID }
		if free_count == 0 { return abi.NO_SPACE }
		if !map_page(&child.space, b, c, buffer(task), abi.PAGE) { return abi.INVALID }
		return 0
```

**[GRANT and START](../../kernel/syscall.odin#L259-L266)** operate on the building child. GRANT looks up the source in the parent’s table. START interprets the same buffer as `Startup`, treats nonzero `c` as essential and restricts a nonzero private page count `d` to init.

```odin
case abi.SYS_GRANT, abi.SYS_GRANT_WITH_REPLY_CAP:
	return grant(child, b, lookup(task, c), d, f.rax == abi.SYS_GRANT_WITH_REPLY_CAP)
case abi.SYS_GRANT_COPY:
	return grant_copy(child, b, resolve(task, c))
case abi.SYS_START:
	if d != 0 && task != &tasks[0] { return abi.DENIED }
	start := cast(^abi.Startup)uintptr(buffer(task))
	return prepare(child, b, start, c != 0, d)
```

**[Lines 267–268](../../kernel/syscall.odin#L267-L268)** handle ABORT. The kernel tears down the partial space, clears the task and consumes its handle.

```odin
case abi.SYS_ABORT:
	return close_handle(task, a)
}
```

**[Lines 215–222](../../kernel/syscall.odin#L215-L222)** limit port I/O to a `.Port` capability and offsets 0 through 7 from COM1. OUT uses the low byte of `c`. SLEEP_TICK changes the task state so dispatch skips it until a tick.

```odin
case abi.SYS_IN, abi.SYS_OUT:
	if cap.kind != .Port || b >= 8 { return abi.DENIED }
	if f.rax == abi.SYS_IN { return int(port_in(0x3f8+u16(b))) }
	port_out(0x3f8+u16(b), u8(c))
	return 0
case abi.SYS_SLEEP_TICK:
	task.events.due_ns = tick_deadline(monotonic_ns(), 1)
	task.state = .Sleeping
	return 0
```

**[Lines 252–254](../../kernel/syscall.odin#L252-L254)** dispatch clock reads and route waits and readiness publication to the [event implementation](../../kernel/events.odin). See the [wait contract](abi.md#waitable-events).

```odin
case abi.SYS_WAIT_ANY: return wait_handles(task, a, int(b), c, d, monotonic_ns())
case abi.SYS_MONOTONIC_NS: return monotonic_ns()
case abi.SYS_SET_READY: return set_ready(task, cap, b, c)
```

**[The statistics call](../../kernel/syscall.odin#L255)** returns the number of exhausted turns for selector zero. A separate frame statistics grant permits reading the free-frame count. Other statistics requests give `DENIED` and unknown syscall numbers give `INVALID`.

```odin
case abi.SYS_STATS:
	if a == 0 { return task.preemptions }
	if cap.kind == .Frame_Stats { return free_count }
	return abi.DENIED
}
return abi.INVALID
```

[`handle_at`](../../kernel/syscall.odin#L7) combines the generation with the slot. [`resolve`](../../kernel/syscall.odin#L11) checks both and returns a pointer to the table entry. Deriving an endpoint from this stable address lets the kernel [track copies across tasks](abi.md#capability-lifetime-and-revocation).

### [`lookup`](../../kernel/syscall.odin#L19)

Returns a copy of the calling task's capability at `handle`. A stale generation, slot zero or a handle outside the positive signed range returns a zero-initialized `Cap` whose kind is `.Empty`. This also handles a user argument of `-1`, whose register bits represent a very large unsigned value.

```odin
lookup :: proc "contextless" (task: ^Task, handle: u64) -> Cap {
	if cap := resolve(task, handle); cap != nil { return cap^ }
	return {}
}
```

The operation checks the returned kind. Consuming the handle requires a separate write to the original table.

### [`empty_slot`](../../kernel/syscall.odin#L24)

Searches slots 2 through 31 for an empty entry with a generation left. Skip init's reserved launch slots and any hidden destination for a pending handle reply. For a new child control handle, leave one more generation available for conversion to a Wait.

```odin
empty_slot :: proc "contextless" (task: ^Task, for_wait := false) -> int {
	limit := MAX_GENERATION-u64(for_wait)
	for i in abi.SELF+1..<len(task.caps) {
		if task == &tasks[0] && reserved_slots & (u64(1)<<uint(i)) != 0 { continue }
		if i != task.request.reply_slot && task.caps[i].kind == .Empty && task.generations[i] <= limit { return i }
	}
	return abi.NO_SPACE
}
```

The search returns `NO_SPACE` when full. It only inspects the table, so a successful check does not itself install a capability.

### [`buffer`](../../kernel/syscall.odin#L32)

Returns the physical frame base for `abi.BUFFER` in one task's private address space. Two tasks both use virtual address `0x401fe000`, usually backed by different frames. The shared identity map lets the kernel access either frame while keeping the current page tables active.

```odin
buffer :: proc "contextless" (task: ^Task) -> u64 {
	return frame_at(&task.space, abi.BUFFER)
}
```

### [`message`](../../kernel/syscall.odin#L36)

Views the first 528 bytes of the task's buffer as an `abi.Message` through the identity mapping. This cast does no copying. Assignments through the returned pointer change that task's message page. MAP and START interpret the underlying 4 KiB page differently.

```odin
message :: proc "contextless" (task: ^Task) -> ^abi.Message {
	return cast(^abi.Message)uintptr(buffer(task))
}
```

### [`call`](../../kernel/syscall.odin#L52)

Starts a synchronous request to the target of an endpoint. [Offer validation](../../kernel/syscall.odin#L53-L60) rejects closed handles and checks the reply contract and all offered sources before blocking. The client stays blocked until a reply, peer failure or revocation of a queued call supplies the result.

**[Lines 61–72](../../kernel/syscall.odin#L61-L72)** require the endpoint's allowed operation to match the message and the payload to fit in 512 bytes. The grant determines whether the caller needs space for a returned capability. Even method zero is valid. A full table only prevents calls requiring a slot. Check for a [circular wait](abi.md#circular-waits) after checking capacity but before reserving the slot or publishing offers.

```odin
msg := message(task)
if cap.kind != .Endpoint || cap.target == task || cap.op != msg.op { return abi.DENIED }
if msg.length > len(msg.bytes) { return abi.INVALID }
// A blocked, single-threaded client cannot reuse this slot. Check before
// delivery so the service can commit work knowing its reply will fit.
slot := 0
if cap.reply_cap {
	slot = empty_slot(task)
	if slot < 0 { return slot }
}
if would_deadlock(task, cap.target) { return abi.DEADLOCK }
task.reply_slot = slot
```

**[Lines 73–81](../../kernel/syscall.odin#L73-L81)** set `.Calling` and remember the server in `peer`. Deliver immediately to a receiver already waiting. Only a validated call that must queue takes a ticket.

```odin
task.call_slot = abi.slot_of(handle)
task.offer_count = copy(task.offers[:], offers)
task.state = .Calling
task.peer = cap.target
if cap.target.state == .Receiving {
	deliver(cap.target, task)
} else {
	task.call_ticket = next_ticket(cap.target, tasks[:])
}
```

**[Line 82](../../kernel/syscall.odin#L82)** returns zero to the kernel dispatcher. The task cannot see that provisional value while blocked. `reply` or `finish` will replace it through `wake`.

```odin
return 0
```

### [`receive`](../../kernel/syscall.odin#L85)

Accepts one request on the server's own receive capability. A wrong capability returns DENIED. An outstanding caller returns BUSY so a second request cannot overwrite the first reply destination.

In either mode [`pending_client`](../../kernel/events.odin#L40) selects the lowest nonzero ticket among clients still queued for this server. WAIT_ANY and handoff eligibility use the same scan without consuming the ticket. When no caller remains, polling returns immediately so the server can continue watching other events. Only blocking mode parks the server.

```odin
receive :: proc "contextless" (task: ^Task, cap: Cap, mode: u64 = 0) -> int {
	if cap.kind != .Receive { return abi.DENIED }
	if task.caller != nil { return abi.BUSY }
	if mode > abi.RECEIVE_POLL { return abi.INVALID }
	if client := pending_client(task, tasks[:]); client != nil { return deliver(task, client) }
	// An observed caller may have lost its endpoint since WAIT_ANY.
	if mode == abi.RECEIVE_POLL { return abi.WOULD_BLOCK }
	task.state = .Receiving
	return 0
}
```

### [`deliver`](../../kernel/syscall.odin#L44)

Copies a pending request into the server, clears its queue ticket, records which client may receive its reply and wakes the server with the number of offered endpoints.

```odin
deliver :: proc "contextless" (server, client: ^Task) -> int {
	message(server)^ = message(client)^
	client.call_ticket = 0
	server.caller = client
	wake(server, client.offer_count)
	return client.offer_count
}
```

`message(server)^ = message(client)^` copies the complete fixed-size structure between private pages. Only `length` bytes of payload are meaningful. `server.caller` survives the wake, while the client remains `.Calling` until the server replies. Both arrival orders use this same helper.

### [`reply`](../../kernel/syscall.odin#L96)

Completes exactly one accepted call. The server gets zero for a successful reply. Its client gets either the supplied result or a transferred handle.

**[Lines 97–100](../../kernel/syscall.odin#L97-L100)** require an outstanding caller and an in-range reply length. An ordinary reply returns the supplied result. Either type of endpoint can reply with a negative service error.

```odin
client := task.caller
if client == nil { return abi.INVALID }
if message(task).length > len(message(task).bytes) { return abi.INVALID }
value := result
```

**[Lines 101–109](../../kernel/syscall.odin#L101-L109)** check the contract before changing either table. A capability reply moves an endpoint or wait handle with result zero. A nonnegative result on its own cannot stand in for a handle. The server can correct a rejected reply.

```odin
if transfer != 0 {
	if client.reply_slot == 0 { return abi.DENIED }
	if result != 0 { return abi.INVALID }
	value = move_reply(task, client, transfer, tasks[:])
	if value < 0 { return value }
} else if client.reply_slot != 0 && result >= 0 {
	// A successful capability reply must actually supply the handle.
	return abi.INVALID
}
```

**[Lines 110–113](../../kernel/syscall.odin#L110-L113)** copy the reply message, clear `caller` and wake the client with the selected value. Validation failures return before consuming the outstanding reply.

```odin
message(client)^ = message(task)^
task.caller = nil
wake(client, value)
return 0
```

### [`create`](../../kernel/syscall.odin#L116)

Reserves a suspended child for a caller holding `.Factory`. It first finds a free handle in the parent's table and a `.Free` task, then asks `new_space` for four private page-table frames.

```odin
create :: proc "contextless" (task: ^Task, cap: Cap) -> int {
	if cap.kind != .Factory { return abi.DENIED }
	slot := empty_slot(task)
	if slot < 0 { return slot }
	for &child in tasks {
		if child.state != .Free { continue }
		if !new_space(&child.space, false) { return abi.NO_SPACE }
		child.state = .Building
		task.caps[slot] = Cap{kind=.Control, target=&child}
		return handle_at(task, u64(slot))
	}
	return abi.NO_SPACE
}
```

Only a successful allocation changes the child to `.Building` and installs `.Control` in the parent. The positive result is that handle. The child cannot run until START. Missing authority gives `DENIED`. Exhausted handles, tasks or frames give `NO_SPACE`.

### [`grant`](../../kernel/syscall.odin#L140)

Installs one capability in a building child. The dispatcher has already checked the control handle. The `slot` belongs to the child and `source` came from the parent.

**[Lines 123–133](../../kernel/syscall.odin#L123-L133)** check the child slot. Port delegation and frame statistics use a plain grant with a zero argument.

```odin
if !grant_slot_available(child, slot) { return abi.INVALID }
if !reply_cap && op == 0 {
	if source.kind == .Delegate_Port {
		child.caps[slot].kind = .Port
		return 0
	}
	if source.kind == .Frame_Stats {
		child.caps[slot] = source
		return 0
	}
}
```

**[Lines 134–137](../../kernel/syscall.odin#L134-L137)** accept a receive or control source for a live service. An endpoint grant stores the method unchanged and records the reply contract.

```odin
if source.kind != .Receive && source.kind != .Control { return abi.DENIED }
if source.target.state == .Building || source.target.state == .Exited { return abi.INVALID }
child.caps[slot] = Cap{kind=.Endpoint, target=source.target, op=op, reply_cap=reply_cap}
return 0
```

### [`make_wait`](../../kernel/syscall.odin#L162)

Consumes an ordinary child’s control handle and returns a fresh wait handle in the same slot. A service can perform this step before replying. A retained exit status is still collectable. The conversion rejects essential or unfinished children.

```odin
make_wait :: proc "contextless" (task: ^Task, handle: u64) -> int {
	cap := lookup(task, handle)
	if cap.kind != .Control || cap.target.critical || cap.target.state == .Building {
		return abi.DENIED
	}
	// A child that already exited still owns a retained completion.
	slot := abi.slot_of(handle)
	if task.generations[slot] == MAX_GENERATION { return abi.NO_SPACE }
	clear_handle(task, slot)
	task.caps[slot] = Cap{kind=.Wait, target=cap.target}
	return handle_at(task, slot)
}
```

### [`completion_slot`](../../kernel/syscall.odin#L175)

Access the last 48 bytes of the waiter’s buffer through its kernel mapping. WAIT can return a full [completion](abi.md#structured-process-completion) without disturbing a pending IPC message.

```odin
completion_slot :: proc "contextless" (task: ^Task) -> ^abi.Completion {
	return cast(^abi.Completion)uintptr(buffer(task) + abi.COMPLETION_OFFSET)
}
```

### [`wait_child`](../../kernel/syscall.odin#L179)

Collects one ordinary child's exit result. `.Wait` is single-use. **[Lines 180–189](../../kernel/syscall.odin#L180-L189)** check the handle type and reject a circular wait before clearing the slot. DEADLOCK leaves the same wait handle usable. Both failure paths clear the completion record.

```odin
cap := lookup(task, handle)
if cap.kind != .Wait {
	completion_slot(task)^ = {}
	return abi.DENIED
}
if would_deadlock(task, cap.target) {
	completion_slot(task)^ = {}
	return abi.DEADLOCK
}
clear_handle(task, abi.slot_of(handle))
```

**[Lines 190–194](../../kernel/syscall.odin#L190-L194)** handle a child that finished first. Copy its completion into the waiter’s page, free the task slot and return zero for a successful wait.

```odin
if cap.target.state == .Exited {
	completion_slot(task)^ = cap.target.completion
	cap.target^ = {}
	return 0
}
```

**[Lines 201–203](../../kernel/syscall.odin#L201-L203)** handle a caller that arrived first. Set `.Waiting` and point `peer` at the child. The returned zero is provisional. `notify_exit` copies the completion to the same place as the immediate path and wakes the waiting task with zero.

```odin
task.state = .Waiting
task.peer = cap.target
return 0
```

## Tracking a delegated endpoint

Follow the [two-worker exercise](../guides/abi-migration.md#following-one-delegation) through [kernel/capability.odin](../../kernel/capability.odin). The live capability tables store a forest of parent links. All entries stay at stable addresses until the kernel clears them.

1. `derive` copies the target, method and reply contract, then links the destination to its source. `accept_endpoint` rechecks the offered handle because another task could revoke it after CALL. The receiver can require a matching method and reply kind before any copy is made. `grant_copy` attaches a further copy to the building child.
2. When closing an endpoint, `release_slot` calls `reparent` to point direct children at the old parent. `move_reply` points them at the destination instead. Both paths clear the old slot and advance its generation.
3. `revoke_descendants` walks each parent chain and marks matching slots in a mask per task. A second pass replaces the marked entries with Closed. This ordering keeps every chain intact during discovery. `cancel_revoked_call` checks the exact outgoing slot and whether the service already accepted the call.
4. `has_descendants` only needs to find a direct child. Every deeper live copy has a live path to the retained ancestor. [`observe`](../../kernel/events.odin) uses this property to test release watches without consuming the root.

The separate [method revocation path](../../kernel/capability.odin) matches all grants with a given target and method, including independent roots. [Server exit](tasks.md#notify_exit) invalidates all methods and wakes blocked callers.

[Back to the function index](README.md)
