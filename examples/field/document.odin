// One serialized owner, one active document. No OS imports or retained pixels.
package field

INITIAL :: "Field notes\n\nLow tide at North Pier.\nThree gulls above the bay."
Window :: struct {
	open, focused: bool,
	bytes: [256]u8,
	count, caret: int,
}
#assert(len(INITIAL) <= len(Window{}.bytes))

Result :: enum { OK, Closed, Already_Open, Inactive, Unsupported, Full, Needs_Discard, Too_Small, Bad_Buffer }
Edit :: enum { Insert, Enter, Left, Right, Home, End, Up, Down, Backspace, Delete }

start :: proc "contextless" (w: ^Window) -> Result {
	if w.open { return .Already_Open }
	w^ = {open=true, count=len(INITIAL), caret=len(INITIAL)}
	copy(w.bytes[:], transmute([]u8)string(INITIAL))
	return .OK
}

focus :: proc "contextless" (w: ^Window, active: bool) -> Result {
	if !w.open { return .Closed }
	w.focused = active
	return .OK
}

text :: proc "contextless" (w: ^Window) -> string {
	return string(w.bytes[:w.count])
}

// A refused close keeps the draft intact. Discard is an explicit local action.
finish :: proc "contextless" (w: ^Window, discard := false) -> Result {
	if !w.open { return .Closed }
	if !discard && text(w) != INITIAL { return .Needs_Discard }
	w^ = {}
	return .OK
}

line_start :: proc "contextless" (w: ^Window, at: int) -> int {
	n := at
	for n > 0 && w.bytes[n-1] != '\n' { n -= 1 }
	return n
}

line_end :: proc "contextless" (w: ^Window, at: int) -> int {
	n := at
	for n < w.count && w.bytes[n] != '\n' { n += 1 }
	return n
}

// The synthetic pad only accepts characters its bundled masks can show.
// Validate an insertion as a unit before changing the caret or any bytes.
edit :: proc "contextless" (w: ^Window, op: Edit, input := "") -> Result {
	if !w.open { return .Closed }
	if !w.focused { return .Inactive }
	if input != "" && op != .Insert { return .Unsupported }
	i := w.caret
	switch op {
	case .Left:  w.caret = max(0, i-1)
	case .Right: w.caret = min(w.count, i+1)
	case .Home:  w.caret = line_start(w,i)
	case .End:   w.caret = line_end(w,i)
	case .Up, .Down:
		left := line_start(w,i)
		next := left
		if op == .Up && left > 0 { next = line_start(w,left-1) }
		if op == .Down {
			right := line_end(w,i)
			if right < w.count { next = right+1 }
		}
		w.caret = min(next+i-left,line_end(w,next))
	case .Backspace, .Delete:
		if op == .Backspace {
			if i == 0 { return .OK }
			i -= 1
		}
		if i == w.count { return .OK }
		copy(w.bytes[i:], w.bytes[i+1:w.count])
		w.count -= 1
		w.bytes[w.count] = 0
		w.caret = i
	case .Insert, .Enter:
		s := "\n" if op == .Enter else input
		if len(s) > len(w.bytes)-w.count { return .Full }
		for ch in transmute([]u8)s {
			if ch != '\n' && (ch < 32 || ch > 126) { return .Unsupported }
		}
		// Materialize the new value separately, even if s borrows this draft.
		next: [len(Window{}.bytes)]u8
		copy(next[:],w.bytes[:i])
		copy(next[i:],transmute([]u8)s)
		copy(next[i+len(s):],w.bytes[i:w.count])
		w.bytes = next
		w.count += len(s)
		w.caret = i+len(s)
	}
	return .OK
}
