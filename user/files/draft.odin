package files

import "os:protocol"

DOCUMENT_MAX :: protocol.DRAFT_LIMIT
Draft :: struct {
	bytes: [DOCUMENT_MAX]u8,
	size: int,
	// start and at are byte offsets. Neither ever splits a CRLF pair.
	start, at, line, goal: int,
	checkpoint: int,
	synced: bool,
	earlier_unknown: bool, // Earlier publication warning, independent of the latest receipt.
}

contents :: proc "contextless" (d: ^Draft) -> string {
	return string(d.bytes[:d.size])
}

// Do not decode unsupported documents into a lossy editable form.
validate_text :: proc "contextless" (text: string) -> string {
	if len(text) > DOCUMENT_MAX { return "Document exceeds 4096 bytes." }
	column := 0
	for i := 0; i < len(text); i += 1 {
		c := text[i]
		if c == '\r' && i+1 < len(text) && text[i+1] == '\n' { continue }
		if c == '\n' { column = 0; continue }
		if c < ' ' || c > '~' { return "Use ASCII text and LF or CRLF." }
		column += 1
		if column > protocol.LINE_MAX { return "A line exceeds 256 characters." }
	}
	return ""
}

line_end :: proc "contextless" (d: ^Draft, start: int) -> int {
	end := start
	for end < d.size && d.bytes[end] >= ' ' { end += 1 }
	return end
}

next_start :: proc "contextless" (d: ^Draft, end: int) -> int {
	if end == d.size { return end }
	return end+2 if d.bytes[end] == '\r' else end+1
}

previous_end :: proc "contextless" (d: ^Draft, start: int) -> int {
	return start-2 if start >= 2 && d.bytes[start-2] == '\r' else start-1
}

previous_start :: proc "contextless" (d: ^Draft, start: int) -> int {
	i := start-1
	for i > 0 && d.bytes[i-1] != '\n' { i -= 1 }
	return i
}

// A bounded overlapping move keeps the on-disk representation intact.
// Validate the new line length and total size before changing any bytes.
splice :: proc "contextless" (d: ^Draft, first, last: int, insert: string) {
	shift := len(insert)-(last-first)
	if shift != 0 { copy(d.bytes[first+len(insert):d.size+shift], d.bytes[last:d.size]) }
	copy(d.bytes[first:], transmute([]u8)insert)
	d.size += shift
	d.at = first+len(insert)
}

LINE_FULL :: "Line full (256). Edit or split."
DRAFT_FULL :: "Draft full (4096). Shorten text."
JOIN_FULL :: "Joined line exceeds 256 characters."

edit_key :: proc "contextless" (d: ^Draft, key: u8) -> string {
	end := line_end(d, d.start)
	column := d.at-d.start
	if key == protocol.KEY_UP || key == protocol.KEY_DOWN {
		d.goal = max(d.goal, column)
		if key == protocol.KEY_UP {
			if d.start == 0 { return "" }
			d.start = previous_start(d, d.start)
			d.line -= 1
		} else {
			if end == d.size { return "" }
			d.start = next_start(d, end)
			d.line += 1
		}
		d.at = min(d.start+d.goal, line_end(d, d.start))
		return ""
	}
	d.goal = 0
	switch key {
	case 1: d.at = d.start // Home
	case 5: d.at = end     // End
	case 2, 8, 127: // Left or Backspace
		if d.at > d.start {
			if key == 2 { d.at -= 1 }
			else { splice(d, d.at-1, d.at, "") }
		} else if d.start > 0 {
			prev := previous_start(d, d.start)
			at := previous_end(d, d.start)
			if key != 2 {
				if at-prev + end-d.start > protocol.LINE_MAX { return JOIN_FULL }
				splice(d, at, d.start, "")
			}
			d.at, d.start = at, prev
			d.line -= 1
		}
	case 6, 4: // Right or Delete
		if d.at < end {
			if key == 6 { d.at += 1 }
			else { splice(d, d.at, d.at+1, "") }
		} else if end < d.size {
			next := next_start(d, end)
			if key == 6 {
				d.at, d.start = next, next
				d.line += 1
			} else {
				if column + line_end(d, next)-next > protocol.LINE_MAX { return JOIN_FULL }
				splice(d, end, next, "")
			}
		}
	case 10, 13:
		// Match this line's terminator, or the preceding one at EOF.
		ending := "\r\n"
		if end < d.size {
			if d.bytes[end] == '\n' { ending = "\n" }
		} else if d.start > 0 && previous_end(d, d.start) == d.start-1 { ending = "\n" }
		if d.size+len(ending) > len(d.bytes) { return DRAFT_FULL }
		splice(d, d.at, d.at, ending)
		d.start = d.at
		d.line += 1
	case:
		if key < ' ' || key > '~' { return "" }
		if end-d.start == protocol.LINE_MAX { return LINE_FULL }
		if d.size == len(d.bytes) { return DRAFT_FULL }
		splice(d, d.at, d.at, string([]u8{key}))
	}
	return ""
}
