#+build !freestanding
package terminal_io

import "core:testing"
import "os:abi"
import "os:protocol"

@(test)
layout_query_is_read_only_and_versioned :: proc(t: ^testing.T) {
	for kind in ([?]protocol.Terminal_Layout{.Grid, .Flow}) {
		doc := Text_Buffer{layout=kind, rows=2}
		if kind == .Grid { doc.columns = 12 }
		input: Queue
		push(&input, 'x')
		testing.expect(t, write_text(&doc, "private") == 7)
		before := doc
		query := abi.Message{op=protocol.TERMINAL_INFO, length=1}
		query.bytes[0] = protocol.INFO_VERSION
		for i in 0..<3 {
			bad := query
			switch i {
			case 0: bad.length = 0
			case 1: bad.length = 2
			case 2: bad.bytes[0] += 1
			}
			rc, changed := session_request(&doc, &input, &bad)
			testing.expect(t, rc == abi.INVALID && !changed && bad.length == 0)
		}
		rc, changed := session_request(&doc, &input, &query)
		layout, ok := protocol.decode_layout(&query)
		testing.expect(t, rc == 0 && ok && layout == kind && !changed && doc == before && input.count == 1)
		query.bytes[1] = 2
		_, ok = protocol.decode_layout(&query)
		testing.expect(t, !ok)
	}
}

@(test)
paragraph_editing_survives_packet_splits :: proc(t: ^testing.T) {
	doc := Text_Buffer{layout=.Flow, rows=2}
	for part in ([?]string{"first\r\nsecond\ne","\u0301👩","\u200d","💻"}) {
		testing.expect(t, write_text(&doc, part) == len(part))
	}
	testing.expect(t, doc.column == 0 && doc.row == 1 && row_text(&doc.lines[0]) == "second")
	testing.expect(t, erase_previous(&doc) && row_text(&doc.lines[1]) == "e\u0301")
	testing.expect(t, erase_previous(&doc) && !erase_previous(&doc) && doc.row == 1)
	testing.expect(t, doc.column == 0 && !doc.lines[1].continued)
}

@(test)
paragraph_overflow_is_atomic :: proc(t: ^testing.T) {
	doc := Text_Buffer{layout=.Flow, rows=2}
	buf: [ROW_BYTES/2]u8
	for &c in buf { c = 'a' }
	for i in 0..<2 { testing.expect(t, write_text(&doc, string(buf[:])) == len(buf)) }
	original := doc
	testing.expect(t, write_text(&doc, "x\n") == abi.NO_SPACE && doc == original)
	testing.expect(t, write_text(&doc, "\nnext") == 5 && doc.row == 1 && doc.lines[0].size == ROW_BYTES)
}

@(test)
reflow_keeps_graphemes_words_and_original_ranges :: proc(t: ^testing.T) {
	metrics: Mask_Metrics
	preview_metrics(&metrics)
	out: Flow_Lines
	wrap_paragraph(&out, "file.ini", 572, &metrics)
	wrap_paragraph(&out, "WAVE.png", 572, &metrics)
	testing.expect(t, out.count == 2 && out.lines[0].advance < out.lines[1].advance)
	text := "e\u0301 👩\u200d💻中"
	wrap_paragraph(&out, text, 33, &metrics)
	testing.expect(t, out.count == 4 && out.lines[2].text == "e\u0301 " && out.lines[3].text == "👩\u200d💻中")
	wrap_paragraph(&out, text, 20, &metrics)
	testing.expect(t, out.count == 7 && out.lines[5].text == "👩\u200d💻" && out.lines[6].text == "中")
	wrap_paragraph(&out, "", 20, &metrics)
	testing.expect(t, out.count == 8 && out.lines[7].text == "")
}

@(test)
flow_snapshots_reject_grid_state_and_preserve_frozen_paragraphs :: proc(t: ^testing.T) {
	doc := Text_Buffer{layout=.Flow, rows=4}
	buf: [200]u8
	for &c in buf { c = 'a' }
	for i in 0..<3 {
		testing.expect(t, write_text(&doc, string(buf[:])) == len(buf))
		testing.expect(t, write_text(&doc, "\n") == 1)
	}
	expected := doc
	view := Text_Buffer{layout=.Flow, rows=4}
	frozen, pending: Screen_Transfer
	m: abi.Message
	screen_request(&m, 18, &pending, .Grid)
	ok, _ := screen_reply(&frozen, &doc, &m)
	testing.expect(t, !ok && frozen.header.id == 0)
	screen_request(&m, 18, &pending, .Flow)
	ok, _ = screen_reply(&frozen, &doc, &m)
	testing.expect(t, ok)
	for offset in ([]int{9, 12, 14, size_of(Screen_Header)+2+len(buf)+1}) {
		bad := m
		if offset == 9 { bad.bytes[offset] = u8(protocol.Terminal_Layout.Grid) } else { bad.bytes[offset] |= 0x80 }
		accepted, _ := accept_screen(&pending, &view, &bad)
		testing.expect(t, !accepted && pending.header.id == 0 && view.lines[0].size == 0)
	}
	accepted, done := accept_screen(&pending, &view, &m)
	testing.expect(t, accepted && !done && view.lines[0].size == 0)
	testing.expect(t, write_text(&doc, "later") == 5)
	screen_request(&m, 18, &pending, .Flow)
	ok, _ = screen_reply(&frozen, &doc, &m)
	accepted, done = accept_screen(&pending, &view, &m)
	testing.expect(t, ok && accepted && done && view == expected)
}
