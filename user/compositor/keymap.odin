package compositor

import "base:intrinsics"
import "os:protocol"

// Single US layout for the input service. The service checks the
// generation before translation. Unmapped combinations stay inert.
Keymap :: struct {
	held: [128]bool,
	caps: bool,
}

translate :: proc "contextless" (k: ^Keymap, event: protocol.Key) -> u8 {
	code := event.code
	if code >= len(k.held) || event.value > 2 { return 0 }
	if event.value == 0 { k.held[code] = false; return 0 }
	if (event.value == 2) != k.held[code] { return 0 }
	k.held[code] = true
	if code == 58 {
		if event.value == 1 { k.caps = !k.caps }
		return 0
	}
	if k.held[56] || k.held[100] { return 0 } // Alt
	shift := k.held[42] || k.held[54]
	ctrl := k.held[29] || k.held[97]
	if ctrl {
		if event.value != 1 { return 0 }
		when #config(SERVICE_TEST, false) || #config(SESSION_TEST, false) {
			if code == 23 { intrinsics.trap() } // Ctrl+I kills the input task.
		}
		switch code {
		case 2, 3: return u8(0xf1+code-2) // Ctrl+1, Ctrl+2, desktop only
		case 16: return protocol.KEY_CTRL_Q
		case 19: return protocol.KEY_CTRL_R
		case 31: return protocol.KEY_SAVE_AS if shift else protocol.KEY_CTRL_S
		case 37: return protocol.KEY_SAVE_AS
		case 46: return 0x03 // Ctrl+C cancels the current command
		case 27: return 0x1d // Ctrl+] switches focus
		case 28, 96: return 0x0e // Ctrl+Enter opens a terminal
		case 17: return 0x17 // Ctrl+W closes the focused view
		case 20: return 0x14 // Ctrl+T replaces the view
		case: return 0
		}
	}
	switch code {
	case 1: return protocol.KEY_ESCAPE
	case 14: return 8
	case 15: return protocol.KEY_TAB if !shift else 0
	case 28, 96: return 13
	case 57: return ' '
	case 102: return 1  // Home
	case 103: return protocol.KEY_UP
	case 108: return protocol.KEY_DOWN
	case 105: return 2  // Left
	case 111: return 4  // Delete
	case 107: return 5  // End
	case 106: return 6  // Right
	}
	rows := [?]struct { start: u16, plain, upper: string }{
		{2, "1234567890-=", "!@#$%^&*()_+"},
		{16, "qwertyuiop[]", "QWERTYUIOP{}"},
		{30, "asdfghjkl;'\x60", "ASDFGHJKL:\"~"},
		{43, "\\zxcvbnm,./", "|ZXCVBNM<>?"},
	}
	for row in rows {
		if code < row.start || int(code-row.start) >= len(row.plain) { continue }
		i := code-row.start
		c := row.plain[i]
		upper := shift != (k.caps && c >= 'a' && c <= 'z')
		return row.upper[i] if upper else c
	}
	return 0
}

key_modifiers :: proc "contextless" (k: ^Keymap) -> u8 {
	return u8(k.held[42] || k.held[54])*protocol.KEY_SHIFT | u8(k.held[29] || k.held[97])*protocol.KEY_CONTROL
}

// Only for the extended application route. Keep all desktop chords and
// the existing Save, Save As, Q and R codes. Ctrl+C on a terminal remains
// an out-of-band interrupt. Modifier state belongs to each physical tap.
window_symbol :: proc "contextless" (k: ^Keymap, code: u16, key: u8) -> u8 {
	if k.held[56] || k.held[100] { return key }
	if key_modifiers(k) & protocol.KEY_CONTROL != 0 {
		switch code {
		case 30: return 'a'
		case 46: return 'c'
		case 33: return 'f'
		case 49: return 'n'
		case 24: return 'o'
		case 47: return 'v'
		case 45: return 'x'
		case 21: return 'y'
		case 44: return 'z'
		case 102: return 1
		case 103: return protocol.KEY_UP
		case 105: return 2
		case 106: return 6
		case 107: return 5
		case 108: return protocol.KEY_DOWN
		}
	}
	switch code {
	case 15: return protocol.KEY_TAB
	case 104: return protocol.KEY_PAGE_UP
	case 109: return protocol.KEY_PAGE_DOWN
	}
	return key
}
