package kernel

import "os:abi"

// Must match the pushes in arch/x86_64/cpu.asm, including the normalized error.
Frame :: struct {
	r15, r14, r13, r12, r11, r10, r9, r8: u64,
	rbp, rsi, rdi, rdx, rcx, rbx, rax: u64,
	vector, error, rip, cs, flags, rsp, ss: u64,
}
#assert(size_of(Frame) == 22*8)
Fx_State :: [512]u8
State :: enum { Free, Building, Ready, Receiving, Calling, Waiting, Sleeping, Watching, Exited, Draining, Stopping }
Kind :: enum { Empty, Receive, Factory, Delegate_Port, Port, Control, Endpoint, Wait, Request, Task_Access, Frame_Stats, Interrupt, Device_IRQ, Closed, Host_Notice }
Cap :: struct {
	kind: Kind,
	reply_cap, shell_stop: bool,
	target: ^Task,
	op: u64,
	parent: ^Cap, // Direct source of this endpoint copy, if still held.
}
Task :: struct #align(16) {
	fx: Fx_State,
	frame: Frame,
	space: Space,
	state: State,
	caps: [abi.HANDLE_COUNT]Cap,
	generations: [abi.HANDLE_COUNT]u64,
	peer, caller: ^Task,
	request: Request,
	extra: ^Request,
	abandoned: bool, // Accepted caller died or cancelled. Consume one late reply.
	// Independent roles: a server may itself be queued on another service.
	last_ticket, call_ticket: u64,
	reply_slot: int,
	call_slot: u64,
	offers: [abi.MAX_OFFERS]u64,
	offer_count: int,
	startup_slots: u64,
	irq_slot: int, // Reserved at device attachment until activation.
	critical: bool,
	completion: abi.Completion,
	preemptions: int,
	budget: Budget,
	label: abi.Task_Label,
	label_len: int,
	events: Events,
}
tasks: [32]Task
current: int

foreign {
	setup_cpu :: proc "c" () ---
	resume :: proc "c" (frame: ^Frame, fx: ^Fx_State, root: u64) -> ! ---
	idle :: proc "c" () -> u64 ---
	fault_address :: proc "c" () -> u64 ---
}

init_timer :: proc "contextless" () {
	// Remap the two 8259 PICs, mask all lines except IRQ0, then set PIT to 100 Hz.
	port_out(0x20, 0x11)
	port_out(0xa0, 0x11)
	port_out(0x21, 32)
	port_out(0xa1, 40)
	port_out(0x21, 4)
	port_out(0xa1, 2)
	port_out(0x21, 1)
	port_out(0xa1, 1)
	port_out(0x21, 0xfe)
	port_out(0xa1, 0xff)
	port_out(0x43, 0x36)
	port_out(0x40, 11932 & 255)
	port_out(0x40, 11932 >> 8)
}

prepare :: proc "contextless" (task: ^Task, entry: u64, start: ^abi.Startup, critical: bool, pages: u64 = 0) -> int {
	if entry < abi.USER_BASE || entry >= abi.IMAGE_LIMIT ||
	   start.version != abi.VERSION || start.label_len > len(start.label) ||
	   start.data_len > len(start.data) { return abi.INVALID }
	pte := table(task.space.leaves)[(entry-abi.USER_BASE)>>12]
	if pte & (PRESENT|NX) != PRESENT { return abi.BAD_IMAGE }
	if rc := check_private(table(task.space.user_pd), pages, available_frames(&task.space)); rc != 0 { return rc }
	start.private_pages = pages
	when abi.BULK || abi.OBJECT_TEST {
		if private_image.owner == &task.space { start.private_pages = u64(private_image.pages) }
	}
	start.display = {}
	if task == pci_claim.slots[abi.BOOT_DISPLAY_SLOT].driver {
		fb := boot_display
		start.display = {fb.width, fb.height, fb.stride, fb.format}
	}
	if !prepare_stack(&task.space, start) { return abi.NO_SPACE }
	if !map_private(&task.space, int(pages)) { return abi.NO_SPACE }
	task.label_len = int(start.label_len)
	copy(task.label[:], start.label[:start.label_len])
	task.critical = critical
	for cap, slot in task.caps {
		if cap.kind != .Empty { task.startup_slots |= u64(1) << uint(slot) }
	}
	task.caps[abi.SELF] = Cap{kind=.Receive, target=task}
	task.frame = Frame{rip=entry, cs=0x23, ss=0x1b, flags=0x202, rsp=abi.STACK_TOP-8}
	// Fresh x87 control word and MXCSR. All data registers start at zero.
	task.fx[0], task.fx[1] = 0x7f, 3
	task.fx[24], task.fx[25] = 0x80, 0x1f
	task.budget = {remaining=turn_ns()}
	task.state = .Ready
	return 0
}

