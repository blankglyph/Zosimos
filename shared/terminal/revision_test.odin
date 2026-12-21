#+build !freestanding
package terminal_io

import "core:testing"
import "os:abi"
import "os:protocol"

@(test)
only_committed_screen_changes_advance_the_revision :: proc(t: ^testing.T) {
	doc := Text_Buffer{revision=1, columns=4, rows=3}
	input: Queue
	m: abi.Message
	testing.expect(t, write_text(&doc, "> ") == 2 && doc.revision == 2)
	for cursor, i in ([4]int{3, 3, 1, 1}) {
		testing.expect(t, protocol.encode_line(&m, []u8{'a','b','c'}, cursor))
		rc, changed := session_request(&doc, &input, &m)
		testing.expect(t, rc == 0 && changed == (i%2 == 0))
		testing.expect(t, doc.revision == 3+u64(i/2) && doc.lines[1].continued)
	}
	// Same length, wrap and caret. Only the original text differs.
	testing.expect(t, protocol.encode_line(&m, []u8{'x','b','c'}, 1))
	edited, dirty := session_request(&doc, &input, &m)
	testing.expect(t, edited == 0 && dirty && doc.revision == 5)
	// A reader handoff moves the caret while preserving all rows.
	before := doc.lines
	rc, changed := finish_edit(&doc)
	testing.expect(t, rc == 0 && changed && doc.revision == 6 && doc.lines == before)
	testing.expect(t, doc.edit_length == 0 && doc.cursor_back == 0)
	rc, changed = finish_edit(&doc)
	testing.expect(t, rc == 0 && !changed && doc.revision == 6)
	protocol.encode_edit(&m, .Erase_Previous)
	rc, changed = session_request(&doc, &input, &m)
	testing.expect(t, rc == 0 && changed && doc.revision == 7 && doc.row == 0)
	testing.expect(t, protocol.encode_line(&m, []u8{'d'}, 1))
	rc, changed = session_request(&doc, &input, &m)
	testing.expect(t, rc == 0 && changed && doc.revision == 8)
	// A CR ends the editable suffix without changing the snapshot.
	m = text_request("\r")
	rc, changed = session_request(&doc, &input, &m)
	testing.expect(t, rc == 1 && !changed && doc.edit_length == 0 && doc.revision == 8)
	testing.expect(t, write_text(&doc, "") == 0 && doc.revision == 8)
	testing.expect(t, write_text(&doc, "\xff") == abi.INVALID && doc.revision == 8)
}

@(test)
content_revision_exhaustion_never_publishes_a_wrapped_change :: proc(t: ^testing.T) {
	doc := Text_Buffer{revision=max(u64)-1, columns=4, rows=2}
	input: Queue
	m: abi.Message
	testing.expect(t, protocol.encode_line(&m, []u8{'x'}, 0))
	rc, changed := session_request(&doc, &input, &m)
	testing.expect(t, rc == 0 && changed && doc.revision == max(u64))
	before := doc
	testing.expect(t, write_text(&doc, "y") == abi.NO_SPACE && doc == before)
	protocol.encode_edit(&m, .Erase_Previous)
	rc, changed = session_request(&doc, &input, &m)
	testing.expect(t, rc == abi.NO_SPACE && !changed && doc == before)
	testing.expect(t, protocol.encode_line(&m, []u8{'x'}, 0))
	rc, changed = session_request(&doc, &input, &m)
	testing.expect(t, rc == 0 && !changed && doc == before)
	rc, changed = finish_edit(&doc)
	before.edit_length = 0
	testing.expect(t, rc == abi.NO_SPACE && !changed && doc == before)
}

@(test)
fresh_reads_and_detached_writes_have_independent_counters :: proc(t: ^testing.T) {
	doc := Text_Buffer{revision=1, columns=44, rows=8}
	view := Text_Buffer{columns=44, rows=8}
	frozen, pending: Screen_Transfer
	m: abi.Message
	for id in 1..=3 {
		if id == 3 {
			// No reads between writes, including a return to the same text.
			testing.expect(t, write_text(&doc, "a") == 1)
			input: Queue
			protocol.encode_edit(&m, .Erase_Previous)
			session_request(&doc, &input, &m)
			testing.expect(t, doc.revision == 3 && doc.column == 0)
			testing.expect(t, write_text(&doc, "ready") == 5)
		}
		screen_request(&m, 18, &pending)
		ok, began := screen_reply(&frozen, &doc, &m)
		valid, done := accept_screen(&pending, &view, &m)
		testing.expect(t, ok && began && valid && done && pending.last_id == u64(id))
		testing.expect(t, view.revision == (4 if id == 3 else 1) && view.revision == doc.revision)
		replay, _ := accept_screen(&pending, &view, &m)
		testing.expect(t, !replay)
	}
	testing.expect(t, row_text(&view.lines[0]) == "ready")
}

