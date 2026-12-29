package init

import "os:abi"
import rt "os:native"
import "os:protocol"

// One slot per monitored service. A new instance cannot overwrite a
// pending completion, even if the desktop is absent.
Monitor :: struct {
	wait: int,
	instance: u64,
	failures: int,
	pending: protocol.Exit_Report,
}
input_service, scene_service: Monitor

monitor :: proc "contextless" (service: ^Monitor, wait: int) {
	if service.wait != 0 || service.pending.instance != 0 || service.instance == max(u64) || wait <= 0 { rt.exit(1) }
	service.instance += 1
	service.wait = wait
}

collect :: proc "contextless" (service: ^Monitor, events: int, op: u64) {
	if !rt.ready(events, service.wait) { return }
	when #config(SCHEDULER_TEST, false) {
		if logs[0].queued != len(logs[0].messages) { rt.exit(1) }
	}
	wait := service.wait
	when abi.OFFLINE_KIT {
		if op == protocol.SCENE_EXIT && client_grid {
			wait = rt.invoke(abi.SYS_MAKE_WAIT, wait)
		}
	}
	if op == protocol.INPUT_EXIT && grid.input > 0 {
		when abi.OFFLINE_KIT { if rt.revoke(protocol.POINT_SPARE) != 0 { rt.exit(1) } }
		wait = rt.invoke(abi.SYS_MAKE_WAIT, grid.input)
		grid.input = 0
	}
	result, rc := rt.wait(wait)
	if rc != 0 || result.kind == .None { rt.exit(1) }
	service.wait = 0
	service.pending = {service.instance, result}
	if rt.set_ready(op, true) != 0 { rt.exit(1) }
	// Losing the input service can also mean the keyboard driver died.
	// Recheck the exact grant without allocating another endpoint.
	when abi.OFFLINE_KIT {
		if grid.keyboard > 0 && op == protocol.INPUT_EXIT && !driver_active(grid.keyboard,keyboard_slot()) {
			events, status := rt.wait_events([]int{grid.keyboard},0)
			if status == 0 && rt.is_ready(&events,grid.keyboard) { keyboard_exited() }
			else { stop_grid(.Keyboard) }
			return
		}
		if op == protocol.INPUT_EXIT && result.kind == .Exited && result.exit_code == protocol.KEY_OVERDUE &&
		   stopped == .None && grid.keyboard > 0 && display_watch > 0 {
			// This exact service's exit already revoked all its routes.
			// Park is an independent operation with a separate deadline.
			key_check = grid.keyboard
			stop_grid(.Input)
			return
		}
	} else {
		if grid.keyboard > 0 && op == protocol.INPUT_EXIT && !driver_active(grid.keyboard, abi.KEYBOARD_SLOT) {
			rt.close(grid.keyboard)
			grid.keyboard = 0
			retire(INPUT_KEY)
			stop_grid(.Keyboard)
			return
		}
	}
	// Closing the other roles for a clean takeover neither spends nor
	// replenishes their automatic retry budgets. Instance IDs still grow.
	if grid.display == 0 || stopped != .None { return }
	if !restoring && service.failures <= SERVICE_RESTARTS { service.failures += 1 }
	if restoring || service.failures > SERVICE_RESTARTS {
		stop_grid(.Scene if op == protocol.SCENE_EXIT else .Input)
	}
}

// Instance zero is reserved for creating the first scene. A retry may
// consume only the outstanding report for its own role, exactly once.
SERVICE_RESTARTS :: 3
replacement_status :: proc "contextless" (service: Monitor, id: u64, scene: bool, manual := false) -> int {
	if service.wait != 0 { return abi.BUSY }
	if id != service.instance || id != service.pending.instance || id == 0 && !scene { return abi.DENIED }
	if id == max(u64) || service.failures > SERVICE_RESTARTS && !manual { return abi.NO_SPACE }
	return 0
}

service_request :: proc "contextless" (m: ^abi.Message, count: int) -> int {
	if count != 0 { return abi.INVALID }
	if stopped != .None { return abi.CLOSED }
	if m.op == protocol.SCENE_FOCUS {
		if m.length != 0 { return abi.INVALID }
		if grid.input <= 0 { return abi.CLOSED }
		return rt.invoke(abi.SYS_CONTROL_ENDPOINT, grid.input, protocol.INPUT_FOCUS)
	}
	id: u64
	if m.length != size_of(id) { return abi.INVALID }
	copy((cast(^[8]u8)&id)[:], m.bytes[:8])
	scene := m.op == protocol.REPLACE_SCENE
	service := &scene_service if scene else &input_service
	if rc := replacement_status(service^, id, scene, restoring); rc != 0 { return rc }

	when #config(LIMIT_TEST, false) {
		if id == 1 { check_monitor_pressure(service, scene) }
	}
	h := start_monitored(service, scene, id)
	if h <= 0 && restoring { stop_grid(.Scene if scene else .Input) }
	return h
}

