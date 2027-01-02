package files

import "os:abi"
import rt "os:native"
import "os:protocol"
import fs "os:storage"

DAMAGED_DRAFT :: "Damaged volume. ^K Save As elsewhere"

load_issue :: proc "contextless" (code: int, reload: bool) -> string {
	if code == fs.CORRUPT { return DAMAGED_DRAFT if reload else "damaged data. Check storage." }
	return fs.error_text(code)
}

// A short read, revision change or unsupported byte must leave the
// current draft and its base revision intact, even during reload.
load_document :: proc "contextless" (doc: int, target: ^Draft, reload := false) -> (u64, string) {
	h, rc := fs.stat(doc)
	if rc != 0 { return 0, load_issue(rc, reload) }
	if h.length > DOCUMENT_MAX { return 0, "Document exceeds 4096 bytes." }
	candidate: Draft
	for candidate.size < int(h.length) {
		_, data, status := fs.rpc(doc, {action=.Read, offset=u64(candidate.size), revision=h.revision})
		if status != 0 { return 0, load_issue(status, reload) }
		if len(data) == 0 || len(data) > int(h.length)-candidate.size { return 0, "Incomplete document. Try again." }
		candidate.size += copy(candidate.bytes[candidate.size:], transmute([]u8)data)
	}
	if issue := validate_text(contents(&candidate)); issue != "" { return 0, issue }
	target^ = candidate
	return h.revision, ""
}

// The fixed M5 grid wraps one printable suffix at 44 columns. Keep
// five numbered rows and the action bar in a single atomic LINE_EDIT.
// Padding and clipping indicators are never part of the stored text.
COLUMNS :: 44
VISIBLE :: 5
GUTTER :: 6
WIDTH :: COLUMNS-GUTTER-1
STATUS :: COLUMNS*VISIBLE
HELP :: "^S Save  ^K Save As  ^R Load ^Q Quit"
QUIT_PROMPT :: "^S Save & quit ^Q Discard Esc Cancel"
#assert(STATUS+len(QUIT_PROMPT) <= protocol.LINE_MAX)
#assert(STATUS+len(HELP) <= protocol.LINE_MAX)
#assert(STATUS+len(DAMAGED_DRAFT) <= protocol.LINE_MAX)

// The receipt answers only the last publication, even on the first frame.
recovery_status :: proc "contextless" (code: int, earlier: bool) -> string {
	switch code {
	case protocol.SAVE_CONFIRMED:
		return "Durable. Older unknown. ^S Save As" if earlier else "Prior save durable. ^S Save As"
	case protocol.SAVE_ABSENT:
		return "Absent. Older unknown. ^S Save As" if earlier else "Prior save absent. ^S Save As"
	}
	return "Prior save unknown. ^S Save As"
}

viewport :: proc "contextless" (d: ^Draft, frame: ^[protocol.LINE_MAX]u8, status: string) -> (int, int) {
	for &c in frame[:STATUS] { c = ' ' }
	row := min(d.line, VISIBLE/2)
	first := d.start
	for _ in 0..<row { first = previous_start(d, first) }
	caret := 0
	for i in 0..<VISIBLE {
		cells := frame[i*COLUMNS:][:COLUMNS]
		n := d.line-row+i+1
		for j := 4; n > 0; j -= 1 { cells[j] = '0'+u8(n%10); n /= 10 }
		end := line_end(d, first)
		offset := 0
		if i == row {
			cells[0] = '>'
			offset = max(0, d.at-first-WIDTH+1)
			if offset > 0 { cells[GUTTER-1] = '<' }
			caret = i*COLUMNS+GUTTER+d.at-first-offset
		}
		shown := copy(cells[GUTTER:GUTTER+WIDTH], d.bytes[first+offset:end])
		if first+offset+shown < end { cells[COLUMNS-1] = '>' }
		if end == d.size { break }
		first = next_start(d, end)
	}
	n := copy(frame[STATUS:], transmute([]u8)status)
	return STATUS+n, caret
}