@(test)
reject_mixed_revisions_and_restart_from_a_full_snapshot :: proc(t: ^testing.T) {
	doc := Text_Buffer{revision=1, columns=200, rows=4}
	view := Text_Buffer{columns=200, rows=4}
	frozen, pending: Screen_Transfer
	m: abi.Message
	buf: [200]u8
	for &c in buf { c = 'a' }
	for _ in 0..<3 { testing.expect(t, write_text(&doc, string(buf[:])) == len(buf)) }
	screen_request(&m, 18, &pending)
	ok, _ := screen_reply(&frozen, &doc, &m)
	first := m
	valid, done := accept_screen(&pending, &view, &m)
	testing.expect(t, ok && valid && !done && pending.header.revision == 4)
	testing.expect(t, write_text(&doc, "z") == 1 && doc.revision == 5)
	screen_request(&m, 18, &pending)
	bad := m
	(cast(^Screen_Header)&bad.bytes[0]).revision = doc.revision
	accepted, _ := screen_reply(&frozen, &doc, &bad)
	testing.expect(t, !accepted && frozen.header.first == 2 && frozen.header.revision == 4)
	ok, _ = screen_reply(&frozen, &doc, &m)
	(cast(^Screen_Header)&m.bytes[0]).revision = doc.revision
	valid, done = accept_screen(&pending, &view, &m)
	testing.expect(t, ok && !valid && !done && view.revision == 0 && pending.header.first == 2)
	pending.header = {}
	replay, _ := accept_screen(&pending, &view, &first)
	testing.expect(t, !replay)
	for part in 0..<2 {
		screen_request(&m, 18, &pending)
		ok, _ = screen_reply(&frozen, &doc, &m)
		valid, done = accept_screen(&pending, &view, &m)
		testing.expect(t, ok && valid && done == (part == 1))
	}
	testing.expect(t, view == doc && pending.last_id == 2)
}

@(test)
reject_stale_and_conflicting_snapshots_before_publication :: proc(t: ^testing.T) {
	doc := Text_Buffer{revision=1, columns=3, rows=2}
	view := Text_Buffer{columns=3, rows=2}
	frozen, pending: Screen_Transfer
	m: abi.Message
	testing.expect(t, write_text(&doc, "abcd") == 4)
	screen_request(&m, 18, &pending)
	forged := m
	(cast(^Screen_Header)&forged.bytes[0]).revision = 2
	began, _ := screen_reply(&frozen, &doc, &forged)
	testing.expect(t, !began && frozen.header.id == 0)
	ok, _ := screen_reply(&frozen, &doc, &m)
	valid, done := accept_screen(&pending, &view, &m)
	testing.expect(t, ok && valid && done && view == doc)
	screen_request(&m, 18, &pending)
	ok, _ = screen_reply(&frozen, &doc, &m)
	testing.expect(t, ok)
	for i in 0..<5 {
		bad := m
		h := cast(^Screen_Header)&bad.bytes[0]
		switch i {
		case 0: h.revision = 0
		case 1: h.revision -= 1
		case 2: h.cursor_back = 1
		case 3: bad.bytes[size_of(Screen_Header)+2] = 'x'
		case 4: bad.bytes[size_of(Screen_Header)+6] = 0 // Same text, different soft wrap.
		}
		valid, done = accept_screen(&pending, &view, &bad)
		testing.expect(t, !valid && !done && view == doc && pending.last_id == 1)
	}
	valid, done = accept_screen(&pending, &view, &m)
	testing.expect(t, valid && done && view == doc && pending.last_id == 2)
}

@(test)
version_five_fits_the_full_ascii_grid_and_largest_flow_row :: proc(t: ^testing.T) {
	for layout in ([2]protocol.Terminal_Layout{.Grid,.Flow}) {
		doc := Text_Buffer{revision=1, layout=layout, rows=8}
		if layout == .Grid { doc.columns = 44 }
		view := Text_Buffer{layout=layout, columns=doc.columns, rows=doc.rows}
		frozen, pending: Screen_Transfer
		m: abi.Message
		buf: [240]u8
		for &c in buf { c = 'x' }
		n := 176 if layout == .Grid else 240
		for _ in 0..<2 { testing.expect(t, write_text(&doc, string(buf[:n])) == n) }
		screen_request(&m, 18, &pending, layout)
		old := m
		old.length, old.bytes[8] = 18, 4
		accepted, _ := screen_reply(&frozen, &doc, &old)
		testing.expect(t, !accepted && m.length == 26 && m.bytes[8] == 5)
		ok, _ := screen_reply(&frozen, &doc, &m)
		valid, done := accept_screen(&pending, &view, &m)
		testing.expect(t, ok && valid && done && view == doc)
		testing.expect(t, m.length == (394 if layout == .Grid else 508))
	}
}
