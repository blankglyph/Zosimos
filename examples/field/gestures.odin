#+build freestanding
package field

import "os:protocol"

// Build the same installed client with FIELD_INPUT for directed selection.
// Keep the original build as an independent window-v1 caller.
FIELD_INPUT :: #config(FIELD_INPUT,false)
Selection :: struct {
	anchor, saved_anchor, saved_caret: int,
	held: bool,
	last: protocol.Window_Point,
	clipboard: [256]u8,
	length: int,
	image: u64,
}

cancel_drag :: proc "contextless" (p: ^Pad) {
	s := &p.selection
	if s.held {
		s.anchor,p.body.caret,p.changed = s.saved_anchor,s.saved_caret,true
	}
	s.held,s.last = false,{}
}

adjacent :: proc "contextless" (a,b: protocol.Window_Point) -> bool {
	for value,i in a.position { if abs(int(value)-int(b.position[i])) > 4 { return false } }
	return true
}

select_point :: proc "contextless" (p: ^Pad, q: protocol.Window_Point) {
	s,w,e := &p.selection,&p.body,&p.ui.event
	size := e.size
	if q.kind == .Down || q.kind == .Wheel {
		// This example keeps one layout. Never reinterpret an old press
		// after a new document, a content edit or a changed viewport.
		if !protocol.matches_window_view(e,q.view,s.image) { cancel_drag(p); return }
	}
	switch q.kind {
	case .Down:
		old := s.last
		cancel_drag(p)
		y := int(q.position[1])
		if y < PAD || y >= PAD+((int(size[1])-2*PAD-BAR)/STEP)*STEP { return }
		s.saved_caret,s.saved_anchor,s.held = w.caret,s.anchor,true
		place_caret(w,int(size[0]),int(size[1]),int(q.position[0]),y)
		if q.modifiers & protocol.KEY_SHIFT == 0 {
			s.anchor = w.caret
			if old.time_ns != 0 && q.time_ns >= old.time_ns && q.time_ns-old.time_ns <= 500_000_000 && adjacent(old,q) {
				for s.anchor > 0 && w.bytes[s.anchor-1] > ' ' { s.anchor -= 1 }
				for w.caret < w.count && w.bytes[w.caret] > ' ' { w.caret += 1 }
				s.held = false
			} else { s.last = q }
		}
	case .Drag, .Up:
		if !s.held { return }
		if !adjacent(q,s.last) || q.outside != 0 { s.last = {} }
		if q.outside & 4 != 0 { w.caret = 0 }
		else if q.outside & 8 != 0 { w.caret = w.count }
		else {
			y := clamp(int(q.position[1]),PAD,PAD+((int(size[1])-2*PAD-BAR)/STEP)*STEP-1)
			place_caret(w,int(size[0]),int(size[1]),int(q.position[0]),y)
		}
		if q.kind == .Up { s.held = false }
	case .Wheel:
		cancel_drag(p)
		edit(w,.Up if q.wheel > 0 else .Down)
		s.anchor = w.caret
	}
	p.notice,p.changed = "",true
}

// App-local copy and replace. A refused edit leaves both endpoints and
// the old text intact. No clipboard service or device access is needed.
selection_key :: proc "contextless" (p: ^Pad, key,mods: u8) -> Result {
	s,w := &p.selection,&p.body
	if key == protocol.KEY_ESCAPE {
		if s.held { cancel_drag(p) } else { s.anchor = w.caret }
		return .OK
	}
	s.held,s.last = false,{}
	lo,hi := min(s.anchor,w.caret),max(s.anchor,w.caret)
	ctrl := mods & protocol.KEY_CONTROL != 0
	if ctrl && key == 'a' { s.anchor,w.caret = 0,w.count; return .OK }
	if ctrl && (key == 'c' || key == 'x') {
		if hi == lo { return .OK }
		s.length = copy(s.clipboard[:],w.bytes[lo:hi])
		if key == 'c' { p.notice = "Copied"; return .OK }
	}
	b := [1]u8{key}
	insert := ""
	if ctrl && key == 'v' {
		if s.length == 0 { return .OK }
		insert = string(s.clipboard[:s.length])
	} else if !ctrl && (key == 13 || key >= 32 && key <= 126) {
		insert = "\n" if key == 13 else string(b[:])
	} else if !(lo != hi && (key == 4 || key == 8 || ctrl && key == 'x')) {
		if ctrl && key >= 32 { return .Unsupported }
		rc := input(p,key)
		if rc == .OK && (mods & protocol.KEY_SHIFT == 0 || key == 4 || key == 8) { s.anchor = w.caret }
		return rc
	}
	if w.count-(hi-lo)+len(insert) > len(w.bytes) { return .Full }
	copy(w.bytes[lo:],w.bytes[hi:w.count])
	w.count -= hi-lo
	for &b in w.bytes[w.count:] { b = 0 }
	w.caret = lo
	rc := edit(w,.Insert,insert)
	s.anchor = w.caret
	return rc
}