draw_editor :: proc "contextless" (d: ^Draft, editor: int, status: string) -> int {
	if editor > 0 {
		frame: [protocol.LINE_MAX]u8
		n, caret := viewport(d, &frame, status if status != "" else HELP)
		return rt.replace_line(editor, frame[:n], caret)
	}
	// The serial diagnostic has no line grant. Show the active line
	// with a visible caret when navigation moves away from its end.
	if status != "" { rt.write("\r\n"); rt.write(status) }
	rt.write("\r\n")
	number(u64(d.line+1))
	rt.write("> ")
	rt.write(string(d.bytes[d.start:d.at]))
	end := line_end(d, d.start)
	if d.at != end { rt.write("|"); rt.write(string(d.bytes[d.at:end])) }
	return 0
}

// The diagnostic UART has no reader generations. Clearing its software
// queue once can leave the tail of the same burst in flight. Wait for
// two quiet clock intervals before showing the next prompt, with a
// fixed deadline even under continuous traffic. Never do this on Save.
serial_handoff :: proc "contextless" (input: int) -> int {
	end := rt.monotonic_ns()+100_000_000
	for {
		if rc := rt.fresh_input(input); rc != 0 { return rc }
		now := rt.monotonic_ns()
		if now >= end { return 0 }
		events, rc := rt.wait_until([]int{input}, min(now+20_000_000, end))
		if rc != 0 { return rc }
		if rt.is_closed(&events, input) { return abi.CLOSED }
		if !rt.is_ready(&events, input) { return 0 }
	}
}

finish_editor :: proc "contextless" (editor, input: int) {
	if editor > 0 { rt.replace_line(editor, nil, 0) }
	else {
		rt.write("\r\n")
		if serial_handoff(input) != 0 { rt.exit(1) }
	}
}

report_save :: proc "contextless" (result: fs.Header, original_unknown, copy_unknown: bool) {
	saved(result)
	if original_unknown { rt.write("Original save still uncertain.\r\n") }
	if copy_unknown { rt.write("Earlier copy still uncertain.\r\n") }
}

save_issue :: proc "contextless" (code: int, copy_to_new: bool) -> string {
	switch code {
	case protocol.SAVE_ABSENT: return "Copy not saved. ^K Save As." if copy_to_new else "Not saved. ^S to retry."
	case fs.IO: return "Not saved. ^K Save As elsewhere."
	case fs.EXISTS: return "Name taken. Ctrl+K for another."
	case fs.CONFLICT: return "Conflict. ^K Save As or ^R Load."
	case fs.CORRUPT: return DAMAGED_DRAFT
	case abi.NO_SPACE: return "No space. Ctrl+K saves elsewhere."
	case abi.DENIED: return "Access denied. Ctrl+K Save As."
	case abi.INVALID: return "Invalid path. Ctrl+K to try again."
	case abi.NOT_FOUND: return "Folder missing. Ctrl+K Save As."
	case abi.CLOSED, abi.CANCELLED, fs.OFFLINE:
		return "Destination lost. Ctrl+K Save As." if copy_to_new else "Document lost. Ctrl+K Save As."
	case protocol.SAVE_UNCHECKABLE: return "Copy unknown. Use ^K Save As" if copy_to_new else "Save unknown. Use ^K Save As"
	case fs.UNCERTAIN: return "Copy unknown. ^S Check  ^K Save As" if copy_to_new else "Save unknown. ^S Check  ^K Save As"
	}
	return fs.error_text(code)
}

