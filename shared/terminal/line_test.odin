#+build !freestanding
package terminal_io

import "core:testing"
import "os:abi"
import "os:protocol"

@(test)
clear_resets_grid_once_and_keeps_queued_input :: proc(t: ^testing.T) {
	doc := Text_Buffer{revision=1, columns=8, rows=3}
	input: Queue
	push(&input, 'x')
	m := text_request("wrapped prompt> ")
	session_request(&doc, &input, &m)
	protocol.encode_line(&m, []u8{'a', 'b'}, 1)
	session_request(&doc, &input, &m)
	testing.expect(t, doc.row > 0 && doc.cursor_back == 1 && doc.edit_length == 2)
	revision := doc.revision
	for i in 0..<2 {
		m = abi.Message{op=protocol.TERMINAL_CLEAR, length=1}
		m.bytes[0] = protocol.CLEAR_VERSION
		rc, changed := session_request(&doc, &input, &m)
		testing.expect(t, rc == 0 && changed == (i == 0) && m.length == 0)
		testing.expect(t, doc == Text_Buffer{revision=revision+1, columns=8, rows=3})
	}
	testing.expect(t, input.count == 1 && pop(&input) == 'x')
}

@(test)
rejected_clear_preserves_live_text :: proc(t: ^testing.T) {
	input: Queue
	for i in 0..<5 {
		doc := Text_Buffer{columns=8, rows=3}
		write_text(&doc, "keep")
		m := abi.Message{op=protocol.TERMINAL_CLEAR, length=1}
		m.bytes[0] = protocol.CLEAR_VERSION
		want := abi.INVALID
		switch i {
		case 0: m.length = 0
		case 1: m.length = 2
		case 2: m.bytes[0] += 1
		case 3: doc.layout = .Flow
		case 4: doc.revision = max(u64); want = abi.NO_SPACE
		}
		before := doc
		rc, changed := session_request(&doc, &input, &m)
		testing.expect(t, rc == want && !changed && m.length == 0 && doc == before)
	}
}

@(test)
editable_suffix_preserves_prompt_and_cursor_across_wraps :: proc(t: ^testing.T) {
	doc := Text_Buffer{columns=44, rows=8}
	input: Queue
	m := text_request("a\nb\nc\nd\ne\nf\ng\nzosimos> ")
	session_request(&doc, &input, &m)
	buf: [256]u8
	for &c in buf { c = 'x' }
	testing.expect(t, protocol.encode_line(&m, buf[:], 0))
	status, changed := session_request(&doc, &input, &m)
	testing.expect(t, status == 0 && changed && doc.cursor_back == 256)
	x, y, ok := line_position(doc.lines[:], doc.column, doc.row, doc.cursor_back)
	testing.expect(t, ok && x == 9 && y == 1)
	testing.expect(t, protocol.encode_line(&m, buf[:], 256))
	session_request(&doc, &input, &m)
	testing.expect(t, doc.cursor_back == 0 && doc.row == 7 && doc.column == 1)
	testing.expect(t, protocol.encode_line(&m, nil, 0))
	session_request(&doc, &input, &m)
	testing.expect(t, doc.row == 1 && row_text(&doc.lines[1]) == "zosimos> ")
}

@(test)
invalid_edits_cannot_change_output_or_escape_the_line :: proc(t: ^testing.T) {
	doc := Text_Buffer{columns=8, rows=2}
	input: Queue
	m := text_request("prefix> ")
	session_request(&doc, &input, &m)
	testing.expect(t, protocol.encode_line(&m, []u8{'a','b'}, 1))
	session_request(&doc, &input, &m)
	before := doc
	for i in 0..<5 {
		protocol.encode_line(&m, []u8{'x'}, 1)
		switch i {
		case 0: m.bytes[0] += 1
		case 1: m.bytes[1] = 2
		case 2: m.bytes[3] = 27
		case 3: m.length = 2
		case 4: m.length = 260
		}
		rc, changed := session_request(&doc, &input, &m)
		testing.expect(t, rc == abi.INVALID && !changed && doc == before)
	}
	m = text_request("!")
	session_request(&doc, &input, &m)
	protocol.encode_line(&m, []u8{'z'}, 0)
	session_request(&doc, &input, &m)
	testing.expect(t, row_text(&doc.lines[0]) == "prefix> " && row_text(&doc.lines[1]) == "ab!z")
}

@(test)
editing_boundaries_and_overflow :: proc(t: ^testing.T) {
	buf: [3]u8
	n, at: int
	for c in ([]u8{'a','c',2,'b'}) { testing.expect(t, protocol.edit_key(buf[:], &n, &at, c) == 0) }
	for c in ([]u8{protocol.KEY_CTRL_Q, protocol.KEY_CTRL_R, protocol.KEY_CTRL_S}) {
		testing.expect(t, protocol.edit_key(buf[:], &n, &at, c) == 0)
	}
	testing.expect(t, string(buf[:n]) == "abc" && at == 2)
	testing.expect(t, protocol.edit_key(buf[:], &n, &at, 'x') == abi.NO_SPACE && at == 2 && n == 3)
	for c in ([]u8{1,8,6,4,5,4}) { testing.expect(t, protocol.edit_key(buf[:], &n, &at, c) == 0) }
	testing.expect(t, string(buf[:n]) == "ac" && at == 2)
}
