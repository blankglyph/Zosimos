package terminal_io

import "os:protocol"

// Negative indices are earlier rows
// in chronological order. Never infer a break from the measured width.
retained_row :: proc "contextless" (doc: ^Text_Buffer, i: int) -> (^Text_Row, bool) {
	h := doc.history
	if i < 0 {
		limit := len(doc.lines)-doc.rows
		line := &doc.lines[doc.rows+(h.next+limit+i)%limit]
		return line,i > -h.count && line.continued
	}
	return &doc.lines[i],h.joined if i == 0 else doc.lines[i].continued
}

retained_size :: proc "contextless" (doc: ^Text_Buffer) -> int {
	n := 0
	for i in -doc.history.count..=doc.row {
		line, soft := retained_row(doc,i)
		n += line.size+int(!soft)
	}
	return n
}

// Trusted, admitted paired grid and separate scratch. Repack stored
// UTF-8 using the session's cluster and byte limits. No application
// requests are replayed. Only a complete result may replace the source.
prepare_grid :: proc "contextless" (doc, next: ^Text_Buffer, columns, rows: int) -> bool {
	if doc == next || doc.layout != .Grid || !doc.history.enabled ||
	   doc.revision == 0 || !valid_geometry(.Grid,columns,rows,0,0) { return false }
	if columns == doc.columns && rows == doc.rows { next^ = doc^; return true }
	if doc.revision == max(u64) { return false }
	next^ = {revision=doc.revision+1,columns=columns,rows=rows,history={enabled=true}}
	pin, offset := -1, 0
	for i in -doc.history.count..=doc.row {
		line, soft := retained_row(doc,i)
		if soft && line.size == 0 { return false }
		if !soft && i > -doc.history.count { next_line(next,false) }
		if !soft { offset += 1 }
		if doc.history.back > 0 && i == -doc.history.back { pin = offset }
		offset += line.size
		text := row_text(line)
		for len(text) > 0 {
			n := protocol.write_size(text)
			if !append_text(next,transmute([]u8)text[:n]) { return false }
			text = text[n:]
		}
	}
	// Ordinary output can evict old rows. Resizing must not silently
	// discard retained text or empty lines, or split the live prompt.
	if retained_size(next) != retained_size(doc) ||
	   tail_start(next) == 0 && next.history.joined { return false }
	next.edit_length, next.cursor_back = doc.edit_length,doc.cursor_back
	x, y, valid := line_position(next.lines[:],next.column,next.row,next.edit_length)
	if !valid || next.cursor_back > next.edit_length { return false }
	// Reserve the whole ASCII edit grant without constructing another
	// Text_Buffer on the session stack. Count the prompt as well.
	suffix := next.edit_length
	for i in y+1..=next.row { suffix -= next.lines[i].size }
	first := min(columns-x,protocol.LINE_MAX)
	if next.lines[y].size-suffix+first > ROW_BYTES ||
	   y-tail_start(next)+(protocol.LINE_MAX-first+columns-1)/columns >= rows { return false }

	// Anchor a scrolled view at the row containing the same first byte.
	// Hard breaks each own a position, including consecutive empty rows.
	// An anchor now in the live area no longer needs a scroll offset.
	if pin >= 0 && history_room(next) > 0 {
		offset = 0
		for i in -next.history.count..<0 {
			line, soft := retained_row(next,i)
			if !soft { offset += 1 }
			if pin >= offset && pin < offset+max(1,line.size) {
				next.history.back, next.history.clipped = -i,doc.history.clipped
				break
			}
			offset += line.size
		}
	}
	return true
}