edit :: proc "contextless" (initial: int, new_name: bool, check := false) -> int {
	doc, creating := initial, new_name
	slot := 0
	input, editor := rt.handle("keyboard"), rt.handle("line")
	base: Draft
	revision: u64
	issue: string
	if !creating { revision, issue = load_document(doc, &base) }
	if issue != "" {
		rt.write("Cannot edit. ")
		rt.write(issue)
		rt.write("\r\n")
		return 0
	}
	d := base
	d.checkpoint = rt.handle(protocol.DRAFT_HANDLE)
	if editor > 0 && d.checkpoint <= 0 { return abi.DENIED }
	original_unknown := false
	if doc == 0 && !restore_draft(&d, &original_unknown) { return abi.INVALID }
	// The first READ activates this job's grants. Keep a byte returned
	// immediately, and paint before blocking for the next one.
	first: [1]u8
	pending := false
	if editor > 0 {
		_, rc := rt.try_read(input, first[:])
		if rc != 0 && rc != abi.WOULD_BLOCK { return rc }
		pending = rc == 0
	} else { rt.write(HELP) }
	confirm: u8
	last_save: fs.Header
	notice: [protocol.LINE_MAX-STATUS]u8
	status := ""
	uncertain, copy_unknown := false, false
	// Only the most recent unresolved publication has a recheckable
	// receipt. Its snapshot must survive edits and cancelled pickers.
	snapshot, candidate: Draft
	check_status := fs.UNCERTAIN
	proof: enum { None, Original, Copy }
	if doc == 0 && check {
		_, code, _, _ := save_snapshot(&d, "", &doc, 0, 0, input, editor, false, first[:int(pending)])
		pending = false
		status = recovery_status(code, original_unknown)
		if code == protocol.SAVE_CONFIRMED || code == protocol.SAVE_ABSENT {
			checkpoint(&d, {action=.Resolved})
		} else { original_unknown = true }
	}
	redraw := true
	for {
		// A clean publication retires the session copy. A later edit
		// starts a fresh copy, still in this editor's history.
		d.earlier_unknown = original_unknown || copy_unknown
		if status == "" {
			if proof != .None { status = save_issue(check_status, proof == .Copy) }
			else if uncertain { status = "Save unknown. ^K Save As  ^R Load" }
			else if copy_unknown { status = "Copy unknown. Check the new path." }
			else if doc == 0 {
				status = "Prior save unknown. ^S Save As" if original_unknown else "Recovered. ^S Save As  ^Q Quit"
			} else if original_unknown { status = "Original save still uncertain." }
		}
		if redraw {
			if rc := draw_editor(&d, editor, status); rc != 0 { return rc }
		}
		redraw = true
		key := first[0]
		if pending { pending = false }
		else {
			rc: int
			key, rc = rt.read_byte(input)
			if rc != 0 { return rc }
		}
		when #config(DRAFT_FAULT_TEST, false) {
			if key == protocol.KEY_ESCAPE { rt.startup().version = 0 } // Read-only page.
		}
		prior := confirm
		confirm, status = 0, ""
		switch key {
		case protocol.KEY_CTRL_R, protocol.KEY_CTRL_Q:
			reload := key == protocol.KEY_CTRL_R
			if reload && creating {
				status = "Check the file in another terminal." if uncertain else "No saved revision. Draft kept."
				continue
			}
			dirty := creating || doc == 0 || proof != .None || contents(&d) != contents(&base)
			if dirty && prior != key {
				confirm = key
				if reload { status = "Ctrl+R again to replace draft." }
				else if proof != .None || uncertain {
					status = "^Q Discard  Esc Cancel"
					if proof != .None && check_status != protocol.SAVE_UNCHECKABLE {
						status = "^S Check  ^Q Discard  Esc Cancel"
					}
				} else if doc == 0 { status = "^S Save As  ^Q Discard  Esc Cancel" }
				else { status = QUIT_PROMPT }
				continue
			}
			if !reload {
				release_copy(&d)
				finish_editor(editor, input)
				// A failed rescue can replace the receipt without settling
				// the original, even if the user restores the old text.
				if !dirty && !uncertain && last_save.revision != 0 { report_save(last_save, original_unknown, copy_unknown) }
				else if uncertain || proof == .Copy || copy_unknown || original_unknown { rt.write("Closed. Check uncertain saves.\r\n") }
				else { rt.write("Closed without saving.\r\n") }
				return 0
			}
			next, error := load_document(doc, &base, reload=true)
			if error != "" { status = error; continue }
			release_copy(&d)
			d, revision, uncertain = base, next, false
			last_save = {}
			copy_unknown, proof = copy_unknown || proof == .Copy, .None
			d.checkpoint = rt.handle(protocol.DRAFT_HANDLE)
		case protocol.KEY_CTRL_S, protocol.KEY_SAVE_AS:
			recheck := key == protocol.KEY_CTRL_S && proof != .None
			copy_to_new := proof == .Copy if recheck else key == protocol.KEY_SAVE_AS || doc == 0
			target, expected, destination := doc, revision, slot
			defer { if copy_to_new && target > 0 && target != doc { rt.close(target) } }
			if recheck && check_status == protocol.SAVE_UNCHECKABLE { continue }
			if recheck {
				// A copy's provisional grant was closed on the first
				// failure. The shell alone can reacquire the target.
				if copy_to_new { target, expected, destination = 0, 0, 1-slot }
			} else if copy_to_new {
				graphical := editor > 0
				destination = 1-slot
				if !graphical && serial_handoff(input) != 0 {
					status = "Input unavailable. Draft kept."
					continue
				}
				target = rt.choose_document(rt.handle(protocol.SAVE_AS), &input, &editor, destination)
				expected = 0
				if input <= 0 { return input }
				if graphical {
					if editor <= 0 { return editor }
					_, rc := rt.try_read(input, first[:])
					if rc != 0 && rc != abi.WOULD_BLOCK { return rc }
					pending = rc == 0
				} else if serial_handoff(input) != 0 {
					status = "Input unavailable. Draft kept."
					continue
				}
				if target < 0 {
					status = "Save As cancelled. Draft kept." if target == abi.CANCELLED else save_issue(target, true)
					continue
				}
			} else if uncertain { status = "Save unknown. Check before retrying."; continue }
			else if !creating && contents(&d) == contents(&base) {
				release_copy(&d)
				status = "No local changes."
				continue
			}
			// Ctrl+S and Check keep the same reader. Do not drop the
			// next keystroke. The picker and shell own real handoffs.
			quit := prior == protocol.KEY_CTRL_Q && !recheck && !copy_to_new
			seed(&d)
			// A rescue can be refused while more keys arrive. Preserve
			// both the old receipt's bytes and the proposed new version.
			submitted := &snapshot
			if !recheck {
				if proof != .None { submitted = &candidate }
				submitted^ = d
			}
			result, code, stay, started := save_snapshot(&d, contents(submitted), &target, destination, expected, input, editor, copy_to_new, first[:int(pending)], recheck, quit)
			if started && proof != .None {
				snapshot = candidate
				copy_unknown, proof = copy_unknown || proof == .Copy, .None
			}
			pending = false
			if !copy_to_new { doc = target }
			if recheck && (code == 0 || code == protocol.SAVE_ABSENT) {
				if proof == .Original { uncertain = false }
				proof = .None
				if d.synced { checkpoint(&d, {action=.Resolved}) }
			}
			if code == 0 {
				if !stay {
					release_copy(&d)
					finish_editor(editor, input)
					report_save(result, original_unknown, copy_unknown)
					return 0
				}
				if copy_to_new {
					// The picker has authorized only this particular copy.
					if doc > 0 { rt.close(doc) }
					doc, slot = target, destination
					original_unknown = original_unknown || uncertain
				}
				base, revision, creating, uncertain = snapshot, result.revision, false, false
				last_save = result
				dirty := contents(&d) != contents(&base)
				if !dirty { release_copy(&d) }
				else if d.synced && !recheck { checkpoint(&d, {action=.Resolved}) }
				status = saved_status(&notice, result, copy_to_new, dirty)
				continue
			}
			if started && d.synced && code != fs.UNCERTAIN && code != protocol.SAVE_UNCHECKABLE && !uncertain && !copy_unknown && !original_unknown {
				checkpoint(&d, {action=.Resolved})
			}
			if (started || recheck) && (code == fs.UNCERTAIN || code == protocol.SAVE_UNCHECKABLE) {
				check_status = code
				proof = .Copy if copy_to_new else .Original
				if !copy_to_new { uncertain = true }
			}
			status = save_issue(code, copy_to_new)
		case:
			if editor <= 0 {
				if key == 16 { key = protocol.KEY_UP }
				if key == 14 { key = protocol.KEY_DOWN }
			}
			append_only := editor <= 0 && key >= ' ' && key <= '~' && d.at == line_end(&d, d.start)
			status = tracked_key(&d, key)
			if append_only && status == "" {
				rt.write(string(d.bytes[d.at-1:d.at]))
				redraw = false
			}
		}
	}
}
