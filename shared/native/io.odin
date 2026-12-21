package native

import "os:abi"
import "os:protocol"

// One synchronous RPC. A successful write can accept just a prefix.
// Require a value reply so a delegated handle cannot inject a capability
// that would be mistaken for a byte count.
try_write :: proc "contextless" (output: int, text: string) -> (int, int) {
	if output < 0 { return 0, output }
	if len(text) == 0 { return 0, 0 }
	n := protocol.write_size(text)
	m := abi.Message{op=protocol.WRITE, length=u64(n)}
	copy(m.bytes[:], transmute([]u8)text[:n])
	message()^ = m
	rc := invoke(abi.SYS_CALL, output, 0, abi.REPLY_VALUE)
	if rc < 0 { return 0, rc }
	if rc == 0 || rc > n || message().length != 0 { return 0, abi.INVALID }
	return rc, 0
}

// Retry only the remaining suffix. A terminal error preserves the number
// of bytes already acknowledged, even across multiple IPC messages.
write_all :: proc "contextless" (output: int, text: string) -> (int, int) {
	done := 0
	for done < len(text) {
		n, rc := try_write(output, text[done:])
		if rc == abi.WOULD_BLOCK {
			if status := wait_any([]int{output}); status < 0 { return done, status }
			continue
		}
		if rc != 0 { return done, rc }
		done += n
	}
	return done, 0
}

write :: proc "contextless" (text: string) -> (int, int) {
	return write_all(handle(protocol.OUTPUT), text)
}

// Use on a receiver dedicated to this child's value-reply WRITE grant.
// SELF covers every grant to this task. Services with other clients must
// multiplex their own requests. Keep dst outside the IPC scratch page.
// On overflow keep answering the child until it exits, then report both
// its completion and NO_SPACE. Never acknowledge bytes we could not copy.
capture_output :: proc "contextless" (child: int, dst: []u8) -> (int, abi.Completion, int) {
	if child < 0 { return 0, {}, child }
	n, status := 0, 0
	for {
		events, rc := wait_events([]int{abi.SELF, child})
		if rc != 0 { return n, {}, rc }
		if is_closed(&events, child) { return n, {}, abi.CLOSED }
		if is_ready(&events, child) {
			result, err := wait(child)
			if err != 0 { return n, {}, err }
			return n, result, status
		}
		m, offers := receive_offers(poll=true)
		if m == nil { continue } // Revoked between observation and receive.
		accepted := abi.INVALID
		if m.op == protocol.WRITE && offers == 0 && m.length <= protocol.MAX_WRITE {
			accepted = copy(dst[n:], m.bytes[:m.length])
			if accepted < int(m.length) {
				status = abi.NO_SPACE
				if accepted == 0 { accepted = abi.NO_SPACE }
			}
			if accepted > 0 { n += accepted }
		}
		m^ = {}
		reply(accepted)
	}
}

terminal_edit :: proc "contextless" (editor: int, action: protocol.Edit) -> int {
	if editor < 0 { return editor }
	protocol.encode_edit(message(), action)
	rc := invoke(abi.SYS_CALL, editor, 0, abi.REPLY_VALUE)
	if rc < 0 { return rc }
	if rc != 0 || message().length != 0 { return abi.INVALID }
	return 0
}

terminal_layout :: proc "contextless" (info: int) -> (protocol.Terminal_Layout, int) {
	if info < 0 { return {}, info }
	m := message()
	m^ = abi.Message{op=protocol.TERMINAL_INFO, length=1}
	m.bytes[0] = protocol.INFO_VERSION
	rc := invoke(abi.SYS_CALL, info, 0, abi.REPLY_VALUE)
	if rc < 0 { return {}, rc }
	layout, ok := protocol.decode_layout(m)
	if rc != 0 || !ok { return {}, abi.INVALID }
	return layout, 0
}

// Keep the current editor and its line while dropping pending type-ahead.
fresh_input :: proc "contextless" (input: int) -> int {
	if input <= 0 { return abi.INVALID }
	m := message()
	m^ = abi.Message{op=protocol.READ, length=len(protocol.FRESH_INPUT)}
	copy(m.bytes[:], transmute([]u8)string(protocol.FRESH_INPUT))
	rc := invoke(abi.SYS_CALL, input, 0, abi.REPLY_VALUE)
	if rc < 0 { return rc }
	if rc != 0 || m.length != 0 { return abi.INVALID }
	return 0
}

// READ requests encode a capacity of 1..256 in one byte as capacity minus one.
try_read :: proc "contextless" (input: int, dst: []u8) -> (int, int) {
	if input < 0 { return 0, input }
	if len(dst) == 0 { return 0, 0 }
	n := min(len(dst), protocol.MAX_READ)
	m := message()
	m^ = abi.Message{op=protocol.READ, length=1}
	m.bytes[0] = u8(n-1)
	rc := invoke(abi.SYS_CALL, input, 0, abi.REPLY_VALUE)
	if rc < 0 { return 0, rc }
	if rc != 0 || m.length == 0 || m.length > u64(n) { return 0, abi.INVALID }
	return copy(dst, m.bytes[:m.length]), 0
}

// Wait for some data. Never wait for the caller's entire buffer to fill.
read :: proc "contextless" (input: int, dst: []u8) -> (int, int) {
	for {
		n, rc := try_read(input, dst)
		if rc != abi.WOULD_BLOCK { return n, rc }
		if status := wait_any([]int{input}); status < 0 { return 0, status }
	}
}

read_byte :: proc "contextless" (input: int) -> (u8, int) {
	buf: [1]u8
	_, rc := read(input, buf[:])
	return buf[0], rc
}

// Keep command parsing in the shell. The graphical session sees only the
// current printable line and cursor, never control bytes written as text.
edit_line :: proc "contextless" (editor: int, buf: []u8, size, cursor: ^int, key: u8) -> int {
	if rc := protocol.edit_key(buf, size, cursor, key); rc != 0 { return rc }
	return replace_line(editor, buf[:size^], cursor^)
}

replace_line :: proc "contextless" (editor: int, text: []u8, cursor: int) -> int {
	if !protocol.encode_line(message(), text, cursor) { return abi.INVALID }
	rc := invoke(abi.SYS_CALL, editor, 0, abi.REPLY_VALUE)
	if rc < 0 { return rc }
	if rc != 0 || message().length != 0 { return abi.INVALID }
	return 0
}
