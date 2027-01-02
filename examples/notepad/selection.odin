#+build freestanding
package notepad

import "os:abi"
import ui "os:controls"
import rt "os:native"
import "os:protocol"
import fs "os:storage"
import sel "os:selection"

Choice :: struct {
	open,copy: rt.Selection,
	creator: int,
	proposal: protocol.Window_Preview,
	destination: sel.Name,
}

request_file :: proc "contextless" (p: ^App,kind: protocol.Selection_Kind) {
	c,m := &p.choice,&p.editor
	if m.saving || c.open.ticket != 0 || c.copy.ticket != 0 { return }
	if kind == .Open && m.change.stage != .Idle { return }
	if kind == .Save_As && m.access == .None { m.notice = "New or open a document first"; return }
	h,rc := rt.choose_file(&p.ui,kind)
	if rc != 0 {
		m.notice = "Picker unavailable. Check desktop version" if rc == abi.INVALID else "Picker unavailable. Try again"
		return
	}
	if kind == .Open { c.open = h }
	else { c.copy = h }
}

discard_choice :: proc "contextless" (p: ^App) {
	c,m := &p.choice,&p.editor
	if c.proposal.file.serial != 0 && c.proposal.file.serial == p.ui.event.document { rt.decline_file(&p.ui) }
	if c.open.ticket != 0 { rt.cancel_selection(&p.ui,c.open) }
	if m.change.stage == .Review && m.closing == 0 {
		retire_keys(p)
		m.focus = .Body
	}
	c.open,c.proposal,m.next,m.change,m.page = {},{},{},{},0
}

end_copy :: proc "contextless" (p: ^App) {
	c := &p.choice
	if c.creator > 0 { rt.close(c.creator) }
	if c.copy.ticket != 0 { rt.cancel_selection(&p.ui,c.copy) }
	c.creator,c.copy,c.destination = 0,{},{}
}

start_saving :: proc "contextless" (m: ^Editor) {
	sel.saving(&m.change)
	m.saving,m.failed,m.notice = true,false,""
	m.focus = .Stay if m.closing != 0 else .Body
}

picker_result :: proc "contextless" (p: ^App) {
	c,m := &p.choice,&p.editor
	id := c.copy if c.copy.ticket != 0 else c.open
	if id.ticket == 0 || c.creator > 0 { return }
	r: protocol.Selection_Result
	rc := rt.selection_result(&p.ui,id,&r)
	if rc == abi.WOULD_BLOCK { return }
	p.redraw = true
	if c.open.ticket != 0 {
		// Open's ready result also has a versioned document event.
		if rc == 0 { return }
		c.open = {}
	} else if rc == 0 && r.kind == .Save_As && !m.saving && r.file.revision == 0 &&
	          r.file.object == fs.PROJECTS+1 && sel.assign(&c.destination,string(r.name[:r.length])) {
		c.creator = rt.destination(&p.ui,id)
		if c.creator > 0 {
			p.snapshot = m.text
			start_saving(m)
			p.save = fs.start_selected_save(c.creator,r.file.volume,r.file.object,0,string(p.snapshot.bytes[:p.snapshot.length]))
			if p.save.tx.request <= 0 { completed(p) }
			return
		}
		rc = c.creator
	}
	end_copy(p)
	if m.change.intent == .Close { m.change = {} }
	if rc != abi.CANCELLED { m.notice = "Selection failed. Draft kept" }
}

copy_done :: proc "contextless" (p: ^App) {
	c,m,s := &p.choice,&p.editor,&p.save
	defer end_copy(p)
	if !fs.selected_saved(s) || s.tx.doc != c.creator {
		if s.tx.status == fs.UNCERTAIN { m.uncertain = true }
		else if s.tx.status == abi.NO_SPACE { m.notice = "Storage full. Draft kept" }
		else if s.tx.status == fs.EXISTS || s.tx.status == fs.CONFLICT { m.notice = "Name changed. Draft kept" }
		else { m.notice = "Copy failed. Draft kept" }
		m.failed = true
		discard_choice(p)
		return
	}
	info := s.tx.info
	h := rt.destination(&p.ui,c.copy,info.id)
	if h <= 0 {
		m.failed,m.notice = true,"Copy saved. Reopen to edit it"
		discard_choice(p)
		return
	}
	if m.access == .Read { retire_keys(p) }
	release(p)
	p.file,p.identity = h,{version=protocol.WINDOW_VERSION,edit=1,instance=p.ui.instance,epoch=p.ui.event.epoch,
	                      volume=info.volume,object=info.id,revision=1,serial=c.copy.ticket}
	c.copy,m.name,m.access = {},c.destination,.Edit
	record_save(p,"Copy saved")
}

