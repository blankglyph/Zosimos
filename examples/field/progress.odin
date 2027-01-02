#+build freestanding
package field

import "os:abi"
import rt "os:native"
import fs "os:storage"

// A direct client for the same operations an editor or a toolkit can use.
// The ordinary package remains a control for the blocking convenience API.
FIELD_PROGRESS :: #config(FIELD_PROGRESS,false)

Publication :: struct {
	save: fs.Selected_Save,
	snapshot: [len(Window{}.bytes)]u8,
	later: bool,
	// A transient key notice must never acknowledge an unknown save.
	warning: string,
	failed: bool,
	check_until: int,
}

// Startup admits one window link. Stream, document service and selected
// grant each cost one handle. Two value-only requests need one slot each.
// No optional submissions or reply handles enter this single-owner loop.
#assert(abi.HANDLE_COUNT-abi.SELF-1 >= 4+2)

saving :: proc "contextless" (p: ^Pad) -> bool {
	return FIELD_PROGRESS && p.pending.save.tx.request > 0
}

uncertain :: proc "contextless" (p: ^Pad) {
	release_file(p)
	p.dirty = true
	p.pending.warning = "Check file. Save unconfirmed"
}

publication_result :: proc "contextless" (p: ^Pad) -> string {
	s := &p.pending
	s.check_until = 0
	if fs.selected_saved(&s.save) && p.file == s.save.tx.doc && p.identity.revision == s.save.tx.revision {
		p.identity.revision,p.dirty = s.save.tx.info.revision,s.later
		if s.later { return "Saved. Later edits unsaved" }
		return "Saved (durable)"
	}
	s.failed = true
	if s.save.tx.status == abi.NO_SPACE { return "Storage full. Draft kept" }
	if s.save.tx.status == fs.CONFLICT { release_file(p); return "File changed. Draft kept" }
	uncertain(p)
	return ""
}

start_publication :: proc "contextless" (p: ^Pad) -> string {
	if saving(p) { return "Already saving. Keep editing" }
	if p.file <= 0 {
		if p.pending.warning != "" { p.pending.warning = "No write. Save unconfirmed" }
		return "No write access. Draft kept"
	}
	if p.identity.edit == 0 { return "Read only. File unchanged" }
	s := &p.pending
	s.later,s.failed = false,false
	s.snapshot = p.body.bytes
	q := p.identity
	s.save = fs.start_selected_save(p.file,q.volume,q.object,q.revision,string(s.snapshot[:p.body.count]))
	if !saving(p) { return publication_result(p) }
	return "Saving..."
}

abandon_publication :: proc "contextless" (p: ^Pad) {
	if !saving(p) { return }
	tx := &p.pending.save.tx
	rt.close(tx.request)
	tx.request,tx.status,p.pending.check_until = 0,fs.UNCERTAIN,0
	p.changed = true
	uncertain(p)
}

// A window read and frame loan share one peer. During the loan wait
// for its release alongside storage. Input remains ordered at the scene.
// A ready save packet is consumed even when a redraw or input is ready.
progress_events :: proc "contextless" (p: ^Pad) -> (read: bool, status: int) {
	w,s := &p.ui,&p.pending
	loan := w.frame
	watches := [2]int{loan if loan > 0 else w.stream,s.save.tx.request}
	count := 2 if saving(p) else 1
	events: rt.Events
	if s.check_until > 0 { events,status = rt.wait_until(watches[:count],s.check_until) }
	else { events,status = rt.wait_events(watches[:count]) }
	if status != 0 { return false,status }
	if count == 2 {
		if rt.is_ready(&events,watches[1]) {
			fs.advance_selected_save(&s.save)
			if !saving(p) {
				p.notice,p.changed = publication_result(p),true
			} else if s.save.tx.packet.action == .Recover_Save && s.check_until == 0 {
				s.check_until = rt.monotonic_ns()+3_000_000_000
				p.notice,p.changed = "Checking save...",true
			}
		} else if events.expired || rt.is_closed(&events,watches[1]) {
			abandon_publication(p)
		}
	}
	if rt.is_closed(&events,watches[0]) {
		if loan > 0 { rt.close(loan); w.frame = 0 }
		return false,abi.CLOSED
	}
	if !rt.is_ready(&events,watches[0]) { return false,0 }
	if loan == 0 { return true,0 }
	rc := rt.finish_window_frame(w)
	if rc == abi.WOULD_BLOCK || rc == abi.CANCELLED || rc == abi.NO_SPACE {
		// Wait for a real scene change before retrying a refused frame.
		p.changed,p.retry_draw = true,true
		return false,0
	}
	if rc == 0 {
		p.selection.image = w.sequence
		if p.closing != 0 && !p.changed && !saving(p) { p.prompt = w.sequence }
	}
	return false,rc
}
