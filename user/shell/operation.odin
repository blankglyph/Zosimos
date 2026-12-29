package shell

import "os:abi"
import rt "os:native"
import "os:protocol"
import fs "os:storage"

// A shell has one synchronous foreground activity. The ticket guards
// preparation and authorizes one launch. The terminal binding spans both.
Operation :: struct {
	ticket, watch: int,
	picker_guard: int,
}
operation: Operation

begin_operation :: proc "contextless" (name: string) -> int {
	if foreground <= 0 { return 0 }
	if operation.ticket != 0 { return abi.BUSY }
	ticket, id := rt.begin_command(command_launcher, name)
	if ticket < 0 { return ticket }
	watch := rt.foreground_grant(foreground, .Track, id)
	if watch < 0 { rt.close(ticket); return watch }
	operation = {ticket=ticket, watch=watch}
	return 0
}

execution :: proc "contextless" () -> int {
	if foreground <= 0 { return launcher }
	return operation.ticket if operation.ticket > 0 else abi.DENIED
}

// DISARM serializes against a control key already being processed. An
// accepted launch consumes its ticket even on construction failure.
end_operation :: proc "contextless" (consumed := false) -> bool {
	if operation.ticket == 0 { return false }
	if rt.request(operation.watch, protocol.DISARM, "") != 0 { rt.exit(1) }
	rt.close(operation.watch)
	cancelled := !consumed && rt.invoke(abi.SYS_ENDPOINT_INFO, operation.ticket) == abi.CLOSED
	rt.close(operation.ticket)
	operation = {}
	return cancelled
}

finish_preparation :: proc "contextless" (rc: int) {
	asked := foreground > 0 && keyboard == 0 // The shell read an answer itself.
	cancelled := end_operation()
	if asked { activate(.Resume) } else if cancelled { activate(.Restart) }
	if cancelled {
		print("Command cancelled before launch.\r\n")
	} else if rc < 0 { report_storage(rc) }
}

// Once the launch ticket is consumed, picker lookups are guarded by
// the live editor. The picker cannot authorize another launch.
path_guard :: proc "contextless" () -> int {
	if operation.picker_guard > 0 { return operation.picker_guard }
	return operation.ticket
}

open_object :: proc "contextless" (parent: int, action: fs.Action, key := "", write := false) -> int {
	return fs.open(parent, action, key, write, path_guard())
}

// The helper has no terminal or output. It can only prepare a private
// image. The shell retains the one-use execution ticket and the wait.
prepare_application :: proc "contextless" (prepare: int, name: string) -> int {
	m := rt.message()
	m^ = {op=protocol.PREPARE_INSTALLED, length=u64(1+len(name))}
	m.bytes[0] = protocol.LOAD_VERSION
	copy(m.bytes[1:], transmute([]u8)name)
	rt.handle_list()[0] = u64(operation.ticket)
	worker := rt.invoke(abi.SYS_CALL, prepare, 1, abi.REPLY_HANDLE)
	rc := worker
	if worker > 0 {
		result, status := rt.wait(worker)
		if status != 0 { rt.close(worker); return protocol.LOAD_FAILED }
		if result.kind != .Exited { return protocol.LOAD_FAILED }
		rc = result.exit_code
	}
	if rt.invoke(abi.SYS_ENDPOINT_INFO, operation.ticket) == abi.CLOSED { return abi.CLOSED }
	if worker > 0 && protocol.abi_requirement(rc) != 0 { return rc }
	switch rc {
	case 0, abi.DENIED, abi.NOT_FOUND, abi.NO_SPACE, abi.BUSY, fs.NEWER_APP, fs.RECORDED_WINDOW, protocol.LOAD_DESKTOP: return rc
	case fs.CONFLICT: return protocol.LOAD_CHANGED
	case fs.IO, fs.OFFLINE, abi.CLOSED: return protocol.LOAD_OFFLINE
	}
	return protocol.LOAD_FAILED
}
