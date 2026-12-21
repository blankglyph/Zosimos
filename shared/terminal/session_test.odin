#+build !freestanding
package terminal_io

import "core:testing"
import "core:unicode/utf8"
import "os:abi"
import "os:protocol"

text_request :: proc (text: string) -> abi.Message {
	m := abi.Message{op=protocol.WRITE, length=u64(len(text))}
	copy(m.bytes[:], transmute([]u8)text)
	return m
}

@(test)
ordinary_text_cannot_erase_or_reposition :: proc (t: ^testing.T) {
	grid := Text_Buffer{columns=100, rows=3}
	input: Queue
	push(&input, 'x')
	data := "abc\rZ\b\x1b[2J\x00\x7f\u009b\r\né中🚀\ufffd\U0010ffff"
	m := text_request(data)
	status, changed := session_request(&grid, &input, &m)
	testing.expect(t, status == len(data) && changed && m.length == 0 && input.count == 1)
	testing.expect(t, row_text(&grid.lines[0]) == "abcZ\b\x1b[2J\x00\x7f\u009b")
	testing.expect(t, grid.row == 1 && row_text(&grid.lines[1]) == "é中🚀\ufffd\U0010ffff")
}

@(test)
invalid_text_leaves_no_prefix_or_decoder_state :: proc (t: ^testing.T) {
	grid := Text_Buffer{columns=44, rows=8}
	grid.lines[0].bytes[0], grid.lines[0].size, grid.column = '>', 1, 1
	saved := grid.lines
	input: Queue
	for text in ([?]string{"a\x80","b\xc0\x80","c\xe0\x80\x80","d\xed\xa0\x80","e\xf4\x90\x80\x80",
	                        "f\xf5\x80\x80\x80","\n\xe2\x82","\xac","x\xf0\x9f\x9a","y\xe2X"}) {
		m := text_request(text)
		status, changed := session_request(&grid, &input, &m)
		testing.expect(t, status == abi.INVALID && !changed && m.length == 0)
		testing.expect(t, grid.lines == saved && grid.column == 1 && grid.row == 0)
	}
	m := text_request("ok")
	status, changed := session_request(&grid, &input, &m)
	testing.expect(t, status == 2 && changed && row_text(&grid.lines[0]) == ">ok")
}

@(test)
write_size_keeps_each_scalar_whole :: proc (t: ^testing.T) {
	bytes: [protocol.MAX_WRITE+8]u8
	for scalar in ([?]string{"é","☿","🚀"}) {
		for inside in 0..=len(scalar) {
			for &b in bytes { b = 'a' }
			start := protocol.MAX_WRITE-inside
			copy(bytes[start:], transmute([]u8)scalar)
			n := protocol.write_size(string(bytes[:]))
			want := start if inside < len(scalar) else protocol.MAX_WRITE
			testing.expect(t, n == want && protocol.write_size(string(bytes[n:])) == len(bytes)-n)
			testing.expect(t, utf8.valid_string(string(bytes[:n])) && utf8.valid_string(string(bytes[n:])))
		}
	}
	for &b in bytes { b = 0x80 }
	testing.expect(t, protocol.write_size(string(bytes[:])) == protocol.MAX_WRITE)
}

@(test)
bounded_write_counts_input_bytes :: proc (t: ^testing.T) {
	grid := Text_Buffer{columns=128, rows=16}
	input: Queue
	m := abi.Message{op=protocol.WRITE, length=protocol.MAX_WRITE+1}
	status, changed := session_request(&grid, &input, &m)
	testing.expect(t, status == abi.INVALID && !changed && m.length == 0)
	status, changed = session_request(&grid, &input, &m)
	testing.expect(t, status == 0 && !changed)
	m.length = protocol.MAX_WRITE
	status, changed = session_request(&grid, &input, &m)
	testing.expect(t, status == protocol.MAX_WRITE && changed && m.length == 0)
	testing.expect(t, grid.row == 1 && grid.column == 128 && grid.lines[1].size == 128)
}

@(test)
typed_erase_validates_before_editing :: proc (t: ^testing.T) {
	grid := Text_Buffer{columns=3, rows=2}
	input: Queue
	m := text_request("abcd")
	session_request(&grid, &input, &m)
	protocol.encode_edit(&m, .Erase_Previous)
	for i in 0..<4 {
		bad := m
		switch i {
		case 0: bad.length = 1
		case 1: bad.length = 3
		case 2: bad.bytes[0] += 1
		case 3: bad.bytes[1] = 255
		}
		status, changed := session_request(&grid, &input, &bad)
		testing.expect(t, status == abi.INVALID && !changed && bad.length == 0)
		testing.expect(t, grid.row == 1 && grid.column == 1 && row_text(&grid.lines[1]) == "d")
	}
	for i in 0..<5 {
		edit := m
		status, changed := session_request(&grid, &input, &edit)
		testing.expect(t, status == 0 && changed == (i < 4) && edit.length == 0)
		if i == 1 {
			testing.expect(t, grid.row == 0 && grid.column == 2 && row_text(&grid.lines[0]) == "ab")
		}
	}
	testing.expect(t, grid.row == 0 && grid.column == 0 && grid.lines[0].size == 0)
}
