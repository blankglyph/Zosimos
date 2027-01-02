package kernel

import "os:abi"

MAX_GENERATION :: u64(max(int)) / abi.HANDLE_COUNT

handle_at :: proc "contextless" (task: ^Task, slot: u64) -> int {
	return int(task.generations[slot]*abi.HANDLE_COUNT + slot)
}

resolve :: proc "contextless" (task: ^Task, handle: u64) -> ^Cap {
	slot := abi.slot_of(handle)
	if slot == 0 || reserved_reply(task, slot) || handle > u64(max(int)) || handle / abi.HANDLE_COUNT != task.generations[slot] {
		return nil
	}
	return &task.caps[slot]
}

lookup :: proc "contextless" (task: ^Task, handle: u64) -> Cap {
	if cap := resolve(task, handle); cap != nil { return cap^ }
	return {}
}

empty_slot :: proc "contextless" (task: ^Task, for_wait := false) -> int {
	limit := MAX_GENERATION-u64(for_wait)
	for i in abi.SELF+1..<len(task.caps) {
		if task == &tasks[0] && reserved_slots & (u64(1)<<uint(i)) != 0 { continue }
		if i != task.irq_slot && !reserved_reply(task, u64(i)) && task.caps[i].kind == .Empty && task.generations[i] <= limit { return i }
	}
	return abi.NO_SPACE
}

buffer :: proc "contextless" (task: ^Task) -> u64 {
	return ram_address(frame_at(&task.space, abi.BUFFER))
}

message :: proc "contextless" (task: ^Task) -> ^abi.Message {
	return cast(^abi.Message)uintptr(buffer(task))
}

handle_list :: proc "contextless" (task: ^Task) -> ^abi.Handle_List {
	return cast(^abi.Handle_List)uintptr(buffer(task) + abi.HANDLES_OFFSET)
}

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

call :: proc "contextless" (task: ^Task, handle: u64, offers: []u64 = nil, expected: u64 = 0) -> int {
	cap := lookup(task, handle)
	if cap.kind == .Closed { return abi.CLOSED }
	if len(offers) > abi.MAX_OFFERS || expected > abi.REPLY_HANDLE { return abi.INVALID }
	if expected != 0 && cap.reply_cap != (expected == abi.REPLY_HANDLE) { return abi.DENIED }
	// Validate the entire list before parking or exposing any offer.
	for offered in offers {
		if rc := check_endpoint(resolve(task, offered)); rc != 0 { return rc }
	}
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
	task.call_slot = abi.slot_of(handle)
	task.offer_count = copy(task.offers[:], offers)
	task.state = .Calling
	task.peer = cap.target
	if cap.target.state == .Receiving {
		deliver(cap.target, task)
	} else {
		task.call_ticket = next_ticket(cap.target, tasks[:])
	}
	return 0
}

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

reply :: proc "contextless" (task: ^Task, result: int, transfer: u64) -> int {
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
	if transfer != 0 {
		if slot == 0 { return abi.DENIED }
		if result != 0 { return abi.INVALID }
		value = move_reply(task, client, transfer, tasks[:], slot)
		if value < 0 { return value }
	} else if slot != 0 && result >= 0 {
		// A successful capability reply must actually supply the handle.
		return abi.INVALID
	}
	task.caller = nil
	if r != nil {
		r.message = message(task)^
		finish_request(r, .Replied, value)
		return 0
	}
	message(client)^ = message(task)^
	wake(client, value)
	return 0
}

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

grant :: proc "contextless" (child: ^Task, slot: u64, source: Cap, op: u64, reply_cap: bool) -> int {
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
	if source.kind != .Receive && source.kind != .Control { return abi.DENIED }
	if source.target.state == .Building || source.target.state == .Exited { return abi.INVALID }
	child.caps[slot] = Cap{kind=.Endpoint, target=source.target, op=op, reply_cap=reply_cap}
	return 0
}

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

completion_slot :: proc "contextless" (task: ^Task) -> ^abi.Completion {
	return cast(^abi.Completion)uintptr(buffer(task) + abi.COMPLETION_OFFSET)
}

wait_child :: proc "contextless" (task: ^Task, handle: u64) -> int {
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
	if cap.target.state == .Exited {
		completion_slot(task)^ = cap.target.completion
		cap.target^ = {}
		return 0
	}
	task.state = .Waiting
	task.peer = cap.target
	return 0
}

