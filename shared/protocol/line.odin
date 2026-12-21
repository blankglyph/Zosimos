package protocol

import "os:abi"

// The line grant can only replace the printable suffix entered with that
// grant since the last WRITE. A new line and its caret travel together.
LINE_EDITOR :: "os.terminal.line"
LINE_EDIT :: 19
LINE_VERSION :: 1
LINE_MAX :: 256

// Active readers may handle these keys. Ordinary single-line edits ignore them.
KEY_TAB :: 9
KEY_UP :: 0x1e
KEY_DOWN :: 0x1f
KEY_SAVE_AS :: 0x0b // Ctrl+K on serial and grid, also Ctrl+Shift+S on the grid
KEY_ESCAPE :: 0x1b
KEY_CTRL_Q :: 0x11
KEY_CTRL_R :: 0x12
KEY_CTRL_S :: 0x13
#assert(LINE_MAX+3 <= len(abi.Payload))

encode_line :: proc "contextless" (m: ^abi.Message, text: []u8, cursor: int) -> bool {
	if len(text) > LINE_MAX || cursor < 0 || cursor > len(text) { return false }
	m^ = abi.Message{op=LINE_EDIT, length=u64(3+len(text))}
	m.bytes[0], m.bytes[1], m.bytes[2] = LINE_VERSION, u8(cursor), u8(cursor>>8)
	copy(m.bytes[3:], text)
	return true
}

decode_line :: proc "contextless" (m: ^abi.Message) -> ([]u8, int, bool) {
	if m.op != LINE_EDIT || m.length < 3 || m.length > LINE_MAX+3 || m.bytes[0] != LINE_VERSION {
		return nil, 0, false
	}
	line := m.bytes[3:m.length]
	cursor := int(m.bytes[1]) | int(m.bytes[2])<<8
	if cursor > len(line) { return nil, 0, false }
	for c in line { if c < 32 || c >= 127 { return nil, 0, false } }
	return line, cursor, true
}

// Editing actions are local to the active command or editor input line.
// Return an error before changing the caller's buffer.
edit_key :: proc "contextless" (buf: []u8, size, cursor: ^int, key: u8) -> int {
	at, n := cursor^, size^
	if at < 0 || at > n || n > len(buf) { return abi.INVALID }
	switch key {
	case KEY_TAB, KEY_UP, KEY_DOWN, KEY_CTRL_Q, KEY_CTRL_R, KEY_CTRL_S, KEY_SAVE_AS, KEY_ESCAPE: return 0
	case 1: at = 0       // Home
	case 5: at = n       // End
	case 2: at = max(0, at-1)
	case 6: at = min(n, at+1)
	case 8, 127, 4:
		if key != 4 {
			if at == 0 { return 0 }
			at -= 1
		}
		if at < n {
			for i in at..<n-1 { buf[i] = buf[i+1] }
			n -= 1
		}
	case:
		if key < 32 || key >= 127 { return abi.INVALID }
		if n == len(buf) { return abi.NO_SPACE }
		for i := n; i > at; i -= 1 { buf[i] = buf[i-1] }
		buf[at] = key
		at += 1
		n += 1
	}
	cursor^, size^ = at, n
	return 0
}
