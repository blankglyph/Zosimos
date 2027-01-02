#+build !freestanding
package files

import "core:testing"
import "os:protocol"
import term "os:terminal"

#assert(COLUMNS == len(term.Grid_Image{}.cells[0]))
#assert(VISIBLE+1 <= len(term.Grid_Image{}.cells))

@(test)
recovered_save_result_fits_with_older_warning :: proc(t: ^testing.T) {
	for example in ([]struct {code: int, earlier: bool, want: string}{
		{protocol.SAVE_CONFIRMED, false, "Prior save durable. ^S Save As"},
		{protocol.SAVE_ABSENT, false, "Prior save absent. ^S Save As"},
		{protocol.SAVE_CONFIRMED, true, "Durable. Older unknown. ^S Save As"},
		{protocol.SAVE_ABSENT, true, "Absent. Older unknown. ^S Save As"},
		{protocol.SAVE_UNCHECKABLE, true, "Prior save unknown. ^S Save As"},
	}) {
		status := recovery_status(example.code, example.earlier)
		testing.expect_value(t, status, example.want)
		testing.expect(t, STATUS+len(status) <= protocol.LINE_MAX)
	}
}

draft_from :: proc(text: string) -> Draft {
	d: Draft
	d.size = copy(d.bytes[:], transmute([]u8)text)
	return d
}

@(test)
split_join_and_preserve_endings :: proc(t: ^testing.T) {
	d := draft_from("first\r\n.save\nlast")
	for key in ([]u8{protocol.KEY_DOWN, 6, 'x', 13}) { testing.expect(t, edit_key(&d, key) == "") }
	testing.expect(t, contents(&d) == "first\r\n.x\nsave\nlast" && d.at == d.start && d.line == 2)
	for key in ([]u8{8, 8, 1, 2}) { edit_key(&d, key) }
	testing.expect(t, contents(&d) == "first\r\n.save\nlast" && d.at == 5 && d.line == 0)
	edit_key(&d, 4)
	testing.expect(t, contents(&d) == "first.save\nlast" && d.at == 5)
	for key in ([]u8{5, 6, 5, 13}) { edit_key(&d, key) }
	testing.expect(t, contents(&d) == "first.save\nlast\n" && d.line == 2)
}

@(test)
vertical_navigation_preserves_goal :: proc(t: ^testing.T) {
	d := draft_from("abcd\r\n\r\nx\nlonger")
	for key in ([]u8{5, protocol.KEY_DOWN, protocol.KEY_DOWN, protocol.KEY_DOWN}) { edit_key(&d, key) }
	testing.expect(t, d.at-d.start == 4 && d.line == 3)
	for key in ([]u8{protocol.KEY_UP, 1, protocol.KEY_UP, 13}) { edit_key(&d, key) }
	testing.expect(t, d.at == d.start && d.line == 2 && contents(&d) == "abcd\r\n\r\n\r\nx\nlonger")
}

@(test)
reject_unsupported_text :: proc(t: ^testing.T) {
	for text in ([]string{"\x00", "\t", "é", "a\rb", "a\r", "\x7f"}) {
		testing.expect(t, validate_text(text) != "")
	}
	testing.expect(t, validate_text("\n\r\nhello\n") == "")
}

@(test)
limits_reject_before_splicing :: proc(t: ^testing.T) {
	d: Draft
	for _ in 0..<protocol.LINE_MAX { edit_key(&d, 'a') }
	testing.expect(t, edit_key(&d, 'b') == LINE_FULL)
	for key in ([]u8{13, 'b', 1}) { edit_key(&d, key) }
	before := d
	testing.expect(t, edit_key(&d, 8) == JOIN_FULL && d == before)
	edit_key(&d, 2)
	before = d
	testing.expect(t, edit_key(&d, 4) == JOIN_FULL && d == before)
	d.bytes[protocol.LINE_MAX] = 'b'
	testing.expect(t, validate_text(contents(&d)) != "")
	d = {}
	for &c in d.bytes { c = '\n' }
	d.size = len(d.bytes)
	testing.expect(t, edit_key(&d, 'z') == DRAFT_FULL && edit_key(&d, 13) == DRAFT_FULL)
	d.size -= 1
	d.bytes[0] = '\r'
	testing.expect(t, edit_key(&d, 13) == DRAFT_FULL && d.at == 0)
	testing.expect(t, edit_key(&d, 'z') == "" && d.size == DOCUMENT_MAX)
}

