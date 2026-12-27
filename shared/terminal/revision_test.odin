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
version_six_fits_the_full_ascii_grid_and_largest_flow_row :: proc(t: ^testing.T) {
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
		testing.expect(t, !accepted && m.length == 28 && m.bytes[8] == 6)
		ok, _ := screen_reply(&frozen, &doc, &m)
		valid, done := accept_screen(&pending, &view, &m)
		testing.expect(t, ok && valid && done && view == doc)
		testing.expect(t, m.length == (396 if layout == .Grid else 510))
	}
}

@(test)
history_preserves_wrapped_commands_and_the_frozen_view :: proc(t: ^testing.T) {
	doc := Text_Buffer{columns=44,rows=8,revision=1,history={enabled=true}}
	view := Text_Buffer{columns=44,rows=8}
	frozen, pending: Screen_Transfer
	input: Queue
	m: abi.Message
	output := "one\ntwo\nthree\nfour\nfive\nsix\nseven\neight\nnine\n> "
	testing.expect(t,write_text(&doc,output) == len(output))
	command := "echo this command covers more than a row of text"
	testing.expect(t,protocol.encode_line(&m,transmute([]u8)command,3))
	rc, _ := session_request(&doc,&input,&m)
	testing.expect(t,rc == 0 && scroll_rows(&doc,2))
	tail := doc.lines[7]
	screen_request(&m,18,&pending)
	ok, began := screen_reply(&frozen,&doc,&m)
	valid, done := accept_screen(&pending,&view,&m)
	testing.expect(t,ok && began && valid && done && view.history == {})
	testing.expect(t,view.track.count == 3 && view.track.back == 2)
	testing.expect(t,row_text(&view.lines[0]) == "two" && view.lines[7] == tail &&
	               view.lines[6] == doc.lines[6] && view.cursor_back == len(command)-3)
	testing.expect(t,scroll_rows(&doc,-100) && !scroll_rows(&doc,-1))
	testing.expect(t,scroll_rows(&doc,1))
	for i in 0..<60 { testing.expect(t,write_text(&doc,"x\n") == 2) }
	testing.expect(t,doc.history.clipped && doc.history.back == 56)
	visible_rows(&doc,view.lines[:8])
	testing.expect(t,row_text(&view.lines[6]) == "-- oldest kept / live below --")
	m = {op=protocol.TERMINAL_CLEAR,length=1}
	m.bytes[0] = protocol.CLEAR_VERSION
	rc, _ = session_request(&doc,&input,&m)
	testing.expect(t,rc == 0 && doc.history == History{enabled=true} && !scroll_rows(&doc,1))
}

@(test)
shortened_review_freezes_the_shift_and_caret_across_an_edit :: proc(t: ^testing.T) {
	doc := Text_Buffer{columns=44,rows=8,revision=1,history={enabled=true}}
	view := Text_Buffer{columns=44,rows=8}
	frozen, pending: Screen_Transfer
	input: Queue
	m: abi.Message
	// A retained row wider in bytes than in cells forces two packets.
	// Put it immediately before the last completed output and the prompt.
	padded: [201]u8
	padded[0] = 'a'
	for i in 0..<100 { padded[1+i*2],padded[2+i*2] = 0xcc,0x81 }
	testing.expect(t,write_text(&doc,string(padded[:])) == len(padded))
	testing.expect(t,write_text(&doc,"\nlast\nzosimos> ") == 15)
	draft: [256]u8
	for &c in draft { c = 'x' }
	for n in ([2]int{256,255}) {
		testing.expect(t,protocol.encode_line(&m,draft[:n],1))
		rc,changed := session_request(&doc,&input,&m)
		testing.expect(t,rc == 0 && changed)
	}
	testing.expect(t,doc.row == 6 && scroll_rows(&doc,1))
	old := doc.revision
	screen_request(&m,18,&pending)
	ok,began := screen_reply(&frozen,&doc,&m)
	valid,done := accept_screen(&pending,&view,&m)
	testing.expect(t,ok && began && valid && !done && view.revision == 0 && frozen.header.row == 7)
	testing.expect(t,protocol.encode_line(&m,draft[:],256))
	rc,changed := session_request(&doc,&input,&m)
	testing.expect(t,rc == 0 && changed && doc.history.back == 0)
	screen_request(&m,18,&pending)
	ok,began = screen_reply(&frozen,&doc,&m)
	valid,done = accept_screen(&pending,&view,&m)
	x,y,fits := line_position(view.lines[:],view.column,view.row,view.cursor_back)
	testing.expect(t,ok && !began && valid && done && view.revision == old && view.track.back == 1)
	testing.expect(t,row_text(&view.lines[0]) == string(padded[:]) && fits && x == 10 && y == 2)
	screen_request(&m,18,&pending)
	ok,began = screen_reply(&frozen,&doc,&m)
	valid,done = accept_screen(&pending,&view,&m)
	testing.expect(t,ok && began && valid && done && view.revision == old+1 && view.track == {})
	testing.expect(t,row_text(&view.lines[0]) == "last" && view.row == 7 && view.column == 1)
}
