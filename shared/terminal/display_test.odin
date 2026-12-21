#+build !freestanding
package terminal_io

import "core:testing"
import "os:abi"
import "os:protocol"

@(test)
window_focus_repaints_the_same_grid_without_echo :: proc(t: ^testing.T) {
	s: Terminal
	open_display(&s, {660,344}, .Inactive)
	testing.expect(t, s.columns == 44 && s.rows == 8)
	draw_text(&s, transmute([]u8)string("zosimos> echo h"))
	saved := s.lines
	s.submit = proc "contextless" (endpoint: int, m: ^abi.Message) -> int {
		r, _, valid := protocol.decode_rect(m, {660,344})
		if !valid { return abi.INVALID }
		// A cursor in an inactive window would make this sink disconnect.
		if r.width == CELL_W-1 && r.height == 3 { return abi.DENIED }
		return 0
	}
	open_display(&s, {660,344}, .Inactive)
	testing.expect(t, s.submit != nil && s.lines == saved && s.column == 15)
	open_display(&s, {660,344}, .Focused)
	testing.expect(t, s.submit == nil && s.lines == saved && s.column == 15)
}

@(test)
display_uses_visible_extent_and_handles_loss :: proc(t: ^testing.T) {
	screen: Terminal
	open_display(&screen, {640,479})
	open_display(&screen, {max(u32),max(u32)})
	draw_text(&screen, []u8{'!'})
	testing.expect(t, screen.rows == 0)
	open_display(&screen, {640,480})
	testing.expect(t, screen.rows > 0 && screen.ink[0] == {14,21,32})
	screen.submit = proc "contextless" (endpoint: int, m: ^abi.Message) -> int {
		return abi.CLOSED
	}
	draw_text(&screen, []u8{'A', 0xff})
	testing.expect(t, screen.lines[0][1] == '?' && screen.submit == nil)
}

@(test)
display_edits_wraps_and_scrolls :: proc(t: ^testing.T) {
	// Small grid exercises split writes and the exact right edge.
	s := Terminal{columns=3, rows=2}
	draw_text(&s, []u8{'a','b','c'})
	draw_text(&s, []u8{'\r','\n','d','x','\b',' ','\b','e'})
	testing.expect(t, s.row == 1 && s.column == 2 && string(s.lines[0][:3]) == "abc")
	testing.expect(t, string(s.lines[1][:2]) == "de")
	draw_text(&s, []u8{'f','g'})
	testing.expect(t, s.row == 1 && s.column == 1 && string(s.lines[0][:3]) == "def")
	testing.expect(t, s.lines[1][0] == 'g' && s.lines[1][1] == 0)
	draw_text(&s, []u8{'\n','h','\n','i'})
	testing.expect(t, s.lines[0][0] == 'h' && s.lines[1][0] == 'i')
}

@(test)
detached_console_keeps_edits_until_same_mode_repaint :: proc(t: ^testing.T) {
	s: Terminal
	open_display(&s, {640,480})
	draw_text(&s, []u8{'a','b','c','\b','d'})
	testing.expect(t, s.submit == nil && s.column == 3 && string(s.lines[0][:3]) == "abd")
	for i in 0..<s.rows { draw_text(&s, []u8{'\r','\n','x'}) }
	saved := s.lines
	row, column := s.row, s.column
	testing.expect(t, row == s.rows-1 && s.lines[0][0] == 'x' && column == 1)

	sink := proc "contextless" (endpoint: int, m: ^abi.Message) -> int {
		_, _, ok := protocol.decode_rect(m, {640,480})
		return 0 if ok && endpoint == 17 else abi.INVALID
	}
	s.endpoint, s.submit = 17, sink
	open_display(&s, {800,600})
	testing.expect(t, s.submit == nil && s.extent == {640,480})
	s.submit = sink
	open_display(&s, {640,480})
	testing.expect(t, s.submit != nil && s.lines == saved && s.row == row && s.column == column)
}
