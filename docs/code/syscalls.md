# System calls and message delivery

A handle identifies a slot and generation in one task's capability table. The kernel keeps the actual target and authorized operation. A message contains ordinary bytes. For a launch, `reply` separately installs a wait capability in the receiving task and returns its new handle.

## [kernel/syscall.odin](../../kernel/syscall.odin)

### [`syscall`](../../kernel/syscall.odin#L228)

Decodes a user request from a saved `Frame`. The assembly wrapper puts the request number in `RAX` and the four arguments in `RDI`, `RSI`, `RDX` and `RCX`. [Lines 229–231](../../kernel/syscall.odin#L229-L231) call them `a` through `d` and look up `a` as a potential handle. Some operations use it as a plain value instead.

```odin
f := &task.frame
a, b, c, d := f.rdi, f.rsi, f.rdx, f.rcx
cap := lookup(task, a)
```

The [first cases](../../kernel/syscall.odin#L232-L286) cover the ABI version, guest power, device attachment, endpoint creation, interrupts and endpoint inspection.

**[Lines 287–329](../../kernel/syscall.odin#L287-L329)** handle exit, messaging, creation, waiting and [capability operations](../../kernel/capability.odin). `SYS_EXIT` passes the entry timestamp to [finish](tasks.md#finish) and never comes back. A remote stop returns through normal accounting even if its caller has parked. SUBMIT and COLLECT split a [waitable request](abi.md#waitable-requests) into submission and retrieval. For calls that block, `trap` records a temporary result and `wake` supplies the final one later.

```odin
case abi.SYS_EXIT: finish(task, abi.Completion{kind=.Exited, exit_code=int(a)}, entry)
case abi.SYS_SUBMIT: return submit(task, a, b, c)
case abi.SYS_COLLECT: return collect_request(task, a, b)
case abi.SYS_CALL:
	if b > abi.MAX_OFFERS { return abi.INVALID }
	when abi.BULK {
		if d == abi.CALL_BUFFER {
			o := owned_buffer(&task.space)
			if b != 0 || c != abi.REPLY_VALUE || o == nil { return abi.DENIED }
			if !o.mappings[0].write { return abi.BUSY }
		}
	}
	return call(task, a, handle_list(task)[:b], c)
case abi.SYS_STARTUP_HANDLE: return startup_handle(task, a)
case abi.SYS_RECEIVE: return receive(task, cap, b)
case abi.SYS_REPLY: return reply(task, int(a), b)
case abi.SYS_CREATE: return create(task, cap)
case abi.SYS_CREATE_RESERVED:
	if b == 0 { return abi.INVALID }
	return create(task, cap, b, c)
case abi.SYS_RETIRE_RESERVATION: return retire_reservation(cap, b)
case abi.SYS_TASK_ACCESS:
	if b == abi.RETAIN_SHELL_STOP { return retain_shell_stop(task,&tasks[0],a) }
	return task_access(task, cap, b)
case abi.SYS_INSPECT: return inspect_task(cap)
case abi.SYS_TERMINATE:
	if rc := can_terminate(task, cap); rc != 0 { return rc }
	completion := abi.Completion{kind=.Terminated}
	if prepare_retirement(cap.target, completion) {
		task.state, task.peer = .Stopping, cap.target
	} else {
		complete_retirement(cap.target, completion)
	}
	return 0
case abi.SYS_MAKE_WAIT: return make_wait(task, a)
case abi.SYS_WAIT: return wait_child(task, a)
case abi.SYS_CLOSE: return close_handle(task, a)
case abi.SYS_DUPLICATE: return duplicate(task, resolve(task, a))
case abi.SYS_MINT_ENDPOINT: return mint_endpoint(task, cap, b, c)
case abi.SYS_ACCEPT_ENDPOINT: return accept_endpoint(task, a, b)
case abi.SYS_ACCEPT_LOCAL: return accept_local(task, a, &message(task).op)
case abi.SYS_REVOKE_DESCENDANTS: return revoke_descendants(task, a, tasks[:])
case abi.SYS_REVOKE: return revoke(task, cap, b, tasks[:])
```

**[Lines 330–338](../../kernel/syscall.odin#L330-L338)** require a control handle to a child still in `.Building`. MAP validates the image address and copies a full page from the parent's buffer.

```odin
case abi.SYS_MAP, abi.SYS_GRANT_COPY, abi.SYS_GRANT, abi.SYS_GRANT_WITH_REPLY_CAP, abi.SYS_START, abi.SYS_ABORT:
	if cap.kind != .Control || cap.target.state != .Building { return abi.DENIED }
	child := cap.target
	switch f.rax {
	case abi.SYS_MAP:
		if b >= abi.IMAGE_LIMIT || b < abi.USER_BASE || b%abi.PAGE != 0 { return abi.INVALID }
		if available_frames(&child.space) == 0 { return abi.NO_SPACE }
		if !map_page(&child.space, b, c, buffer(task), abi.PAGE) { return abi.INVALID }
		return 0
```

**[GRANT and START](../../kernel/syscall.odin#L339-L351)** operate on the building child. GRANT looks up the source in the parent’s table. START interprets the same buffer as `Startup`, treats nonzero `c` as essential and restricts a nonzero private page count `d` to init. It returns `BUSY` if private pages staged for this child are incomplete or `d` asks for them a second time.

```odin
case abi.SYS_GRANT, abi.SYS_GRANT_WITH_REPLY_CAP:
	return grant(child, b, lookup(task, c), d, f.rax == abi.SYS_GRANT_WITH_REPLY_CAP)
case abi.SYS_GRANT_COPY:
	return grant_copy(child, b, resolve(task, c))
case abi.SYS_START:
	if d != 0 && task != &tasks[0] { return abi.DENIED }
	when abi.BULK || abi.OBJECT_TEST {
		if private_image.owner == &child.space && (private_image.pending != 0 || d != 0) { return abi.BUSY }
	}
	when abi.BULK { if preparing(&bulk_store, &child.space) { return abi.BUSY } }
	when abi.OBJECT_TEST { if preparing(&probe_store, &child.space) { return abi.BUSY } }
	start := cast(^abi.Startup)uintptr(buffer(task))
	return prepare(child, b, start, c != 0, d)
```

**[Lines 352–354](../../kernel/syscall.odin#L352-L354)** handle ABORT. The kernel tears down the partial space, clears the task and consumes its handle.

```odin
case abi.SYS_ABORT:
	return close_handle(task, a)
}
```

**[Lines 355–370](../../kernel/syscall.odin#L355-L370)** handle two kinds of I/O authority. A `.Port` grant permits offsets 0 through 7 from COM1 and OUT writes the low byte of `c`. On paired Q35 a `.Host_Notice` grant lets the [current owner](../../kernel/host_notice.odin) read a pending notice and return a checked answer. This path requires zero offset and rejects a reply that does not match the notice. SLEEP_TICK changes the task state so dispatch skips it until a tick.

```odin
case abi.SYS_IN, abi.SYS_OUT:
	when abi.OFFLINE_KIT {
		if cap.kind == .Host_Notice {
			if b != 0 || d != 0 || !owns_notice(&notices,task,cap.op) { return abi.DENIED }
			if f.rax == abi.SYS_IN { return read_notice() if c == 0 else abi.INVALID }
			return answer_notice(c)
		}
	}
	if cap.kind != .Port || b >= 8 { return abi.DENIED }
	if f.rax == abi.SYS_IN { return int(port_in(0x3f8+u16(b))) }
	port_out(0x3f8+u16(b), u8(c))
	return 0
case abi.SYS_SLEEP_TICK:
	task.events.due_ns = tick_deadline(monotonic_ns(), 1)
	task.state = .Sleeping
	return 0
```

**[Lines 371–373](../../kernel/syscall.odin#L371-L373)** dispatch clock reads and route waits and readiness publication to the [event implementation](../../kernel/events.odin). See the [wait contract](abi.md#waitable-events).

```odin
case abi.SYS_WAIT_ANY: return wait_handles(task, a, int(b), c, d, monotonic_ns())
case abi.SYS_MONOTONIC_NS: return monotonic_ns()
case abi.SYS_SET_READY: return set_ready(task, cap, b, c)
```

**[The statistics call](../../kernel/syscall.odin#L374-L380)** returns the number of exhausted turns for selector zero. A separate frame statistics grant permits reading the free-frame count. In memory tests, init can also query unreserved capacity with its factory handle. Other statistics requests give `DENIED`. The [end of the dispatcher](../../kernel/syscall.odin#L382-L411) handles optional tracing, bulk buffers and object tests before rejecting unknown numbers.

```odin
case abi.SYS_STATS:
	when MEMORY_TEST || abi.OBJECT_TEST {
		if task == &tasks[0] && cap.kind == .Factory { return free_count-held_frames }
	}
	if a == 0 { return task.preemptions }
	if cap.kind == .Frame_Stats { return free_count }
	return abi.DENIED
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
		if i != task.irq_slot && !reserved_reply(task, u64(i)) && task.caps[i].kind == .Empty && task.generations[i] <= limit { return i }
	}
	return abi.NO_SPACE
}
```

The search also skips the slot reserved for an interrupt handle while a driver prepares its device. It returns `NO_SPACE` when full. It only inspects the table, so a successful check does not itself install a capability.

### [`buffer`](../../kernel/syscall.odin#L33)

Returns the supervisor address for `abi.BUFFER` in one task's private address space. Two tasks both use virtual address `0x401fe000`, usually backed by different frames. The shared direct map lets the kernel access either frame while keeping the current page tables active.

```odin
buffer :: proc "contextless" (task: ^Task) -> u64 {
	return ram_address(frame_at(&task.space, abi.BUFFER))
}
```

### [`message`](../../kernel/syscall.odin#L37)

Views the first 528 bytes of the task's buffer as an `abi.Message` through the direct mapping. This cast does no copying. Assignments through the returned pointer change that task's message page. MAP and START interpret the underlying 4 KiB page differently.

```odin
message :: proc "contextless" (task: ^Task) -> ^abi.Message {
	return cast(^abi.Message)uintptr(buffer(task))
}
```

### [`call`](../../kernel/syscall.odin#L60)

Starts a synchronous request to the target of an endpoint. [Offer validation](../../kernel/syscall.odin#L61-L68) rejects closed handles and checks the reply contract and all offered sources before blocking. The client stays blocked until a reply, peer failure or revocation of a queued call supplies the result.

**[Lines 69–81](../../kernel/syscall.odin#L69-L81)** require the endpoint's allowed operation to match the message and the payload to fit in 512 bytes. The grant determines whether the caller needs space for a returned capability. Even method zero is valid. An outstanding waitable request to the same server causes `BUSY`. A full table only prevents calls requiring a slot. Check for a [circular wait](abi.md#circular-waits) after checking capacity but before reserving the slot or publishing offers.

```odin
msg := message(task)
if cap.kind != .Endpoint || cap.target == task || cap.op != msg.op { return abi.DENIED }
if msg.length > len(msg.bytes) { return abi.INVALID }
if pending_request(task, cap.target) != nil { return abi.BUSY }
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

**[Lines 82–90](../../kernel/syscall.odin#L82-L90)** set `.Calling` and remember the server in `peer`. Deliver immediately to a receiver already waiting. Only a validated call that must queue takes a ticket.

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

**[Line 91](../../kernel/syscall.odin#L91)** returns zero to the kernel dispatcher. The task cannot see that provisional value while blocked. `reply` or `finish` will replace it through `wake`.

```odin
return 0
```

### [`receive`](../../kernel/syscall.odin#L94)

Accepts one request on the server's own receive capability. A wrong capability returns DENIED. An outstanding reply returns BUSY, even if its client has gone away. The server must issue REPLY to clear that obligation.

In either mode [`pending_client`](../../kernel/events.odin#L49) selects the lowest nonzero ticket among clients still queued for this server. WAIT_ANY and handoff eligibility use the same scan without consuming the ticket. When no caller remains, polling returns immediately so the server can continue watching other events. Only blocking mode parks the server.

```odin
receive :: proc "contextless" (task: ^Task, cap: Cap, mode: u64 = 0) -> int {
	if cap.kind != .Receive { return abi.DENIED }
	if task.caller != nil || task.abandoned { return abi.BUSY }
	if mode > abi.RECEIVE_POLL { return abi.INVALID }
	if client := pending_client(task, tasks[:]); client != nil { return deliver(task, client) }
	// An observed caller may have lost its endpoint since WAIT_ANY.
	if mode == abi.RECEIVE_POLL { return abi.WOULD_BLOCK }
	task.state = .Receiving
	return 0
}
```

### [`deliver`](../../kernel/syscall.odin#L45)

Copies a pending request into the server, clears its queue ticket, records which client may receive its reply and wakes the server with the number of offered endpoints.

```odin
deliver :: proc "contextless" (server, client: ^Task) -> int {
	if r := pending_request(client, server); r != nil {
		message(server)^ = r.message
		r.ticket = 0
		server.caller = client
		wake(server, 0)
		return 0
	}
	message(server)^ = message(client)^
	client.call_ticket = 0
	server.caller = client
	wake(server, client.offer_count)
	return client.offer_count
}
```

`message(server)^ = message(client)^` copies the complete fixed-size structure between private pages. Only `length` bytes of payload are meaningful. A synchronous client remains `.Calling` while the server works. For SUBMIT, the first branch reads the saved request, clears its separate ticket and reports zero offers. The submitting client can keep running.

### [`reply`](../../kernel/syscall.odin#L105)

Completes exactly one accepted call. The server gets zero for a successful reply. Its client gets either the supplied result or a transferred handle.

**[Lines 106–116](../../kernel/syscall.odin#L106-L116)** consume an abandoned reply with `ABANDONED` before any handle moves. Otherwise they require an outstanding caller and an in-range reply length. An ordinary reply returns the supplied result. Either type of endpoint can reply with a negative service error.

```odin
if task.abandoned {
	when abi.BULK { release_reader(task) }
	task.abandoned = false
	return abi.ABANDONED
}
client := task.caller
if client == nil { return abi.INVALID }
if message(task).length > len(message(task).bytes) { return abi.INVALID }
r := pending_request(client, task)
slot := r.reply_slot if r != nil else client.reply_slot
value := result
```

**[Lines 117–125](../../kernel/syscall.odin#L117-L125)** check the contract before changing either table. A capability reply moves an endpoint or wait handle with result zero. A nonnegative result on its own cannot stand in for a handle. The server can correct a rejected reply.

```odin
if transfer != 0 {
	if slot == 0 { return abi.DENIED }
	if result != 0 { return abi.INVALID }
	value = move_reply(task, client, transfer, tasks[:], slot)
	if value < 0 { return value }
} else if slot != 0 && result >= 0 {
	// A successful capability reply must actually supply the handle.
	return abi.INVALID
}
```

**[Lines 126–134](../../kernel/syscall.odin#L126-L134)** clear `caller`. A synchronous reply copies the message and wakes the client. A waitable reply saves the message and value in the request and marks it `.Replied` for COLLECT. Validation failures return before consuming the outstanding reply.

```odin
task.caller = nil
if r != nil {
	r.message = message(task)^
	finish_request(r, .Replied, value)
	return 0
}
message(client)^ = message(task)^
wake(client, value)
return 0
```

### [`create`](../../kernel/syscall.odin#L137)

Reserves a suspended child for a caller holding `.Factory`. `admit` selects a task slot and checks capacity. A nonzero key also reserves a handle slot and frame budget for repeat launches. `new_space` then allocates the four private page-table frames.

```odin
create :: proc "contextless" (task: ^Task, cap: Cap, key: u64 = 0, pages: u64 = 0) -> int {
	if cap.kind != .Factory { return abi.DENIED }
	index := admit(tasks[:], reservations[:], key, pages, free_count-held_frames)
	if index < 0 { return index }
	child := &tasks[index]
	r := &reservations[index]
	// Starting an ordinary child also needs a fresh generation for
	// converting its control handle to the unique exit wait in place.
	slot := empty_slot(task, for_wait=true)
	if r.key != 0 { slot = r.slot }
	if slot < 0 { return slot }
	if key != 0 {
		if task.caps[slot].kind != .Empty || task.generations[slot] >= MAX_GENERATION { return abi.NO_SPACE }
		if r.key == 0 {
			r^ = {key=key, limit=int(pages), held=int(pages), slot=slot}
			held_frames += r.held
			reserved_slots |= u64(1) << uint(slot)
		}
		child.space.reservation = r
	}
	if !new_space(&child.space, false) { return abi.NO_SPACE }
	child.state = .Building
	task.caps[slot] = Cap{kind=.Control, target=child}
	return handle_at(task, u64(slot))
}
```

Only a successful allocation changes the child to `.Building` and installs `.Control` in the parent. The positive result is that handle. The child cannot run until START. Missing authority gives `DENIED`. Exhausted handles, tasks or frames give `NO_SPACE`.

### [`grant`](../../kernel/syscall.odin#L163)

Installs one capability in a building child. The dispatcher has already checked the control handle. The `slot` belongs to the child and `source` came from the parent.

**[Lines 164–183](../../kernel/syscall.odin#L164-L183)** check the child slot. A plain grant from `.Delegate_Port` gives port access for operation zero or the serial interrupt for operation four. Frame statistics use operation zero. In the paired build [init](../../user/init/standby.odin) can grant the input service HOST_READER or the keyboard HOST_RETRY. Only one process can own the [host notice link](../../kernel/host_notice.odin) at a time. The keyboard needs a separate HOST_ROUTE activation for recovery.

```odin
if !grant_slot_available(child, slot) { return abi.INVALID }
when abi.OFFLINE_KIT {
	if !reply_cap && source.kind == .Factory && (op == abi.HOST_READER || op == abi.HOST_RETRY) {
		return grant_notice(&notices,child,slot,op)
	}
}
if !reply_cap && source.kind == .Delegate_Port && op == 4 {
	child.caps[slot].kind = .Interrupt
	return 0
}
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

**[Lines 184–187](../../kernel/syscall.odin#L184-L187)** accept a receive or control source for a live service. An endpoint grant stores the method unchanged and records the reply contract.

```odin
if source.kind != .Receive && source.kind != .Control { return abi.DENIED }
if source.target.state == .Building || source.target.state == .Exited { return abi.INVALID }
child.caps[slot] = Cap{kind=.Endpoint, target=source.target, op=op, reply_cap=reply_cap}
return 0
```

### [`make_wait`](../../kernel/syscall.odin#L190)

Consumes an ordinary child’s control handle and returns a fresh wait handle in the same slot. A service can perform this step before replying. A retained exit status is still collectable. The conversion rejects essential or unfinished children.

For a graphical shell, [`retain_shell_stop`](../../kernel/process.odin) lets init mark the reserved control once during construction. Conversion preserves that stop right for the same task. This private wait cannot be [moved in a reply](../../kernel/capability.odin) or used for inspection.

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
	task.caps[slot] = Cap{kind=.Wait, target=cap.target, shell_stop=cap.shell_stop}
	return handle_at(task, slot)
}
```

### [`completion_slot`](../../kernel/syscall.odin#L203)

Access the last 48 bytes of the waiter’s buffer through its kernel mapping. WAIT can return a full [completion](abi.md#structured-process-completion) without disturbing a pending IPC message.

```odin
completion_slot :: proc "contextless" (task: ^Task) -> ^abi.Completion {
	return cast(^abi.Completion)uintptr(buffer(task) + abi.COMPLETION_OFFSET)
}
```

### [`wait_child`](../../kernel/syscall.odin#L207)

Collects one ordinary child's exit result. `.Wait` is single-use. **[Lines 208–217](../../kernel/syscall.odin#L208-L217)** check the handle type and reject a circular wait before clearing the slot. DEADLOCK leaves the same wait handle usable. Both failure paths clear the completion record.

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

**[Lines 218–222](../../kernel/syscall.odin#L218-L222)** handle a child that finished first. Copy its completion into the waiter’s page, free the task slot and return zero for a successful wait.

```odin
if cap.target.state == .Exited {
	completion_slot(task)^ = cap.target.completion
	cap.target^ = {}
	return 0
}
```

**[Lines 223–225](../../kernel/syscall.odin#L223-L225)** handle a caller that arrived first. Set `.Waiting` and point `peer` at the child. The returned zero is provisional. `notify_exit` copies the completion to the same place as the immediate path and wakes the waiting task with zero.

```odin
task.state = .Waiting
task.peer = cap.target
return 0
```

## Tracking a delegated endpoint

Follow the [two-worker example](../guides/abi-migration.md#following-one-delegation) through [kernel/capability.odin](../../kernel/capability.odin). The live capability tables store a forest of parent links. All entries stay at stable addresses until the kernel clears them.

1. `derive` copies the target, method and reply contract, then links the destination to its source. `accept_endpoint` rechecks the offered handle because another task could revoke it after CALL. The receiver can require a matching method and reply kind before any copy is made. `grant_copy` attaches a further copy to the building child.
2. When closing an endpoint, `release_slot` calls `reparent` to point direct children at the old parent. `move_reply` points them at the destination instead. Both paths clear the old slot and advance its generation.
3. `revoke_descendants` walks each parent chain and marks matching slots in a mask per task. A second pass replaces the marked entries with Closed. This ordering keeps every chain intact during discovery. `cancel_revoked_call` checks the exact outgoing slot and whether the service already accepted the call.
4. `has_descendants` only needs to find a direct child. Every deeper live copy has a live path to the retained ancestor. [`observe`](../../kernel/events.odin) uses this property to test release watches without consuming the root.

The separate [method revocation path](../../kernel/capability.odin) matches all grants with a given target and method, including independent roots. [Server exit](tasks.md#notify_exit) invalidates all methods and wakes blocked callers.

[Back to the function index](README.md)