// The exit watch uses the control slot, either directly or converted
// to a wait. Prove room for routes and the outgoing copy before START.
// No other request can allocate an init handle in this dispatch.
// Each terminal needs an output root and a command monitor. Keep the
// scene endpoint and two temporary slots for the recovery exchange.
GRID_ROUTES :: 2*protocol.GRID_WINDOWS + 1 + 2

room_for_routes :: proc "contextless" (count: int) -> bool {
	slots: [GRID_ROUTES+2]int
	if count < 1 || count > len(slots) { return false }
	defer { for h in slots { if h > 0 { rt.close(h) } } }
	for &h in slots[:count] {
		for {
			h = rt.mint_endpoint(0)
			if h <= 0 { return false }
			if h/abi.HANDLE_COUNT < max(int)/abi.HANDLE_COUNT { break }
			rt.close(h) // Retire the final generation instead of counting it.
		}
	}
	return true
}

// The supervisor has accepted one request. No other factory dispatch
// can spend these slots before this one returns. A pointer consultation
// is the only live two-handle loan. The keyboard match runs after Drain.
can_pause_match :: proc "contextless" (role, request: int) -> bool {
	return request > 0 && role == abi.SPARE_POINTER
}

// Consultation has no side effect. Only a cancelled, unanswered
// consultation is eligible for a fresh try. Never retry a late reply.
retry_consultation :: proc "contextless" (role: int, pause, expired: bool, result: abi.Request_Result) -> bool {
	return pause && !expired && role == abi.SPARE_POINTER && result.value == abi.CANCELLED &&
	       (result.kind == .Rejected || result.kind == .Unknown)
}

secure_routes :: proc "contextless" (count: int) -> bool {
	if room_for_routes(count) { return true }
	when abi.OFFLINE_KIT {
		if can_pause_match(matching.role,matching.request) {
			// COLLECT can write a winning reply into our current IPC page.
			saved := rt.message()^
			finish_match(nil)
			rt.message()^ = saved
			return room_for_routes(count)
		}
	}
	return false
}

// Reconstruct the minimum at each persistent ordinary acquisition.
// A missing session or scene must still be able to recreate its root.
// Once the optional child exists the next admission sees its real slot.
construction_routes :: proc "contextless" (outputs, commands_in_use: int, scene, pointer_due: bool) -> int {
	return 1 + 2 + 2*protocol.GRID_WINDOWS-outputs-commands_in_use + int(!scene) + int(pointer_due)
}

when abi.OFFLINE_KIT {
	secure_construction :: proc "contextless" () -> bool {
		outputs, jobs := 0,0
		for h in shell_outputs { outputs += int(h > 0) }
		for c in commands { jobs += int(c.row.id != 0) }
		point := grid.pointer == 0 && !spare_point.spent && has_standby(abi.SPARE_POINTER)
		return secure_routes(construction_routes(outputs,jobs,grid.scene > 0,point))
	}
}

start_monitored :: proc "contextless" (service: ^Monitor, scene: bool, id: u64) -> int {
	if !secure_routes(2 if scene else 1) { return abi.NO_SPACE }
	child: int
	if scene {
		when #config(MEMORY_TEST, false) { pressure_scene(id) }
		child = launch_role("grid", "scene", .Scene, SCENE_KEY)
		if child <= 0 { return child }
		grid.scene = rt.invoke(abi.SYS_CONTROL_ENDPOINT, child, protocol.SESSION_CONTROL, 1)
	} else {
		child = launch_role("grid", "input", .Input, INPUT_KEY)
		if child <= 0 { return child }
		grid.input = child
	}
	// No intervening receive. Even if the caller disappears before the
	// reply, the next desktop inherits the new root and the new monitor.
	// As for input, retain the exact service control until collection.
	// Only a bound launch can obtain a content endpoint from it.
	control := !scene
	when abi.OFFLINE_KIT { control = control || client_grid }
	wait := child if control else rt.invoke(abi.SYS_MAKE_WAIT, child)
	service.pending = {}
	monitor(service, wait)
	op: u64 = protocol.SCENE_EXIT if scene else protocol.INPUT_EXIT
	if rt.set_ready(op, false) != 0 { rt.exit(1) }
	if !scene { return rt.invoke(abi.SYS_CONTROL_ENDPOINT, child, protocol.INPUT_ACTION) }
	if grid.scene <= 0 { return abi.CLOSED }
	return rt.duplicate(grid.scene)
}