bootstrap :: proc "contextless" (boot: ^abi.Boot) {
	root := &tasks[0]
	if !new_space(&root.space, true) { panic_kernel("init page tables") }
	for i in 0..<boot.init.count {
		s := boot.init.segments[i]
		for offset: u64 = 0; offset < s.memory_size; offset += abi.PAGE {
			n: u64
			if offset < s.file_size { n = min(u64(abi.PAGE), s.file_size-offset) }
			if !map_page(&root.space, s.address+offset, s.flags, ram_address(s.source)+offset, n) {
				panic_kernel("init segment")
			}
		}
	}
	root.caps[abi.FACTORY].kind = .Factory
	root.caps[abi.PORT].kind = .Delegate_Port
	root.caps[abi.FRAME_STATS].kind = .Frame_Stats
	start := abi.Startup{version=abi.VERSION, bundle_size=boot.bundle_size, label_len=4}
	copy(start.label[:], transmute([]u8)string("init"))
	pci_claim_boot(&pci_claim, &pci_inventory, root)
	when abi.OFFLINE_KIT { paired_origin = paired_unique(&pci_inventory, 0) }
	pci_boot_view(&pci_inventory, &start, &boot.origin)
	if prepare(root, boot.init.entry, &start, true) != 0 { panic_kernel("init entry") }
}

wake :: proc "contextless" (task: ^Task, result: int) {
	when abi.BULK {
		if task.state == .Calling && task.frame.rcx == abi.CALL_BUFFER { restore_buffer(task) }
	}
	when TRACE_SCHEDULER {
		if task.state == .Calling { trace_call_ready(task) }
	}
	task.frame.rax = u64(result)
	task.state = .Ready
	task.peer = nil
	task.call_ticket = 0
	task.reply_slot = 0
	task.call_slot = 0
	task.offer_count = 0
}

Budget :: struct {
	remaining: int,
	rotated: bool,
}

started_ns: int

// The APIC profile has a fine-grained clock. Keep the PC turn and the
// legacy tick conversions independent of both Q35 tuning parameters.
Q35_TURN_NS :: #config(Q35_TURN_NS, 375_000)
Q35_HANDOFF_NS :: #config(Q35_HANDOFF_NS, 1_000_000)
#assert(Q35_TURN_NS > 0 && Q35_HANDOFF_NS >= 0)

turn_ns :: proc "contextless" () -> int {
	return Q35_TURN_NS if ticks_per_slice != 0 else QUANTUM_NS
}

charge :: proc "contextless" (task: ^Task, start, end: int) -> bool {
	spent := max(end-start, 0)
	task.budget.remaining = max(0, task.budget.remaining-spent)
	if task.budget.remaining != 0 { return false }
	task.preemptions += 1
	return true
}

// Renew at dispatch, even when a task blocked at the exhaustion boundary.
begin_turn :: proc "contextless" (task: ^Task) -> int {
	if task.budget.remaining == 0 { task.budget = {remaining=turn_ns()} }
	return task.budget.remaining
}

// A parked wait was checked before the last return to user mode. On this
// single CPU, only the current trap can have changed a watched level.
// A zero value conservatively rechecks every set. Never retain this across
// dispatch to user mode or an interrupt in idle.
Wait_Change :: struct {
	limited: bool,
	observer: ^Task,
}

wait_change :: proc "contextless" (task: ^Task, op: u64, caller: ^Task) -> Wait_Change {
	switch op {
	case abi.SYS_CALL:
		// Enqueueing can make just the receiving service's inbox ready.
		if task.state == .Calling { return {true, task.peer} }
	case abi.SYS_REPLY:
		// A value reply can complete a request. Moving a handle can
		// also affect descendant watches, so keep the full scan there.
		if task.frame.rsi == 0 && caller != nil { return {true, caller} }
	case abi.SYS_RECEIVE, abi.SYS_WAIT_ANY, abi.SYS_MONOTONIC_NS, abi.SYS_STATS, abi.SYS_VERSION:
		// Taking an incoming message or sampling a level cannot
		// publish readiness to another task.
		return {limited=true}
	case abi.SYS_CREATE, abi.SYS_CREATE_RESERVED:
		// A new, unstarted child has no observers.
		return {limited=true}
	case:
	}
	return {}
}

