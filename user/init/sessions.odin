package init

import "os:abi"
import rt "os:native"
import "os:protocol"

// A session owns its text, draft and foreground grants. A dead owner
// cannot be replaced by retrying its shell. Keep its reservation and
// publish a one-use offer only after retiring the exact old processes.
session_attempts: [protocol.GRID_WINDOWS]u64
shell_access: [protocol.GRID_WINDOWS]int

release_shell_access :: proc "contextless" (i: int) {
	if shell_access[i] > 0 {
		rt.close(shell_access[i])
		shell_access[i] = 0
	}
}

offer_session :: proc "contextless" (i: int) {
	if session_attempts[i] == max(u64) { return }
	session_attempts[i] += 1
	if rt.set_ready(protocol.SHELL_RECOVERY, true) != 0 { rt.exit(1) }
}

// WAIT_ANY observed the retained exit. Termination is synchronous and
// the shell's separate wait is still required before issuing new grants.
collect_session :: proc "contextless" (i: int) {
	wait := rt.invoke(abi.SYS_MAKE_WAIT, grid.sessions[i])
	result, rc := rt.wait(wait)
	if rc != 0 || result.kind == .None { rt.exit(1) }
	grid.sessions[i] = 0
	for op in ([3]u64{protocol.session_log(i), protocol.CANCEL_FIRST+u64(i), protocol.COMMAND_FIRST+u64(i)}) {
		if rt.revoke(op) != 0 { rt.exit(1) }
	}
	logs[i] = {}
	if rt.set_ready(protocol.session_log(i), false) != 0 { rt.exit(1) }
	stop_command(&commands[i])
	if commands[i].row.id != 0 { rt.exit(1) }
	if shell_access[i] > 0 {
		status := rt.invoke(abi.SYS_TERMINATE, shell_access[i])
		if status != 0 && status != abi.CLOSED { rt.exit(1) }
		release_shell_access(i)
	}
	if shells[i].wait > 0 {
		completion, err := rt.wait(shells[i].wait)
		if err != 0 || completion.kind == .None { rt.exit(1) }
	}
	shells[i] = {}
	if shell_outputs[i] > 0 { rt.close(shell_outputs[i]); shell_outputs[i] = 0 }
	offer_session(i)
}

valid_renewal :: proc "contextless" (p: protocol.Session_Request, token: u64, live: bool) -> bool {
	return p.version == protocol.SESSION_VERSION && p.slot < protocol.GRID_WINDOWS &&
	       p.attempt != 0 && p.attempt == token && p.snapshot == u8(live)
}

renew_session :: proc "contextless" (m: ^abi.Message, count: int) -> int {
	request: protocol.Session_Request
	if count != 0 || m.length != size_of(request) { return abi.INVALID }
	copy((cast(^[size_of(request)]u8)&request)[:], m.bytes[:m.length])
	i := int(request.slot)
	if i >= len(grid.sessions) || stopped != .None || restoring ||
	   !valid_renewal(request, session_attempts[i], grid.sessions[i] > 0) { return abi.DENIED }
	if request.snapshot == 1 {
		return rt.invoke(abi.SYS_CONTROL_ENDPOINT, grid.sessions[i], protocol.SCREEN_READ)
	}
	if grid.input <= 0 || !room_for_routes(2) || session_attempts[i] == max(u64) {
		offer_session(i)
		return abi.NO_SPACE
	}
	child := launch_role("grid", "fresh-terminal", .Terminal, SESSION_KEY+i, i)
	if child <= 0 {
		offer_session(i)
		return child
	}
	// The control is the lifetime watch, including for an immediate
	// exit. A successor desktop can always obtain both grants at boot.
	grid.sessions[i] = child
	output := rt.invoke(abi.SYS_CONTROL_ENDPOINT, child, protocol.WRITE)
	if output <= 0 { return abi.CLOSED }
	shell_outputs[i] = output
	return rt.invoke(abi.SYS_CONTROL_ENDPOINT, child, protocol.SESSION_CONTROL)
}
