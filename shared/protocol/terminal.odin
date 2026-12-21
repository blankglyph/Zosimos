package protocol

import "os:abi"

// Private boot wiring. Only the desktop receives the window launcher.
// Its selectors are independent of the public command catalog.
WINDOW_LAUNCH :: 9
SESSION_CONTROL :: 11
SCREEN_READ :: 18
WINDOW_WIDTH :: 660
WINDOW_HEIGHT :: 344
GRID_WINDOWS :: 2
// One front and one staging image per window, packed into one region.
GRID_PIXELS :: GRID_WINDOWS * 2 * WINDOW_WIDTH * WINDOW_HEIGHT
GRID_PAGES :: (GRID_PIXELS*size_of(RGB)+abi.PAGE-1)/abi.PAGE
#assert(GRID_PAGES <= abi.PRIVATE_MAX_PAGES)

// A read-only grant reveals the layout contract, without disclosing text
// or granting access to input, editing or session control.
TERMINAL_INFO :: 8
INFO_VERSION :: 1
Terminal_Layout :: enum u8 { Grid, Flow }

layout_reply :: proc "contextless" (m: ^abi.Message, layout: Terminal_Layout) -> int {
	if m.op != TERMINAL_INFO || m.length != 1 || m.bytes[0] != INFO_VERSION {
		m.length = 0
		return abi.INVALID
	}
	m.length = 2
	m.bytes[1] = u8(layout)
	return 0
}

decode_layout :: proc "contextless" (m: ^abi.Message) -> (Terminal_Layout, bool) {
	if m.op != TERMINAL_INFO || m.length != 2 || m.bytes[0] != INFO_VERSION ||
	   m.bytes[1] > u8(Terminal_Layout.Flow) { return {}, false }
	return Terminal_Layout(m.bytes[1]), true
}

// A separate endpoint, never implied by the WRITE grant. The first
// operation exercises the split with the diagnostic ASCII line editor.
TERMINAL_EDITOR :: "os.terminal.edit"
TERMINAL_EDIT :: 7
EDIT_VERSION :: 1
Edit :: enum u8 { Erase_Previous = 1 }

// Clearing the whole grid is independent of writing or editing a line.
TERMINAL_CLEAR :: 45
CLEAR_VERSION :: 1

encode_edit :: proc "contextless" (m: ^abi.Message, action: Edit) {
	m^ = abi.Message{op=TERMINAL_EDIT, length=2}
	m.bytes[0], m.bytes[1] = EDIT_VERSION, u8(action)
}

decode_edit :: proc "contextless" (m: ^abi.Message) -> (Edit, bool) {
	if m.op != TERMINAL_EDIT || m.length != 2 || m.bytes[0] != EDIT_VERSION ||
	   m.bytes[1] != u8(Edit.Erase_Previous) { return {}, false }
	return .Erase_Previous, true
}

// Keep a valid UTF-8 string intact at the runtime's packet boundary. Raw
// sinks still receive every byte, even for non-text data or short writes.
write_size :: proc "contextless" (text: string) -> int {
	if len(text) <= MAX_WRITE { return len(text) }
	#assert(MAX_WRITE >= 4)
	for n := MAX_WRITE; n >= MAX_WRITE-3; n -= 1 {
		if text[n]&0xc0 != 0x80 { return n }
	}
	return MAX_WRITE
}
