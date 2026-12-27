package terminal_io

import "core:unicode/utf8"
import "os:abi"
import "os:protocol"

// One revision per committed change, even while no view is attached.
// Only the session can change the grid outside a writer request.
commit_text :: proc "contextless" (doc, staged: ^Text_Buffer, result: int) -> (int, bool) {
	if staged.history.back > 0 && history_room(staged) == 0 {
		staged.history.back, staged.history.clipped = 0, false
	}
	changed := doc.history != staged.history ||
	           !same_content(doc, staged.lines[:], staged.column, staged.row, staged.cursor_back)
	if changed {
		if doc.revision == max(u64) { return abi.NO_SPACE, false }
		staged.revision += 1
	}
	doc^ = staged^
	return result, changed
}

// Foreground handoff ends editing authority even when the cursor was
// already at the output tail. Only a cursor move changes the snapshot.
finish_edit :: proc "contextless" (doc: ^Text_Buffer) -> (int, bool) {
	doc.edit_length = 0
	if doc.cursor_back == 0 { return 0, false }
	if doc.revision == max(u64) { return abi.NO_SPACE, false }
	doc.cursor_back = 0
	doc.revision += 1
	return 0, true
}

// Each accepted WRITE contains complete UTF-8. No decoder state can leak
// from one writer into a subsequent writer's request on the same endpoint.
session_request :: proc "contextless" (doc: ^Text_Buffer, input: ^Queue, m: ^abi.Message) -> (status: int, changed: bool) {
	switch m.op {
	case protocol.TERMINAL_INFO:
		return protocol.layout_reply(m, doc.layout), false
	case protocol.READ:
		return serve_read(input, m), false
	case protocol.WRITE, protocol.LINE_EDIT, protocol.TERMINAL_EDIT, protocol.TERMINAL_CLEAR:
		size := m.length
		staged: Text_Buffer
		if m.op == protocol.TERMINAL_CLEAR {
			m.length = 0
			if size != 1 || m.bytes[0] != protocol.CLEAR_VERSION || doc.layout != .Grid {
				return abi.INVALID, false
			}
			staged.revision, staged.layout = doc.revision, doc.layout
			staged.columns, staged.rows = doc.columns, doc.rows
			staged.history.enabled = doc.history.enabled
			return commit_text(doc, &staged, 0)
		}
		staged = doc^
		if m.op == protocol.TERMINAL_EDIT {
			action, ok := protocol.decode_edit(m)
			m.length = 0
			if !ok || action != .Erase_Previous { return abi.INVALID, false }
			staged.edit_length, staged.cursor_back = 0, 0
			erase_previous(&staged)
			return commit_text(doc, &staged, 0)
		}
		if m.op == protocol.LINE_EDIT {
			text, cursor, ok := protocol.decode_line(m)
			m.length = 0
			if !ok || doc.layout != .Grid { return abi.INVALID, false }
			if !replace_line(&staged, text, cursor) { return abi.NO_SPACE, false }
			return commit_text(doc, &staged, 0)
		}
		m.length = 0
		if size > protocol.MAX_WRITE || !utf8.valid_string(string(m.bytes[:size])) { return abi.INVALID, false }
		if size == 0 { return 0, false }
		staged.edit_length, staged.cursor_back = 0, 0
		if !append_text(&staged, m.bytes[:size]) { return abi.NO_SPACE, false }
		return commit_text(doc, &staged, int(size))
	}
	m.length = 0
	return abi.INVALID, false
}
