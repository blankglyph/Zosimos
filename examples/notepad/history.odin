package notepad

import "base:runtime"
import ui "os:controls"
import "os:protocol"

// At the current whole-file limit a pair of value copies is small.
// Neither history nor the clipboard borrows from a draft or a save.
Position :: struct {
	text: Text,
	place: ui.Selection,
}
Change :: struct { before,after: Position }
HISTORY_LIMIT :: 64
NO_MEMORY :: "No undo memory. Free memory and retry"
History :: struct {
	entries: [dynamic]Change,
	start,used,cursor: int,
}

remember :: proc "contextless" (h: ^History, change: Change) -> bool {
	if h == nil { return false }
	if h.cursor == len(h.entries) && h.cursor < HISTORY_LIMIT {
		context = runtime.default_context()
		if resize(&h.entries,max(4,2*h.cursor)) != nil { return false }
	}
	if h.cursor == HISTORY_LIMIT {
		h.start = (h.start+1)%HISTORY_LIMIT
		h.cursor -= 1
	}
	h.entries[(h.start+h.cursor)%HISTORY_LIMIT] = change
	h.cursor += 1
	h.used = h.cursor
	return true
}

restore :: proc "contextless" (m: ^Editor, state: Position) {
	m.edited,m.refused = true,.None
	m.text,m.place = state.text,state.place
	m.dirty,m.notice = !same_text(&m.text,&m.base),""
	follow(m)
}

history_step :: proc "contextless" (m: ^Editor, redo: bool) {
	if m.access == .Read { m.notice = "Read only. File unchanged"; return }
	h := m.history
	if h == nil { return }
	if redo {
		if h.cursor == h.used { return }
		restore(m,h.entries[(h.start+h.cursor)%HISTORY_LIMIT].after)
		h.cursor += 1
	} else {
		if h.cursor == 0 { return }
		h.cursor -= 1
		restore(m,h.entries[(h.start+h.cursor)%HISTORY_LIMIT].before)
	}
}

// Prepare the whole edit before changing the document, selection, redo
// branch or cut buffer. A refused expansion leaves the action retryable.
replace :: proc "contextless" (m: ^Editor, lo,hi: int, data: []u8) -> bool {
	if m.access == .None { m.notice = "Ctrl+N new / Ctrl+O open / F4 choose"; return false }
	if m.access == .Read { m.notice = "Read only. File unchanged"; return false }
	t := &m.text
	n := t.length-(hi-lo)+len(data)
	if n > len(t.bytes) {
		m.notice,m.refused = "Full at 256 bytes",.Limit
		return false
	}
	next := Text{length=n,caret=lo+len(data)}
	copy(next.bytes[:lo],t.bytes[:lo])
	copy(next.bytes[lo:next.caret],data)
	copy(next.bytes[next.caret:n],t.bytes[hi:t.length])
	after := Position{next,{anchor=next.caret,first=m.place.first}}
	if !same_text(t,&next) && !remember(m.history,{{t^,m.place},after}) {
		m.notice,m.refused = NO_MEMORY,.Memory
		return false
	}
	restore(m,after)
	return true
}

// The clipboard belongs to this running app. A document switch keeps
// only explicitly copied text, never an undo route into the old file.
command :: proc "contextless" (m: ^Editor, k,modifiers: u8) {
	if m.focus != .Body || m.access == .None { return }
	t := &m.text
	lo,hi := min(t.caret,m.place.anchor),max(t.caret,m.place.anchor)
	switch k {
	case 'a','A':
		m.place.anchor,t.caret = 0,t.length
		follow(m)
	case 'c','C','x','X':
		if lo == hi { return }
		clip := Text{length=hi-lo}
		copy(clip.bytes[:],t.bytes[lo:hi])
		if k == 'x' || k == 'X' {
			if !replace(m,lo,hi,nil) { return }
		}
		m.clip = clip
	case 'v','V':
		if m.clip.length > 0 { replace(m,lo,hi,m.clip.bytes[:m.clip.length]) }
	case 'z','Z','y','Y':
		history_step(m,k == 'y' || k == 'Y' || modifiers & protocol.KEY_SHIFT != 0)
	}
}