// Check all deadlines, even on a path which cannot change a level.
// Group simultaneous deadline wakeups into one scheduling opportunity.
scan_waits :: proc "contextless" (peers: []Task, now: int, change: Wait_Change = {}) -> (int, bool) {
	next := abi.FOREVER
	expired := false
	for &task, slot in peers {
		if task.state == .Watching {
			due := task.events.due_ns
			check := !change.limited || &task == change.observer || due >= 0 && now >= due
			if check && check_events(&task, now) {
				expired = true
				when TRACE_SCHEDULER { trace_expiry(slot, due, now) }
			}
		} else if task.state == .Sleeping && now >= task.events.due_ns {
			wake(&task, 0)
		}
		if task.state == .Watching || task.state == .Sleeping {
			next = earlier(next, task.events.due_ns)
		}
	}
	return next, expired
}

// Ready can return to user mode. Draining only runs the kernel steps that
// release its private memory. Both spend ordinary turns, so selection and
// early rotation must agree on them. A service handoff requires Ready.
takes_turns :: proc "contextless" (task: ^Task) -> bool {
	return task.state == .Ready || task.state == .Draining
}

early_rotation :: proc "contextless" (task: ^Task, expired: bool) -> bool {
	if !expired || !takes_turns(task) || task.budget.remaining == 0 || task.budget.rotated { return false }
	task.budget.rotated = true
	return true
}

Handoff :: struct {
	until, ordinary: int,
}
chain: Handoff

// Only the accepted caller or the same winner as RECEIVE can favor a
// service. A reply may continue a chain but never starts a new one.
partner :: proc "contextless" (task: ^Task, op: u64, caller: ^Task) -> ^Task {
	if task.budget.remaining == 0 { return nil }
	if op == abi.SYS_CALL && task.state == .Calling {
		server := task.peer
		if server.caller == task || (server.caller == nil && !server.abandoned && pending_client(server, tasks[:]) == task) {
			return server
		}
	}
	if op == abi.SYS_REPLY && chain.until != 0 { return caller }
	return nil
}

// Keep the starting slot across a rescan if another deadline passed
// during selection. Idle and ordinary rotation already move past current.
select_task :: proc "contextless" (peers: []Task, running: int, first: ^int, now: int,
                                    active: ^Handoff = nil, preferred: ^Task = nil, change: Wait_Change = {}) -> (int, int) {
	due, expired := scan_waits(peers, now, change)
	if first^ == running && early_rotation(&peers[running], expired) {
		first^ += 1
		when TRACE_SCHEDULER { trace_rotation() }
	}
	if active != nil {
		eligible := preferred != nil && preferred.state == .Ready &&
		            preferred.budget.remaining > 0 && !expired
		if active.until != 0 && (now >= active.until || expired ||
		   (!eligible && (preferred != nil || first^ != running))) {
			first^ = active.ordinary
			active^ = {}
		} else {
			if eligible && active.until == 0 && peers[running].state == .Calling {
				active^ = {now+min(Q35_HANDOFF_NS, max(int)-now), (running+1)%len(peers)}
			}
			if active.until != 0 {
				due = earlier(due, active.until)
				if eligible {
					for &p, i in peers {
						if &p == preferred { return i, due }
					}
				}
			}
		}
	}
	for i in 0..<len(peers) {
		index := (first^+i)%len(peers)
		if takes_turns(&peers[index]) { return index, due }
	}
	return -1, due
}

