#+build !freestanding
package terminal_io

import "core:testing"
import "os:abi"
import "os:protocol"

write_text :: proc (grid: ^Text_Buffer, value: string) -> int {
	m := text_request(value)
	input: Queue
	rc, _ := session_request(grid, &input, &m)
	return rc
}

@(test)
editing_rejoins_clusters_across_writes :: proc (t: ^testing.T) {
	for cluster in ([?]string{"é","e\u0301","中","👩\u200d💻","🇫🇷","👍🏾","क्ष","각"}) {
		grid := Text_Buffer{columns=8,rows=2}
		testing.expect(t, write_text(&grid, ">") == 1)
		for _, at in cluster {
			end := at+1
			for end < len(cluster) && cluster[end]&0xc0 == 0x80 { end += 1 }
			testing.expect(t, write_text(&grid, cluster[at:end]) == end-at)
		}
		testing.expect(t, row_text(&grid.lines[0])[1:] == cluster)
		testing.expect(t, erase_previous(&grid))
		testing.expect(t, grid.column == 1 && row_text(&grid.lines[0]) == ">", cluster)
	}
}

@(test)
wrapping_preserves_byte_spelling_and_hard_breaks :: proc (t: ^testing.T) {
	grid := Text_Buffer{columns=3,rows=3}
	testing.expect(t, write_text(&grid, "ée") == 3)
	testing.expect(t, write_text(&grid, "\u0301中") == 5)
	testing.expect(t, row_text(&grid.lines[0]) == "ée\u0301" && grid.lines[1].continued)
	testing.expect(t, row_text(&grid.lines[1]) == "中" && grid.row == 1 && grid.column == 2)
	testing.expect(t, erase_previous(&grid) && grid.row == 0 && grid.column == 2)
	testing.expect(t, write_text(&grid, "x") == 1 && write_text(&grid, "\u0302") == 2)
	testing.expect(t, grid.row == 0 && grid.column == 3 && row_text(&grid.lines[0]) == "ée\u0301x\u0302")
	testing.expect(t, write_text(&grid, "\r\n") == 2 && !erase_previous(&grid))
	testing.expect(t, grid.row == 1 && grid.column == 0 && !grid.lines[1].continued)
}

@(test)
oversized_cluster_is_atomic_and_recoverable :: proc (t: ^testing.T) {
	grid := Text_Buffer{columns=4,rows=2}
	accents: [protocol.MAX_WRITE]u8
	for &c, i in accents { c = 0xcc if i%2 == 0 else 0x81 }
	testing.expect(t, write_text(&grid, "a") == 1)
	testing.expect(t, write_text(&grid, string(accents[:])) == len(accents))
	saved := grid
	testing.expect(t, write_text(&grid, string(accents[:])) == abi.NO_SPACE && saved == grid)
	testing.expect(t, erase_previous(&grid) && grid.column == 0)
	testing.expect(t, write_text(&grid, "ok") == 2 && row_text(&grid.lines[0]) == "ok")
	grid.columns = 1
	grid.row, grid.column, grid.lines = 0, 0, {}
	testing.expect(t, write_text(&grid, "a中") == abi.NO_SPACE && grid.column == 0)
}

@(test)
snapshot_round_trips_original_text_and_wrap :: proc (t: ^testing.T) {
	grid := Text_Buffer{columns=4,rows=4}
	data := "ée\u0301!中👩\u200d💻\nक्ष"
	testing.expect(t, write_text(&grid, data) == len(data))
	copy_grid := Text_Buffer{columns=4,rows=4}
	state, pending: Screen_Transfer
	m: abi.Message
	screen_request(&m, 18, &pending)
	ok, began := screen_reply(&state, &grid, &m)
	testing.expect(t, ok && began)
	for offset in ([]int{14,17,size_of(Screen_Header)+2}) {
		bad := m
		if offset == 14 { bad.bytes[offset] = 0 }
		if offset == 17 { bad.bytes[offset] |= 0x80 }
		if offset == size_of(Screen_Header)+2 { bad.bytes[offset] = 0xc0 }
		accepted, _ := accept_screen(&pending, &copy_grid, &bad)
		testing.expect(t, !accepted && pending.header.id == 0 && copy_grid.column == 0)
	}
	valid, done := accept_screen(&pending, &copy_grid, &m)
	testing.expect(t, valid && done && copy_grid.column == grid.column && copy_grid.row == 2)
	for &line, i in grid.lines[:grid.row+1] {
		testing.expect(t, row_text(&line) == row_text(&copy_grid.lines[i]))
		testing.expect(t, line.continued == copy_grid.lines[i].continued)
	}
}

@(test)
wrapped_clusters_match_the_detached_view :: proc (t: ^testing.T) {
	for line, i in ([2]string{"abc\x1b👩\u200d💻", "abc\u0301कक्ष"}) {
		grid := Text_Buffer{columns=4,rows=3}
		testing.expect(t, write_text(&grid, line) == len(line))
		testing.expect(t, grid.row == 1 && grid.column == (2 if i == 0 else 1))
		width, _, _ := measure_row(&grid.lines[1])
		testing.expect(t, width == grid.column)
	}
	// Vary the context around a wrap and the location of WRITE boundaries.
	// Every published row must measure identically after reattachment.
	parts := [?]string{"🇧","🇧🇪","x","☿","e\u0301","\u0301","\u200d","🖥️","👩‍💻","👩","🏻","क","क्ष","ि",
	                   "\x00","\x1b","\u009b","中","\n","\r","가","가","\u0600","\u200b","أ","a"}
	for a in parts {
		for b in parts {
			for c in parts {
				grid := Text_Buffer{columns=4,rows=3}
				for text in ([4]string{"abc",a,b,c}) {
					testing.expect(t, append_text(&grid, transmute([]u8)text))
					for &line, i in grid.lines[:grid.row+1] {
						width, _, _ := measure_row(&line)
						if width > grid.columns || (i == grid.row && width != grid.column) {
							testing.expectf(t, false, "inconsistent wrap for %q %q %q", a, b, c)
							return
						}
					}
				}
			}
		}
	}
}
