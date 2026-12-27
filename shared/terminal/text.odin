package terminal_io

import "core:unicode/utf8"
import "os:protocol"

// Logical rows outlive the view, fonts and glyph IDs. A soft line break
// is distinct from a newline. Preserve the spelling of every text cluster.
ROW_BYTES :: 480
Text_Row :: struct {
	bytes: [ROW_BYTES]u8,
	size: int,
	continued: bool,
}

Text_Buffer :: struct {
	revision: u64, // Session-local. Zero in a view until its first complete snapshot.
	// Grid stores rows with soft wraps. Flow stores hard paragraphs only,
	// with columns and column always zero. Its cursor is at the byte tail.
	layout: protocol.Terminal_Layout,
	columns, rows, column, row: int,
	edit_length, cursor_back: int, // Grid only. Row and column still mark the output tail.
	history: History,
	track: Scroll_Position, // Receiver only, no access to hidden rows.
	lines: [len(Terminal{}.lines)]Text_Row,
}

row_text :: proc "contextless" (line: ^Text_Row) -> string {
	return string(line.bytes[:line.size])
}

// Compare only what a snapshot exposes. A shorter line can leave old
// bytes in storage. Edit authority and unused capacity are private.
same_content :: proc "contextless" (doc: ^Text_Buffer, lines: []Text_Row, column, row, back: int) -> bool {
	if doc.column != column || doc.row != row || doc.cursor_back != back { return false }
	for &line, i in lines[:row+1] {
		if line.continued != doc.lines[i].continued || row_text(&line) != row_text(&doc.lines[i]) {
			return false
		}
	}
	return true
}

Clusters :: struct {
	rest: string,
	run: utf8.Grapheme_Iterator,
}

// Isolate inert C0/C1 controls before segmentation. Otherwise the Odin
// iterator can lose the emoji or Indic context of the following scalar,
// and a row measured after wrapping can disagree with the original run.
next_cluster :: proc "contextless" (it: ^Clusters) -> (text: string, width: int, ok: bool) {
	context = {}
	for {
		if len(it.run.str) > 0 {
			part, cluster, more := utf8.decode_grapheme_iterate(&it.run)
			// Provisional cell widths are independent of font metrics.
			if more { return part, clamp(cluster.width, 1, 2), true }
			it.run = {}
		}
		if len(it.rest) == 0 { return "", 0, false }
		end := len(it.rest)
		for c, at in it.rest {
			if c < 32 || (c >= 127 && c <= 159) {
				end = at
				break
			}
		}
		if end == 0 {
			_, size := utf8.decode_rune(it.rest)
			part := it.rest[:size]
			it.rest = it.rest[size:]
			return part, 1, true
		}
		it.run.str = it.rest[:end]
		it.rest = it.rest[end:]
	}
}

measure_row :: proc "contextless" (line: ^Text_Row) -> (columns, last_byte, last_column: int) {
	it := Clusters{rest=row_text(line)}
	at := 0
	for part, width in next_cluster(&it) {
		last_byte = at
		at += len(part)
		last_column = columns
		columns += width
	}
	return
}

next_line :: proc "contextless" (doc: ^Text_Buffer, continued: bool) {
	if doc.row+1 < doc.rows {
		doc.row += 1
	} else {
		remember_row(doc)
		for i in 1..<doc.rows { doc.lines[i-1] = doc.lines[i] }
		if doc.history.count > 0 {
			doc.history.joined = doc.lines[0].continued if doc.rows > 1 else continued
		}
		doc.lines[0].continued = false
	}
	doc.lines[doc.row] = {continued=continued && doc.row > 0}
	doc.column = 0
}