dispatch :: proc "contextless" (rotate: bool, preferred: ^Task = nil, change: Wait_Change = {}) -> ! {
	first := current
	if rotate { first += 1 }
	hint := preferred
	check := change
	for {
		scan := monotonic_ns()
		when TRACE_SCHEDULER {
			before := schedule_log.count
			continuing := first == current && tasks[current].state == .Draining && chain.until == 0
		}
		selected, due := select_task(tasks[:], current, &first, scan, &chain, hint, check)
		when TRACE_SCHEDULER {
			if continuing && schedule_log.count > before { trace_drain_choice(selected) }
		}
		when abi.OFFLINE_KIT { due = pending_deadline(scan, due) }
		if chain.until == 0 { hint = nil }
		now := monotonic_ns()
		when TRACE_SCHEDULER { schedule_log.scans += 1; schedule_log.scan_ns += now-scan }
		if due >= 0 && due <= now { continue }
		if selected < 0 {
			arm(now, due, false)
			when TRACE_SCHEDULER { trace_idle = true }
			service_interrupt(idle())
			check = {}
			continue
		}
		current = selected
		task := &tasks[current]
		remaining := begin_turn(task)
		end := now + min(remaining, max(int)-now)
		arm(now, earlier(end, due), true)
		when TRACE_SCHEDULER { trace_dispatch(selected, monotonic_ns()) }
		started_ns = monotonic_ns()
		owner := &growth_owners[selected]
		if owner.book != nil && owner.book.work.phase != .Idle {
			// A private continuation runs instead of the owning thread.
			// Reload CR3 even when the prior turn belonged to this task.
			load_tables(kernel_root)
			phase := owner.book.work.phase
			done, result, rc := growth_step(owner,table(task.space.directory))
			if done && task.state != .Draining {
				(cast(^abi.Region_Result)uintptr(buffer(task)))^ = result
				task.frame.rax = u64(rc)
			}
			// Return the pending vector without nesting dispatch. Account
			// for a PIT tick before picking the next turn, even on drain.
			finished := monotonic_ns()
			vector := boot_irq_window()
			finished = service_running_interrupt(vector, finished)
			if book := owner.book; book != nil {
				book.steps += 1
				elapsed := finished-started_ns
				book.longest_ns = max(book.longest_ns,elapsed)
				if phase == .Prepare { book.prepare_ns += elapsed }
				if phase == .Remove { book.remove_ns += elapsed }
			}
			exhausted := charge(task,started_ns,finished)
			when TRACE_SCHEDULER { trace_charge(started_ns,finished,false,exhausted) }
			if done && task.state == .Draining {
				owner^ = {}
				complete_retirement(task,task.completion)
				exhausted = true
			}
			check, hint = {}, nil
			first = current
			if exhausted || vector != 0 && vector != 32 { first += 1 }
			continue
		}
		resume(&task.frame, &task.fx, task.space.root)
	}
}

finish :: proc "contextless" (task: ^Task, completion: abi.Completion, entry: int) -> ! {
	if task.critical {
		report_fatal(.Essential_Exit)
		if completion.kind == .Faulted {
			fault := completion.fault
			log("user exception vector="); hex(fault.vector)
			log(" rip="); hex(fault.instruction_pointer)
			log(" error="); hex(fault.error_code)
			if fault.vector == abi.PAGE_FAULT { log(" cr2="); hex(fault.address) }
			log("\r\n")
		}
		log("essential service failed: ")
		log(string(task.label[:task.label_len]))
		log("\r\n")
		halt()
	}
	load_tables(kernel_root)
	draining := prepare_retirement(task, completion)
	// Neither exit nor a synchronous fault returns to the syscall epilogue.
	// Close the running interval once, before completion can clear the slot.
	charge_exit(task, entry, monotonic_ns())
	if !draining { complete_retirement(task, completion) }
	dispatch(true)
}

charge_exit :: proc "contextless" (task: ^Task, entry, end: int) {
	exhausted := charge(task, started_ns, end)
	when TRACE_SCHEDULER {
		trace_charge(entry, end, false, exhausted)
		schedule_log.retirement.charged[int(task.state == .Draining)][int(task.frame.vector != 128)] += 1
	}
}

// A remote stop already runs on the requester's syscall allowance. Preserve
// the target's own balance for any subsequent private cleanup turns.
prepare_retirement :: proc "contextless" (task: ^Task, completion: abi.Completion) -> bool {
	detach(task)
	when abi.BULK { detach_loans(task) }
	return begin_drain(task, completion)
}

complete_retirement :: proc "contextless" (task: ^Task, completion: abi.Completion) {
	when TRACE_SCHEDULER {
		final_start := monotonic_ns()
		for &peer, i in tasks {
			if &peer == task {
				trace_expected[i], trace_request[i], trace_pending[i] = {}, {}, nil
				break
			}
		}
	}
	destroy_space(&task.space)
	for cap, i in task.caps {
		if cap.kind != .Empty && cap.kind != .Receive { close_handle(task, u64(handle_at(task, u64(i)))) }
	}
	task.caps[abi.SELF] = {}
	notify_exit(task, completion, tasks[:])
	when TRACE_SCHEDULER {
		// Diagnostic only. No task reference or second debit after retirement.
		schedule_log.retirement.completed += 1
		schedule_log.retirement.final_ns += monotonic_ns()-final_start
	}
}