// One literal per automatic attempt plus the final notice. Each manual
// attempt requires the previous batch to have been read in full.
// A stalled terminal cannot fill its sibling's queue or clear its readiness.
Log :: struct {
	messages: [SHELL_RESTARTS+2]string,
	head, queued: int,
}
logs: [protocol.GRID_WINDOWS]Log

report :: proc "contextless" (slot: int, text: string) {
	log := &logs[slot]
	if log.queued >= len(log.messages) || len(text) > protocol.LOG_LIMIT { rt.exit(1) }
	log.messages[(log.head+log.queued)%len(log.messages)] = text
	log.queued += 1
	if rt.set_ready(protocol.session_log(slot), true) != 0 { rt.exit(1) }
}

read_report :: proc "contextless" (m: ^abi.Message, count: int) {
	if count != 0 { rt.reply(abi.INVALID); return }
	if m.op == protocol.INIT_LOG || m.op == protocol.SECOND_LOG {
		if m.length != 0 { rt.reply(abi.INVALID); return }
		slot := 0 if m.op == protocol.INIT_LOG else 1
		log := &logs[slot]
		if log.queued == 0 { rt.reply(abi.WOULD_BLOCK); return }
		line := log.messages[log.head]
		m.length = u64(copy(m.bytes[:], transmute([]u8)line))
		log.head = (log.head+1)%len(log.messages)
		log.queued -= 1
		if log.queued == 0 {
			if rt.set_ready(m.op, false) != 0 { rt.exit(1) }
			if shells[slot].manual && rt.set_ready(protocol.SHELL_RECOVERY, true) != 0 { rt.exit(1) }
		}
		rt.reply(0)
		return
	}
	service := &input_service if m.op == protocol.INPUT_EXIT else &scene_service
	// On the grid, only a successful replacement acknowledges the exit.
	if grid.display > 0 && m.length != 0 { rt.reply(abi.DENIED); return }
	when #config(SCHEDULER_TEST, false) {
		if logs[0].queued != len(logs[0].messages) { rt.exit(1) }
	}
	rc := protocol.exit_request(&service.pending, m)
	if rc == 0 && service.pending.instance == 0 && rt.set_ready(m.op, false) != 0 { rt.exit(1) }
	rt.reply(rc)
}

// The desktop reads both slots atomically. A replacement desktop can
// reconstruct the same offer even after the first reader acknowledged it.
shell_offer :: proc "contextless" (r: Retry, queued: int) -> u64 {
	if !r.manual || queued != 0 || r.wait != 0 || r.due != 0 ||
	   r.attempts <= SHELL_RESTARTS || r.attempts == max(int) { return 0 }
	return u64(r.attempts)
}

accept_shell_retry :: proc "contextless" (r: ^Retry, queued: int, attempt: u64) -> int {
	if attempt == 0 || shell_offer(r^, queued) != attempt { return abi.DENIED }
	// Consume before replying. Launch on the next supervision pass,
	// without replenishing the automatic budget or waiting for idle.
	r.manual = false
	r.due = 1
	return 0
}

shell_recovery :: proc "contextless" (m: ^abi.Message, count: int) -> int {
	if count != 0 || m.length == 0 || m.bytes[0] != protocol.SHELL_RECOVERY_VERSION { return abi.INVALID }
	if m.length == 1 {
		offers: protocol.Recovery_Offers
		for r, i in shells {
			if grid.sessions[i] > 0 { offers.shells[i] = shell_offer(r, logs[i].queued) }
			else if r.wait == 0 { offers.sessions[i] = session_attempts[i] }
		}
		m.length = size_of(offers)
		copy(m.bytes[:], (cast(^[size_of(offers)]u8)&offers)[:])
		if rt.set_ready(protocol.SHELL_RECOVERY, false) != 0 { rt.exit(1) }
		return 0
	}
	request: protocol.Shell_Retry
	if m.length != size_of(request) { return abi.INVALID }
	copy((cast(^[size_of(request)]u8)&request)[:], m.bytes[:m.length])
	m.length = 0
	i := int(request.slot)
	if i >= len(shells) { return abi.INVALID }
	if stopped != .None || grid.sessions[i] <= 0 { return abi.CLOSED }
	return accept_shell_retry(&shells[i], logs[i].queued, request.attempt)
}
