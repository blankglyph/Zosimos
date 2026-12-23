package shell

import "os:abi"
import rt "os:native"
import "os:protocol"
import fs "os:storage"

// A suggested spelling is only a starting point. Resolve the path the
// user confirms in this shell's namespace and require a new final name.
leaf_start :: proc "contextless" (path: string) -> int {
	i := len(path)
	for i > 0 && path[i-1] != '/' { i -= 1 }
	return i
}

suggest_copy :: proc "contextless" (buf: []u8, path: string) -> int {
	suffix := "-copy"
	start := leaf_start(path)
	if !fs.valid_name(path[start:]) || len(path)+len(suffix) > len(buf) ||
	   len(path)-start+len(suffix) > 255 { return 0 }
	at := len(path)
	for i := len(path)-1; i > start; i -= 1 {
		if path[i] == '.' { at = i; break }
	}
	n := copy(buf, transmute([]u8)path[:at])
	n += copy(buf[n:], transmute([]u8)suffix)
	return n+copy(buf[n:], transmute([]u8)path[at:])
}

prepare_copy :: proc "contextless" (path: string, guard: int) -> int {
	p: Path
	if !fs.valid_name(path[leaf_start(path):]) || normalize(&p, path) != "" { return abi.INVALID }
	name := pop(&p)
	if name == "" { return abi.INVALID }
	operation.picker_guard = guard
	defer { operation.picker_guard = 0 }
	dir := walk(&p)
	if dir < 0 { return dir }
	defer rt.close(dir)
	return fs.prepare_create(dir, name, false, guard)
}

draw_picker :: proc "contextless" (line: int, text: []u8, at: int, suggested, full: bool) -> int {
	hint := "Save As   Enter saves   Esc cancels"
	if suggested { hint = "Save As  Type to replace  Enter OK  Esc back" }
	if full { hint = "Path full. Shorten it or press Esc." }
	if line <= 0 {
		print("\r\n"); print(hint); print("\r\n> ")
		print(string(text[:at]))
		if at < len(text) { print("|"); print(string(text[at:])) }
		return 0
	}
	frame: [protocol.LINE_MAX]u8
	header :: 44
	for &c in frame[:header] { c = ' ' }
	copy(frame[:header], transmute([]u8)hint)
	// Allow the same 256-byte path as a command, including a caret at EOF.
	width :: protocol.LINE_MAX-header-2
	start := max(0, at-width)
	end := min(len(text), start+width)
	frame[header] = '<' if start > 0 else '>'
	n := header+1+copy(frame[header+1:], text[start:end])
	if end < len(text) { frame[n] = '>'; n += 1 }
	return rt.replace_line(line, frame[:n], header+1+at-start)
}

pick_destination :: proc "contextless" (child, guard, input, line: int, source: string) -> int {
	buf: [LINE_LIMIT]u8
	n := suggest_copy(buf[:], source)
	at, suggested, full := n, n != 0, false
	defer { if line > 0 { rt.replace_line(line, nil, 0) } }
	// The first READ activates the pair. Stop waiting even if Ctrl+C
	// terminates the editor while the shell is accepting a destination.
	key: [1]u8
	for {
		_, rc := rt.try_read(input, key[:])
		if rc != 0 && rc != abi.WOULD_BLOCK { return rc }
		if status := draw_picker(line, buf[:n], at, suggested, full); status != 0 { return status }
		for rc == abi.WOULD_BLOCK {
			events, status := rt.wait_events([]int{child, input})
			if status != 0 { return status }
			if rt.is_ready(&events, child) || events.result.closed != 0 { return abi.CLOSED }
			_, rc = rt.try_read(input, key[:])
		}
		if rc != 0 { return rc }
		c := key[0]
		if c == protocol.KEY_ESCAPE { return abi.CANCELLED }
		if c == 13 || c == 10 {
			if full { continue }
			path := string(buf[:n])
			result := prepare_copy(path, guard)
			if result > 0 {
				// Keep the chosen name visible alongside the eventual result,
				// especially if publication later loses its acknowledgement.
				if line > 0 { rt.replace_line(line, nil, 0) }
				else { print("\r\n") }
				print("Save As > "); print(path); print("\r\n")
			}
			return result
		}
		if suggested && c >= ' ' && c < 127 { n, at = 0, 0 }
		suggested = false
		if protocol.edit_key(buf[:], &n, &at, c) == abi.NO_SPACE { full = true }
		if n < len(buf) { full = false }
	}
}

// The picker is a temporary activation inside the tracked editor job.
// Only the shell holds its controller. Return each replacement grant once.
Picker :: struct {
	child, control: int,
	source: string,
	reader, line: int,
	// The current document and one provisional Save As target.
	docs: [2]int,
	save: Save_Receipt,
	recovering: bool,
}

picker_request :: proc "contextless" (p: ^Picker, action: protocol.Save_As_Request) -> int {
	switch action {
	case .Reader:
		if p.reader <= 0 { return abi.DENIED }
		h := p.reader
		p.reader = 0
		return h
	case .Line:
		if p.reader != 0 || p.line <= 0 { return abi.DENIED }
		h := p.line
		p.line = 0
		return h
	case .Choose, .Choose_First:
		when #config(RECOVERY_TEST, false) {
			if p.source == "lost-shell" { rt.startup().version = 0 } // Editor still running.
		}
		if p.reader != 0 || p.line != 0 { return abi.BUSY }
		guard := rt.accept_endpoint(protocol.SAVE_AS_LIFETIME, abi.REPLY_VALUE)
		if guard < 0 { return guard }
		defer rt.close(guard)
		if p.control <= 0 { return pick_destination(p.child, guard, keyboard, line_editor, p.source) }
		input, line := rt.foreground_pair(p.control, .Rotate)
		if input < 0 { return input }
		result := pick_destination(p.child, guard, input, line, p.source)
		rt.close(input)
		rt.close(line)
		p.reader, p.line = rt.foreground_pair(p.control, .Rotate)
		return result
	}
	return abi.INVALID
}

serve_picker :: proc "contextless" (child, control: int, source: string, doc: int, prior: Save_Receipt, check: bool) {
	p := Picker{child=child, control=control, source=source, docs={doc, 0}, save=prior, recovering=check}
	defer {
		for h in p.docs { if h > 0 { rt.close(h) } }
		if p.reader > 0 { rt.close(p.reader) }
		if p.line > 0 { rt.close(p.line) }
	}
	for {
		events, rc := rt.wait_events([]int{abi.SELF, child})
		if rc != 0 || rt.is_ready(&events, child) || rt.is_closed(&events, child) { return }
		m, offers := rt.receive_offers(poll=true)
		if m == nil { continue }
		action, ok := protocol.save_as_request(m, offers)
		result := abi.INVALID
		if ok {
			result = picker_request(&p, action)
			if result > 0 && (action == .Choose || action == .Choose_First) {
				slot := int(action == .Choose)
				result = keep_selected(&p, slot, result)
			}
			m^ = {}
		} else if m.op == protocol.SAVE_AS_METHOD && offers == 0 {
			reply_save(&p, m)
			continue
		}
		if result < 0 { rt.reply(result); continue }
		// A provider can disappear between preparing the name and REPLY.
		status := rt.try_reply(0, result)
		if status != 0 {
			rt.close(result)
			if status != abi.ABANDONED { rt.reply(status) }
		}
	}
}