notify_exit :: proc "contextless" (task: ^Task, completion: abi.Completion, peers: []Task) {
	task.state = .Exited
	task.budget = {}
	task.completion = completion
	task.caller, task.peer = nil, nil
	// The owner might still hold Control between START and MAKE_WAIT.
	// A blocked WAIT already consumed its handle and gets the result directly.
	retain := false
	for &other in peers {
		for r in ([2]^Request{&other.request,other.extra}) {
			if r == nil || r.peer != task { continue }
			if r.result.kind == .None {
				finish_request(r, .Rejected if r.ticket != 0 else .Unknown, abi.CLOSED)
			}
			r.peer = nil // Preserve completed results across peer slot reuse.
		}
		if other.caller == task { other.caller, other.abandoned = nil, true }
		if other.peer == task {
			if other.state == .Waiting {
				completion_slot(&other)^ = completion
				wake(&other, 0)
			} else if other.state == .Stopping {
				wake(&other, 0)
			} else {
				wake(&other, abi.CLOSED)
			}
		}
		invalidate(&other, task, 0, true)
		check_request(&other)
		for cap in other.caps {
			if (cap.kind == .Control || cap.kind == .Wait) && cap.target == task {
				retain = true
			}
		}
	}
	if !retain { task^ = {} }
}

hex :: proc "contextless" (value: u64) {
	digits := "0123456789abcdef"
	buf: [16]u8
	for i in 0..<16 { buf[15-i] = digits[(value>>u64(4*i))&15] }
	log(string(buf[:]))
}

@(export=ODIN_OS == .Freestanding)
trap :: proc "c" (frame: ^Frame, fx: ^Fx_State) -> ! {
	entry := monotonic_ns()
	if frame.cs & 3 == 0 {
		report_fatal(.Kernel_Exception)
		log("kernel exception vector="); hex(frame.vector)
		log(" rip="); hex(frame.rip)
		log(" error="); hex(frame.error)
		log(" cr2="); hex(fault_address())
		log("\r\n")
		halt()
	}
	task := &tasks[current]
	task.frame = frame^
	task.fx = fx^
	switch frame.vector {
	case 32, 35, 36, 48, 49, 50, 51, 52, 53, 54, 55:
		entry = service_running_interrupt(frame.vector, entry)
		exhausted := charge(task, started_ns, entry)
		when TRACE_SCHEDULER { trace_charge(entry, entry, false, exhausted) }
		dispatch(exhausted || frame.vector != 32, nil, {limited=frame.vector == 32})
	case 128:
		op, caller := frame.rax, task.caller
		result := syscall(task, entry)
		task.frame.rax = u64(result)
		// Charge even a denied call or one that already parked the caller.
		end := monotonic_ns()
		exhausted := charge(task, started_ns, end)
		when TRACE_SCHEDULER { trace_charge(entry, end, result == abi.DENIED, exhausted) }
		next: ^Task
		if ticks_per_slice != 0 && Q35_HANDOFF_NS > 0 && result == 0 && !exhausted {
			next = partner(task, op, caller)
		}
		dispatch(exhausted || task.state != .Ready, next, wait_change(task, op, caller))
	case:
		// CR2 can still refer to a different task after a non-page exception.
		address: u64
		if frame.vector == abi.PAGE_FAULT { address = fault_address() }
		finish(task, abi.Completion{
			kind=.Faulted,
			fault={vector=frame.vector, error_code=frame.error, instruction_pointer=frame.rip, address=address},
		}, entry)
	}
}

// Q35 charges up to interrupt entry. The PC clock advances only when
// the PIT is serviced, so include that tick in the interrupted turn.
// Idle has no owner and uses service_interrupt directly.
service_running_interrupt :: proc "contextless" (vector: u64, entry: int) -> int {
	if vector != 0 { service_interrupt(vector) }
	return pit_ns if ticks_per_slice == 0 else entry
}

serial_pending: bool
service_interrupt :: proc "contextless" (vector: u64) {
	when TRACE_SCHEDULER { trace_irq(vector) }
	if vector >= 48 && vector < 48+len(devices) {
		device_signal(&devices[vector-48])
		lapic(0xb0, 0)
		return
	}
	if vector == 32 && ticks_per_slice != 0 {
		alarm_ns = abi.FOREVER
		lapic(0xb0, 0)
		return
	}
	if vector == 35 {
		when abi.OFFLINE_KIT { notice_irq() }
	} else if vector == 36 { serial_pending = true }
	else { pit_ns += min(QUANTUM_NS, max(int)-pit_ns) }
	port_out(0x20, 0x20)
}
