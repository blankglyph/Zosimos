#+build !freestanding
package terminal_io

import "core:testing"
import "os:abi"

@(test)
snapshot_keeps_one_revision_during_live_writes :: proc(t: ^testing.T) {
	live := Text_Buffer{revision=1, columns=80, rows=24, column=80, row=23}
	for &line, i in live.lines[:live.rows] {
		line.size = live.columns
		for &c in line.bytes[:live.columns] { c = 'A'+u8(i) }
	}
	visible := Text_Buffer{columns=80, rows=24}
	visible.lines[0].bytes[0] = '!'
	frozen, pending: Screen_Transfer
	m: abi.Message
	for part in 0..<5 {
		screen_request(&m, 18, &pending)
		ok, began := screen_reply(&frozen, &live, &m)
		testing.expect(t, ok && began == (part == 0) && m.op == 18 && m.length == (438 if part < 4 else 356))
		if part == 0 {
			// Force a scroll and overwrite the last row before reading it.
			testing.expect(t, write_text(&live, "xy") == 2 && live.revision == 2)
		}
		valid, complete := accept_screen(&pending, &visible, &m)
		testing.expect(t, valid && complete == (part == 4) && frozen.header.revision == 1)
		if !complete {
			testing.expect(t, visible.revision == 0 && visible.lines[0].bytes[0] == '!' && visible.column == 0 && visible.row == 0)
		}
	}
	testing.expect(t, visible.revision == 1 && visible.row == 23 && visible.column == 80)
	for line, i in visible.lines[:visible.rows] {
		testing.expect(t, line.size == 80 && line.bytes[0] == 'A'+u8(i) && line.bytes[79] == 'A'+u8(i))
	}
	for _ in 0..<5 {
		screen_request(&m, 18, &pending)
		ok, _ := screen_reply(&frozen, &live, &m)
		valid, _ := accept_screen(&pending, &visible, &m)
		testing.expect(t, ok && valid)
	}
	testing.expect(t, visible.revision == 2 && visible.lines == live.lines && visible.column == 2 && visible.row == 23)
}

@(test)
abandoned_or_duplicate_screen_packets_cannot_advance_a_read :: proc(t: ^testing.T) {
	grid := Text_Buffer{revision=1, columns=200,rows=64,row=63,column=200}
	for &line in grid.lines {
		line.size = 200
		for &c in line.bytes[:200] { c = 'a' }
	}
	frozen, pending: Screen_Transfer
	m: abi.Message
	screen_request(&m, 18, &pending)
	begin := m
	ok, _ := screen_reply(&frozen, &grid, &m)
	valid, done := accept_screen(&pending, &grid, &m)
	testing.expect(t, ok && valid && !done)
	duplicate, _ := accept_screen(&pending, &grid, &m)
	testing.expect(t, !duplicate)
	screen_request(&m, 18, &pending)
	old := m
	ok, _ = screen_reply(&frozen, &grid, &begin)
	testing.expect(t, ok && frozen.header.id == 2)
	stale, _ := screen_reply(&frozen, &grid, &old)
	testing.expect(t, !stale && frozen.header.first == 2)
	mixed, _ := accept_screen(&pending, &grid, &begin)
	testing.expect(t, !mixed && pending.header.id == 1 && pending.header.first == 2)
	frozen.header.id = max(u64)
	screen_request(&m, 18, &Screen_Transfer{})
	wrapped, _ := screen_reply(&frozen, &grid, &m)
	testing.expect(t, !wrapped && frozen.header.id == max(u64))
}

@(test)
reject_bad_dimensions_versions_lengths_and_glyphs :: proc(t: ^testing.T) {
	grid := Text_Buffer{revision=1, columns=44,rows=8}
	grid.lines[0].bytes[0], grid.lines[0].size, grid.column = 'Q', 1, 1
	frozen, pending: Screen_Transfer
	m: abi.Message
	screen_request(&m, 18, &pending)
	bad := m
	bad.bytes[8] = SNAPSHOT_VERSION+1
	ok, _ := screen_reply(&frozen, &grid, &bad)
	testing.expect(t, !ok && frozen.header.id == 0)
	ok, _ = screen_reply(&frozen, &grid, &m)
	testing.expect(t, ok && m.length == size_of(Screen_Header)+3)
	for length in ([]u64{0, size_of(Screen_Header)-1, m.length-1, m.length+1, len(m.bytes)+1}) {
		bad = m
		bad.length = length
		accepted, _ := accept_screen(&pending, &grid, &bad)
		testing.expect(t, !accepted)
	}
	for offset in ([]int{8,10,12,13,14,15,16,17,26,27,28,29,30}) {
		bad = m
		bad.bytes[offset] = 255
		accepted, _ := accept_screen(&pending, &grid, &bad)
		testing.expect(t, !accepted)
	}
	testing.expect(t, pending.header == {} && row_text(&grid.lines[0]) == "Q")
}

@(test)
a_screen_contains_only_visible_cells :: proc(t: ^testing.T) {
	grid := Text_Buffer{revision=1, columns=3, rows=2}
	grid.lines[0].bytes[3], grid.lines[2].bytes[0] = 'x','y'
	frozen, pending: Screen_Transfer
	m: abi.Message
	screen_request(&m, 18, &pending)
	ok, began := screen_reply(&frozen, &grid, &m)
	testing.expect(t, ok && began && m.length == size_of(Screen_Header)+2)
	for c in m.bytes[size_of(Screen_Header):] { testing.expect(t, c == 0) }
}
