package terminal_io

Scroll_Position :: struct #packed { count, back: u8 }

scroll_position :: proc "contextless" (doc: ^Text_Buffer) -> Scroll_Position {
	if !doc.history.enabled || history_room(doc) == 0 { return {} }
	return {u8(doc.history.count),u8(doc.history.back)}
}

// Only the paired session opts in. The unused tail of its existing buffer
// holds a ring of completed rows. Views and readers never receive the ring.
History :: struct {
	enabled, clipped: bool,
	// The first live row must stand alone in a snapshot. Keep its
	// connection to the newest retained row here until both scroll.
	joined: bool,
	count, next, back: int,
}

remember_row :: proc "contextless" (doc: ^Text_Buffer) {
	h := &doc.history
	limit := len(doc.lines)-doc.rows
	if !h.enabled || limit <= 0 { return }
	doc.lines[doc.rows+h.next] = doc.lines[0]
	doc.lines[doc.rows+h.next].continued = h.joined
	h.next = (h.next+1)%limit
	h.count = min(h.count+1,limit)
	if h.back > 0 {
		if h.back == limit { h.clipped = true }
		else { h.back += 1 }
	}
}

// Protect the entire logical tail, including any prompt before the
// editable suffix and every row of a multiline editor frame.
tail_start :: proc "contextless" (doc: ^Text_Buffer) -> int {
	top := doc.row
	for top > 0 && doc.lines[top].continued { top -= 1 }
	return top
}

history_room :: proc "contextless" (doc: ^Text_Buffer) -> int {
	// A shorter edit can leave free rows below the tail. Only a frozen
	// history view may use them. Keep one row for the separator.
	height := doc.row-tail_start(doc)+1
	return max(0,doc.rows-height-1)
}

scroll_rows :: proc "contextless" (doc: ^Text_Buffer, delta: int) -> bool {
	h := &doc.history
	if !h.enabled || doc.revision == max(u64) { return false }
	back := clamp(h.back+clamp(delta,-h.count,h.count),0,h.count)
	if back > 0 && history_room(doc) == 0 || h.back == back { return false }
	h.back, h.clipped = back, false
	doc.revision += 1
	return true
}

// Compose only at the start of a frozen transfer. No history marker or
// review position enters the writer's coordinate space.
visible_rows :: proc "contextless" (doc: ^Text_Buffer, rows: []Text_Row) -> int {
	h := doc.history
	if h.back == 0 || history_room(doc) == 0 {
		copy(rows,doc.lines[:doc.row+1])
		return doc.row
	}
	// Pin the first reviewed row. Stop before the prompt even if
	// there are fewer rows before it than the viewport could hold.
	top := tail_start(doc)
	room := min(history_room(doc),top+h.back)
	for &line, i in rows[:room] {
		offset := i-h.back
		if offset < 0 {
			limit := len(doc.lines)-doc.rows
			line = doc.lines[doc.rows+(h.next+limit+offset)%limit]
		} else {
			line = doc.lines[offset]
			if offset == 0 { line.continued = h.joined }
		}
		// Erasing back to the top can empty a former continuation.
		// Snapshot v6 only permits that flag on a nonempty row.
		if line.size == 0 { line.continued = false }
	}
	rows[0].continued = false
	marker := "-- earlier output / live below --"
	if h.clipped { marker = "-- oldest kept / live below --" }
	rows[room] = {}
	rows[room].size = copy(rows[room].bytes[:doc.columns],transmute([]u8)marker)
	count := copy(rows[room+1:],doc.lines[top:doc.row+1])
	return room+count
}
