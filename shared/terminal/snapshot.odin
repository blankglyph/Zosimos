package terminal_io

import "os:abi"
import "os:protocol"
import "core:unicode/utf8"

// Private, pull-based screen transfer for graphical terminals. This
// describes a view of the session. Application READ and WRITE are separate.
// Send original text in complete rows. Each little-endian u16 counts bytes
// with its high bit set for a soft continuation. Unused capacity stays private.
SNAPSHOT_VERSION :: 6
Screen_Header :: struct #packed {
	id: u64,
	version: u8,
	layout: protocol.Terminal_Layout,
	first: u16,
	columns, rows, column, row: u8,
	cursor_back: u16,
	revision: u64,
	track: Scroll_Position,
}
#assert(size_of(Screen_Header) == 28)
#assert(len(Line) <= max(u8) && len(Terminal{}.lines) <= max(u8))
#assert(size_of(Screen_Header)+2+ROW_BYTES <= len(abi.Payload))

Screen_Transfer :: Screen_Rows(len(Text_Buffer{}.lines))
Screen_Rows :: struct($N: int) {
	header: Screen_Header,
	last_id: u64, // Receiver only. Survives discarding an incomplete transfer.
	lines: [N]Text_Row,
}

valid_geometry :: proc "contextless" (layout: protocol.Terminal_Layout, columns, rows, column, row: int) -> bool {
	if rows < 1 || rows > len(Text_Buffer{}.lines) || row < 0 || row >= rows { return false }
	if layout == .Flow { return columns == 0 && column == 0 }
	return layout == .Grid && columns >= 1 && columns <= len(Line) && column >= 0 && column <= columns
}

valid_screen :: proc "contextless" (h: Screen_Header) -> bool {
	return h.version == SNAPSHOT_VERSION && h.id > 0 && h.revision > 0 && h.first <= u16(h.row) &&
	       h.track.back <= h.track.count && int(h.track.count)+int(h.rows) <= len(Text_Buffer{}.lines) &&
	       (h.track == {} || h.layout == .Grid && h.rows >= 3 && (h.track.back == 0 || h.row >= 2)) &&
	       h.cursor_back <= protocol.LINE_MAX && (h.layout == .Grid || h.cursor_back == 0) &&
	       valid_geometry(h.layout, int(h.columns), int(h.rows), int(h.column), int(h.row))
}

screen_request :: proc "contextless" (m: ^abi.Message, op: u64, pending: ^Screen_Transfer, layout: protocol.Terminal_Layout = .Grid) {
	h := Screen_Header{version=SNAPSHOT_VERSION, layout=layout, id=pending.header.id,
	                   first=pending.header.first, revision=pending.header.revision}
	m^ = abi.Message{op=op, length=size_of(h)}
	copy(m.bytes[:], (cast(^[size_of(h)]u8)&h)[:])
}