dispatch_action :: proc "contextless" (p: ^App,save: bool) {
	m := &p.editor
	if m.edited {
		if m.change.intent != .None { discard_choice(p) }
		m.edited = false
	}
	action := m.invoked
	m.invoked = .Body
	if save { publish(p); return }
	if m.saving || p.choice.copy.ticket != 0 || p.choice.open.ticket != 0 { return }
	#partial switch action {
	case .New:
		if m.dirty || m.uncertain { ask(m,.New,0) }
		else { new_file(p) }
	case .Open: request_file(p,.Open)
	case .Copy: request_file(p,.Save_As)
	}
}

answer :: proc "contextless" (p: ^App,action: Control, copy := false) -> int {
	m := &p.editor
	p.redraw,p.held = true,{}
	if action == .Stay {
		retire_keys(p)
		discard_choice(p)
		if m.closing != 0 { return respond(p,false) }
		m.notice = ""
		return 0
	}
	if m.saving || p.choice.copy.ticket != 0 { return 0 }
	if m.closing == 0 && (action == .Back || action == .More) {
		m.page = clamp(m.page+(-1 if action == .Back else 1),0,review_pages(m)-1)
		return 0
	}
	if !rt.resume_window_input(&p.ui) { return 0 }
	if action == .Discard {
		if m.closing != 0 { return respond(p,true) }
		if m.change.intent == .New { new_file(p) }
		else if m.change.intent == .Open { m.notice = accept_open(p) }
	} else if action == .Save_Answer {
		if m.closing != 0 {
			if !m.dirty { return 0 }
			m.change = sel.review(.Close,m.closing)
		}
		if copy || copy_needed(m) { request_file(p,.Save_As) }
		else { start_saving(m); publish(p) }
	}
	return 0
}

answer_key :: proc "contextless" (p: ^App,k,modifiers: u8,valid: bool) -> int {
	m := &p.editor
	p.held,p.redraw = {},true
	m.control_key = control_key(k)
	if k == protocol.KEY_ESCAPE { return answer(p,.Stay) }
	if k == protocol.KEY_TAB {
		f := description(m,m.width,m.height)
		m.focus = Control(ui.next(&f,id(m.focus),modifiers & protocol.KEY_SHIFT != 0)-1)
		return 0
	}
	if !valid { return 0 }
	// A fresh keyboard answer ends the previous repeat. Save leaves
	// the same draft editable while it runs, including during redraw.
	// Actual replacement will establish a new boundary of its own.
	p.keys = {}
	if k == protocol.KEY_CTRL_S || k == protocol.KEY_SAVE_AS { return answer(p,.Save_Answer,k == protocol.KEY_SAVE_AS) }
	if modifiers & protocol.KEY_CONTROL != 0 { return 0 }
	if k == 13 || k == ' ' { return answer(p,m.focus) }
	if k == 2 || k == 6 { return answer(p,.Back if k == 2 else .More) }
	if k == 'y' || k == 'Y' { return answer(p,.Discard) }
	return 0
}

// A confirmed save is not a fresh authorization. Wait for the
// post-save frame and consume its pending input before switching.
continue_after_save :: proc "contextless" (p: ^App) -> int {
	m,e := &p.editor,&p.ui.event
	h := m.change
	if h.stage != .Confirmed || p.shown.change != h || p.shown.sequence != e.presented { return 0 }
	serial := e.document if h.intent == .Open else e.close if h.intent == .Close else u64(0)
	if e.active == 0 || !can_continue(m) || !sel.pending(h,serial) {
		discard_choice(p)
		return 0
	}
	p.redraw,p.held = true,{}
	switch h.intent {
	case .None:
	case .Open: m.notice = accept_open(p)
	case .New: new_file(p)
	case .Close: return respond(p,true)
	}
	return 0
}