syscall :: proc "contextless" (task: ^Task, entry: int) -> int {
	f := &task.frame
	a, b, c, d := f.rdi, f.rsi, f.rdx, f.rcx
	cap := lookup(task, a)
	switch f.rax {
	case abi.SYS_VERSION: return abi.VERSION
	case abi.PRIVATE_REGION: return region_call(task,a,b,c,d)
	case abi.BOOT_STATUS: return report_admission(task, cap, b, c, d)
	case abi.SYS_POWER:
		if task != &tasks[0] || cap.kind != .Factory { return abi.DENIED }
		if c != abi.VERSION || d != 0 { return abi.INVALID }
		return guest_power(b)
	case abi.SYS_ATTACH:
		if task != &tasks[0] || cap.kind != .Control || cap.target.state != .Building { return abi.DENIED }
		return attach(task, cap.target, b, c, abi.PCI_Lifetime(d))
	case abi.PCI_ACTIVATE:
		return activate_device(task, a, b, c, d)
	case abi.PCI_HOLD_KEYBOARD:
		when abi.OFFLINE_KIT { return hold_keyboard(task,cap,b,c,d) }
		else { return abi.DENIED }
	case abi.HOST_ROUTE:
		when abi.OFFLINE_KIT { return retry_route(task,cap,b,c,d) }
		else { return abi.DENIED }
	case abi.PCI_GRANT_STATE:
		if d != 0 { return abi.INVALID }
		driver: ^Task
		if a != 0 {
			if cap.kind != .Control || cap.target == nil { return abi.DENIED }
			driver = cap.target
		}
		state := pci_grant_state(&pci_inventory, &pci_claim, &devices, task, driver, b, abi.PCI_Lifetime(c), pci_read)
		when #config(TRACE_PCI, false) {
			if b == abi.KEYBOARD_SLOT && state == int(abi.PCI_Grant_State.Prepared) { log("PCI keyboard only prepared\r\n") }
		}
		return state
	case abi.PCI_CHECK_LOCAL_RESET:
		if a != 0 || b != 0 || c != 0 || d != 0 { return abi.INVALID }
		return pci_check_local_reset(&pci_inventory, &pci_claim, &devices, task, pci_read)
	case abi.SYS_CONTROL_ENDPOINT:
		if cap.kind != .Control || c > 1 { return abi.DENIED }
		slot := empty_slot(task)
		if slot < 0 { return slot }
		if rc := grant(task, u64(slot), cap, b, c == 1); rc != 0 { return rc }
		return handle_at(task, u64(slot))
	case abi.SYS_DEVICE_IRQ:
		if a == 0 { return acquire_irq(task) }
		if cap.kind != .Device_IRQ { return abi.DENIED }
		devices[cap.op].pending = false
		return 0
	case abi.SYS_REARM_SERIAL:
		if cap.kind != .Interrupt { return abi.DENIED }
		serial_pending = false
		serial_mask(false)
		return 0
	case abi.SYS_ENDPOINT_INFO:
		if cap.kind == .Closed { return abi.CLOSED }
		if cap.kind != .Endpoint { return abi.DENIED }
		message(task).op = cap.op
		return abi.REPLY_HANDLE if cap.reply_cap else abi.REPLY_VALUE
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
	case abi.SYS_MAP, abi.SYS_GRANT_COPY, abi.SYS_GRANT, abi.SYS_GRANT_WITH_REPLY_CAP, abi.SYS_START, abi.SYS_ABORT:
		if cap.kind != .Control || cap.target.state != .Building { return abi.DENIED }
		child := cap.target
		switch f.rax {
		case abi.SYS_MAP:
			if b >= abi.IMAGE_LIMIT || b < abi.USER_BASE || b%abi.PAGE != 0 { return abi.INVALID }
			if available_frames(&child.space) == 0 { return abi.NO_SPACE }
			if !map_page(&child.space, b, c, buffer(task), abi.PAGE) { return abi.INVALID }
			return 0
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
		case abi.SYS_ABORT:
			return close_handle(task, a)
		}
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
	case abi.SYS_WAIT_ANY: return wait_handles(task, a, int(b), c, d, monotonic_ns())
	case abi.SYS_MONOTONIC_NS: return monotonic_ns()
	case abi.SYS_SET_READY: return set_ready(task, cap, b, c)
	case abi.SYS_STATS:
		when MEMORY_TEST || abi.OBJECT_TEST {
			if task == &tasks[0] && cap.kind == .Factory { return free_count-held_frames }
		}
		if a == 0 { return task.preemptions }
		if cap.kind == .Frame_Stats { return free_count }
		return abi.DENIED
	}
	when abi.BULK || abi.OBJECT_TEST {
		if f.rax == abi.PRIVATE_INIT { return stage_private(task, cap, b, c) }
	}
	when abi.PRESENT_TRACE {
		if f.rax == abi.TRACE_FRAME {
			if owned_buffer(&task.space) == nil { return abi.DENIED }
			if frame_log.count == len(frame_log.records) { frame_log.overflow += 1; return abi.NO_SPACE }
			frame_log.records[frame_log.count] = {int(a), int(b), int(c), int(d), monotonic_ns()}
			frame_log.count += 1
			return 0
		}
	}
	when abi.BULK {
		switch f.rax {
		case abi.BUFFER_INIT: return init_buffer(task, cap, b, c)
		case abi.BUFFER_SUBMIT: return submit_buffer(task, a)
		case abi.BUFFER_SELF:
			o := owned_buffer(&task.space)
			if o == nil || a != u64(o.pages) { return abi.DENIED }
			if !o.mappings[0].write { return abi.BUSY }
			return buffer_address(o)
		case abi.BUFFER_READ: return read_buffer(task, a)
		}
	}
	when abi.OBJECT_TEST {
		if f.rax >= abi.PROBE_CREATE && f.rax <= abi.PROBE_CANCEL {
			return object_probe(task, cap, f.rax, b, c)
		}
	}
	return abi.INVALID
}