@(test)
viewport_shows_caret_and_clipping :: proc(t: ^testing.T) {
	d := draft_from("a\nb\nc\n0123456789012345678901234567890123456789\ne\nf\ng")
	for _ in 0..<3 { edit_key(&d, protocol.KEY_DOWN) }
	frame: [protocol.LINE_MAX]u8
	n, at := viewport(&d, &frame, HELP)
	testing.expect(t, string(frame[STATUS:n]) == HELP && at == 2*COLUMNS+GUTTER)
	testing.expect(t, string(frame[:7]) == "    2 b" && frame[3*COLUMNS-1] == '>')
	edit_key(&d, 5)
	_, at = viewport(&d, &frame, HELP)
	testing.expect(t, string(frame[2*COLUMNS:][:7]) == ">   4<4" && at == 3*COLUMNS-2)
}

@(test)
save_keeps_an_immutable_base_and_independent_caret :: proc(t: ^testing.T) {
	d := draft_from("one\r\ntwo")
	frozen := d
	continued := false
	save_keys(&d, []u8{protocol.KEY_DOWN, 6, 'x'}, false, &continued)
	testing.expect(t, continued && contents(&d) == "one\r\ntxwo" && d.at == 7)
	testing.expect(t, contents(&frozen) == "one\r\ntwo" && frozen.at == 0)
	save_keys(&d, []u8{8}, false, &continued)
	testing.expect(t, continued && contents(&d) == contents(&frozen))
	continued = false
	for key in ([]u8{protocol.KEY_CTRL_S, protocol.KEY_SAVE_AS, protocol.KEY_CTRL_Q, protocol.KEY_CTRL_R}) {
		testing.expect(t, save_keys(&d, []u8{key}, false, &continued) != "")
	}
	testing.expect(t, !continued && contents(&d) == contents(&frozen) && d.at == 6)
}

@(test)
quit_feedback_fits_with_a_live_caret :: proc(t: ^testing.T) {
	d := draft_from("first\nsecond")
	edit_key(&d, protocol.KEY_DOWN)
	frame: [protocol.LINE_MAX]u8
	buf: [protocol.LINE_MAX-STATUS]u8
	for text in ([]string{QUIT_PROMPT, QUITTING, saved_status(&buf, {revision=2, durable=1}, false, true)}) {
		n, at := viewport(&d, &frame, text)
		testing.expect(t, at == COLUMNS+GUTTER && string(frame[STATUS:n]) == text)
	}
	testing.expect_value(t, saved_status(&buf, {revision=max(u64)}, true, true), "r18446744073709551615 volatile dirty")
	testing.expect_value(t, saved_status(&buf, {revision=1}, true, false), "Copy r1 volatile.")
}

@(test)
quit_cancelled_even_when_bytes_match :: proc(t: ^testing.T) {
	for serial in ([]bool{false, true}) {
		d := draft_from("old")
		stay := false
		save_keys(&d, []u8{'z', 8}, serial, &stay)
		testing.expect(t, stay && contents(&d) == "old")
		stay = false
		save_keys(&d, []u8{protocol.KEY_ESCAPE}, serial, &stay)
		testing.expect(t, stay && contents(&d) == "old")
		for d.size < protocol.LINE_MAX { edit_key(&d, 'a') }
		before := d
		stay = false
		testing.expect_value(t, save_keys(&d, []u8{'z'}, serial, &stay), LINE_FULL)
		testing.expect(t, stay && d == before)
	}
}
