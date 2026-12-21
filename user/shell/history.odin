package shell

import "os:protocol"

// Private to one shell, including a nested workspace. Keep the original
// spelling because split removes quotes and escapes in place.
History_Line :: struct {
	text: [LINE_LIMIT]u8,
	length: int,
}

History :: struct {
	lines: [32]History_Line,
	next, count: int,
}

Recall :: struct {
	depth: int, // zero is the current draft
	draft: History_Line,
	cursor: int,
}

previous :: proc "contextless" (h: ^History, depth: int) -> ^History_Line {
	return &h.lines[(h.next + len(h.lines) - depth) % len(h.lines)]
}

remember :: proc "contextless" (h: ^History, line: []u8) {
	if len(line) > LINE_LIMIT { return }
	first := 0
	for first < len(line) && line[first] == ' ' { first += 1 }
	if first == len(line) { return }
	if h.count > 0 {
		last := previous(h, 1)
		if string(line) == string(last.text[:last.length]) { return }
	}
	entry := &h.lines[h.next]
	entry.length = copy(entry.text[:], line)
	h.next = (h.next+1) % len(h.lines)
	h.count = min(h.count+1, len(h.lines))
}

// Browse copies. Editing a recalled command never mutates the ring or
// the original draft. Returning to depth zero restores its caret too.
recall :: proc "contextless" (h: ^History, r: ^Recall, key: u8, buf: ^[LINE_LIMIT]u8, length, cursor: ^int) -> bool {
	switch key {
	case protocol.KEY_UP:
		if r.depth == h.count { return false }
		if r.depth == 0 {
			r.draft.length = copy(r.draft.text[:], buf[:length^])
			r.cursor = cursor^
		}
		r.depth += 1
	case protocol.KEY_DOWN:
		if r.depth == 0 { return false }
		r.depth -= 1
	case: return false
	}
	if r.depth == 0 {
		length^ = copy(buf[:], r.draft.text[:r.draft.length])
		cursor^ = r.cursor
	} else {
		line := previous(h, r.depth)
		length^ = copy(buf[:], line.text[:line.length])
		cursor^ = length^
	}
	return true
}