// A new request can extend the previous cluster even at the right edge.
// Re-segment only the open row and the new bytes. The caller commits all
// changes together after checking the byte and column budgets.
append_text :: proc "contextless" (doc: ^Text_Buffer, src: []u8) -> bool {
	if len(src) > protocol.MAX_WRITE { return false }
	current := &doc.lines[doc.row]
	buf: [ROW_BYTES+protocol.MAX_WRITE]u8
	n := copy(buf[:], current.bytes[:current.size])
	for c in src {
		if c == '\r' { continue } // CRLF and LF both advance one line.
		buf[n] = c
		n += 1
	}
	current.size, doc.column = 0, 0
	// Hard breaks end all segmentation context. Start the next line
	// the same way a detached view will when it measures each row.
	start := 0
	for c, i in buf[:n] {
		if c != '\n' { continue }
		if !append_line(doc, string(buf[start:i])) { return false }
		next_line(doc, false)
		start = i+1
	}
	return append_line(doc, string(buf[start:n]))
}

append_line :: proc "contextless" (doc: ^Text_Buffer, text: string) -> bool {
	if doc.layout == .Flow {
		if len(text) > ROW_BYTES { return false }
		line := &doc.lines[doc.row]
		line.size = copy(line.bytes[:], transmute([]u8)text)
		return true
	}
	it := Clusters{rest=text}
	offset := 0
	for part, width in next_cluster(&it) {
		if width > doc.columns { return false }
		if doc.column+width > doc.columns {
			next_line(doc, true)
			// The view measures each row independently. Revisit the
			// overflowing cluster with exactly the context it will have there.
			it = {rest=text[offset:]}
			continue
		}
		line := &doc.lines[doc.row]
		if len(part) > len(line.bytes)-line.size { return false }
		line.size += copy(line.bytes[line.size:], transmute([]u8)part)
		doc.column += width
		offset += len(part)
	}
	return true
}

erase_previous :: proc "contextless" (doc: ^Text_Buffer) -> bool {
	line := &doc.lines[doc.row]
	if line.size == 0 { return false }
	_, at, column := measure_row(line)
	if doc.layout == .Flow {
		line.size = at
		return true
	}
	line.size, doc.column = at, column
	if at == 0 && line.continued && doc.row > 0 {
		line^ = {}
		doc.row -= 1
		doc.column, _, _ = measure_row(&doc.lines[doc.row])
	}
	return true
}

// Walk only a printable ASCII suffix, across soft wraps but never across
// a hard break. The screen transfer uses this same check before publication.
line_position :: proc "contextless" (lines: []Text_Row, column, row, back: int) -> (int, int, bool) {
	x, y, left := column, row, back
	if left < 0 || left > protocol.LINE_MAX { return 0, 0, false }
	for left > 0 {
		line := &lines[y]
		n := min(left, line.size)
		if n > x { return 0, 0, false }
		for c in line.bytes[line.size-n:line.size] {
			if c < 32 || c >= 127 { return 0, 0, false }
		}
		x -= n
		left -= n
		if left == 0 { break }
		if !line.continued || y == 0 { return 0, 0, false }
		y -= 1
		x, _, _ = measure_row(&lines[y])
	}
	return x, y, true
}

// The session counts editable bytes itself. A client cannot choose a
// start offset or reach earlier output. The caller stages the whole change.
replace_line :: proc "contextless" (doc: ^Text_Buffer, text: []u8, cursor: int) -> bool {
	if doc.layout != .Grid { return false }
	x, y, ok := line_position(doc.lines[:], doc.column, doc.row, doc.edit_length)
	if !ok { return false }
	left := doc.edit_length
	for doc.row > y {
		left -= doc.lines[doc.row].size
		doc.lines[doc.row] = {}
		doc.row -= 1
	}
	doc.lines[y].size -= left
	doc.column = x
	if doc.lines[y].size == 0 && doc.lines[y].continued {
		doc.lines[y] = {}
		doc.row -= 1
		doc.column, _, _ = measure_row(&doc.lines[doc.row])
	}
	if !append_text(doc, text) { return false }
	doc.edit_length = len(text)
	doc.cursor_back = len(text)-cursor
	_, _, fits := line_position(doc.lines[:], doc.column, doc.row, len(text))
	return fits
}