// One bounded frozen copy for the single attached view. Starting a new read
// supersedes an abandoned transfer. The live text remains writable throughout.
screen_reply :: proc "contextless" (state: ^Screen_Rows($N), doc: ^Text_Buffer, m: ^abi.Message) -> (ok, began: bool) {
	req: Screen_Header
	if m.length != size_of(req) { return false, false }
	copy((cast(^[size_of(req)]u8)&req)[:], m.bytes[:size_of(req)])
	if req.version != SNAPSHOT_VERSION || req.layout != doc.layout || req.columns != 0 || req.rows != 0 ||
	   req.column != 0 || req.row != 0 || req.cursor_back != 0 || req.track != {} { return false, false }
	if req.id == 0 {
		if doc.rows > N || req.first != 0 || req.revision != 0 || doc.revision == 0 || state.header.id == max(u64) ||
		   !valid_geometry(doc.layout, doc.columns, doc.rows, doc.column, doc.row) {
			return false, false
		}
		// The reviewed tail can sit below the writer's row. Freeze the
		// matching caret and rows together, including across packet splits.
		row := visible_rows(doc,state.lines[:doc.rows])
		state.header = {state.header.id+1, SNAPSHOT_VERSION, doc.layout, 0, u8(doc.columns), u8(doc.rows),
		                u8(doc.column), u8(row), u16(doc.cursor_back), doc.revision,scroll_position(doc)}
	} else if int(state.header.rows) > N || req.layout != state.header.layout || req.id != state.header.id ||
	          req.revision != state.header.revision || req.first != state.header.first || !valid_screen(state.header) {
		return false, false
	}
	h := state.header
	m^ = abi.Message{op=m.op}
	copy(m.bytes[:], (cast(^[size_of(h)]u8)&h)[:])
	at := size_of(h)
	for int(state.header.first) <= int(h.row) {
		line := &state.lines[state.header.first]
		if line.size < 0 || line.size > ROW_BYTES { return false, false }
		if at+2+line.size > len(m.bytes) { break }
		m.bytes[at], m.bytes[at+1] = u8(line.size), u8(line.size>>8)
		if line.continued { m.bytes[at+1] |= 0x80 }
		at += 2
		at += copy(m.bytes[at:], line.bytes[:line.size])
		state.header.first += 1
	}
	m.length = u64(at)
	return true, req.id == 0
}

// A failed packet can dirty scratch bytes, but never advances the read
// or publishes a partial screen. Retrying replaces those same rows.
accept_screen :: proc "contextless" (pending: ^Screen_Transfer, doc: ^Text_Buffer, m: ^abi.Message) -> (ok, complete: bool) {
	h: Screen_Header
	if m.length <= size_of(h) || m.length > len(m.bytes) { return false, false }
	copy((cast(^[size_of(h)]u8)&h)[:], m.bytes[:size_of(h)])
	if !valid_screen(h) || h.layout != doc.layout || int(h.columns) != doc.columns ||
	   int(h.rows) != doc.rows { return false, false }
	if pending.header.id == 0 {
		if h.first != 0 || h.id <= pending.last_id || h.revision < doc.revision { return false, false }
	} else if pending.header != h {
		return false, false
	}
	at, end := size_of(h), int(m.length)
	for at < end {
		if at+2 > end || h.first > u16(h.row) { return false, false }
		size := int(m.bytes[at]) | int(m.bytes[at+1]&0x7f)<<8
		continued := m.bytes[at+1]&0x80 != 0
		at += 2
		if size > ROW_BYTES || size > end-at || continued && (h.layout == .Flow || h.first == 0 || size == 0) {
			return false, false
		}
		src := m.bytes[at:at+size]
		if !utf8.valid_string(string(src)) { return false, false }
		for c in src { if c == '\n' || c == '\r' { return false, false } }
		line := &pending.lines[h.first]
		line^ = {size=size, continued=continued}
		copy(line.bytes[:], src)
		if h.layout == .Grid {
			width, _, _ := measure_row(line)
			if width > int(h.columns) || h.first == u16(h.row) && width != int(h.column) { return false, false }
		}
		h.first += 1
		at += size
	}
	if h.first <= u16(h.row) {
		pending.last_id = h.id
		pending.header = h
		return true, false
	}
	_, _, valid := line_position(pending.lines[:], int(h.column), int(h.row), int(h.cursor_back))
	if !valid { return false, false }
	// A new transfer may repeat an unchanged revision (e.g. refocus).
	// Never let different content silently replace that same base.
	if h.revision == doc.revision && (h.track != doc.track ||
	   !same_content(doc, pending.lines[:], int(h.column), int(h.row), int(h.cursor_back))) {
		return false, false
	}
	pending.last_id = h.id
	doc.revision = h.revision
	doc.track = h.track
	doc.cursor_back = int(h.cursor_back)
	doc.column, doc.row = int(h.column), int(h.row)
	for &line, i in doc.lines[:doc.rows] {
		if i <= doc.row { line = pending.lines[i] } else { line = {} }
	}
	pending.header = {}
	return true, true
}
