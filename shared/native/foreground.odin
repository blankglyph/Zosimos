package native

import "os:abi"
import "os:protocol"

// The terminal only observes closure of this endpoint. No callback or
// synchronous request to the shell is needed to detect shell loss.
start_foreground :: proc "contextless" (start: int) -> int {
	lifetime := mint_endpoint(protocol.SHELL_LIFETIME)
	if lifetime < 0 { return lifetime }
	defer close(lifetime)
	handle_list()[0] = u64(lifetime)
	message()^ = abi.Message{op=protocol.SHELL_START, length=1}
	message().bytes[0] = protocol.FOREGROUND_VERSION
	return invoke(abi.SYS_CALL, start, 1, abi.REPLY_HANDLE)
}

foreground_grant :: proc "contextless" (control: int, kind: protocol.Foreground_Request, id: u64 = 0) -> int {
	reply_kind := invoke(abi.SYS_ENDPOINT_INFO, control)
	if reply_kind < 0 { return reply_kind }
	method := message().op
	if reply_kind != abi.REPLY_HANDLE || !protocol.is_foreground(method) { return abi.DENIED }
	message()^ = abi.Message{op=method, length=2}
	message().bytes[0] = protocol.FOREGROUND_VERSION
	message().bytes[1] = u8(kind)
	if kind == .Track {
		raw := transmute([8]u8)id
		copy(message().bytes[2:10], raw[:])
		message().length = 10
	}
	return invoke(abi.SYS_CALL, control, 0, abi.REPLY_HANDLE)
}

// A shell uses Begin for a new context and Resume or Recover to return
// to its own. Applications still see ordinary READ and LINE_EDIT.
foreground_pair :: proc "contextless" (control: int, action: protocol.Foreground_Request = .Begin) -> (input, line: int) {
	if action != .Begin && action != .Resume && action != .Recover && action != .Restart && action != .Rotate { return abi.INVALID, abi.INVALID }
	reader := foreground_grant(control, action)
	if reader < 0 { return reader, reader }
	editor := foreground_grant(control, .Line)
	if editor < 0 {
		close(reader)
		return editor, editor
	}
	return reader, editor
}

terminal_clear :: proc "contextless" (grant: int) -> int {
	packet := [1]u8{protocol.CLEAR_VERSION}
	return request(grant, protocol.TERMINAL_CLEAR, string(packet[:]))
}

clear_foreground :: proc "contextless" (control: int) -> int {
	grant := foreground_grant(control, .Clear)
	if grant < 0 { return grant }
	defer close(grant)
	return terminal_clear(grant)
}

// Issue one complete route. Init grants directly into an unstarted child.
// A fresh provider offers the same methods from SELF to a disconnected
// session. Neither path accepts endpoint identities from the recipient.
issue_input :: proc "contextless" (provider, slot, recipient: int, start: ^abi.Startup = nil) -> int {
	if slot < 0 || slot >= protocol.GRID_WINDOWS { return abi.INVALID }
	route := protocol.input_route(slot)
	methods := [?]u64{route.read, route.status, route.target}
	if start != nil {
		labels := [len(methods)]string{"keys", "status", "target"}
		for op, i in methods {
			dest := protocol.add_grant(start, labels[i])
			if dest < 0 { return dest }
			if rc := grant_endpoint(recipient, dest, provider, op); rc != 0 { return rc }
		}
		return 0
	}
	if provider != abi.SELF { return abi.DENIED }
	handles: [len(methods)]int
	defer { for h in handles { if h > 0 { close(h) } } }
	for op, i in methods {
		h := mint_endpoint(op)
		if h < 0 { return h }
		handles[i] = h
		handle_list()[i] = u64(h)
	}
	message()^ = abi.Message{op=protocol.SESSION_INPUT, length=1}
	message().bytes[0] = protocol.SESSION_INPUT_FRESH
	return invoke(abi.SYS_CALL, recipient, len(handles), abi.REPLY_VALUE)
}
