#+build freestanding
package notepad

import "os:abi"
import rt "os:native"
import "os:protocol"
import fs "os:storage"
import sel "os:selection"

release :: proc "contextless" (p: ^App) {
	if p.file > 0 {
		rt.close(p.file)
		p.file = 0
		// Retain identity for reselection. It confers no access.
		p.editor.access = .Ended
	}
}

ask :: proc "contextless" (m: ^Editor, intent: sel.Intent, serial: u64) {
	m.change = sel.review(intent,serial)
	m.focus,m.page,m.notice = .Stay,0,""
}

same_file :: proc "contextless" (p: ^App, q: protocol.Window_File) -> bool {
	return p.identity.volume == q.volume && p.identity.object == q.object
}

// Hold B as a checked offer, never as a second writer. A decision to
// discard is conditional on validation and pickup of this exact offer.
receive :: proc "contextless" (p: ^App) -> string {
	m,c := &p.editor,&p.choice
	c.open = {}
	// An independent withdrawal can supersede a pending decision. Never
	// decline a different offer using the old application's answer.
	m.change,m.next,c.proposal = {},{},{}
	v: protocol.Window_Preview
	rc := rt.inspect_file(&p.ui,&v)
	if rc == abi.DENIED {
		if m.saving { abandon(p) }
		end_copy(p)
		release(p)
		return "Access revoked. Ctrl+K saves a copy"
	}
	if rc != 0 { rt.decline_file(&p.ui); return "Open interrupted. Text kept" }
	if m.saving { rt.decline_file(&p.ui); return "Saving. Choose again later" }
	if m.closing != 0 || p.ui.event.close != 0 {
		rt.decline_file(&p.ui)
		return "Open cancelled. Text kept"
	}
	n: protocol.Selection_Result
	if !rt.proposal_name(&p.ui,&n) || n.file != v.file || !sel.assign(&m.next,string(n.name[:n.length])) {
		rt.decline_file(&p.ui)
		return "Open needs a matching desktop. Text kept"
	}
	c.proposal = v
	if !same_file(p,v.file) && (m.dirty || m.uncertain) {
		ask(m,.Open,v.file.serial)
		return ""
	}
	return accept_open(p)
}

accept_open :: proc "contextless" (p: ^App) -> string {
	m,v := &p.editor,&p.choice.proposal
	defer discard_choice(p)
	if v.file.serial == 0 || v.file.serial != p.ui.event.document { return "Open interrupted. Text kept" }
	current := same_file(p,v.file)
	if current && p.identity.revision != v.file.revision { return "File changed. Draft kept" }
	if v.length > len(v.bytes) { return "File exceeds 256 bytes" }
	t,valid := decode(v.bytes[:v.length])
	if !valid { return "Needs plain ASCII text" }
	q,h := rt.selected_file(&p.ui)
	if h == fs.CONFLICT { return "File changed. Choose again" }
	if h <= 0 { return "Open interrupted. Text kept" }
	release(p)
	if q != v.file { rt.close(h); return "Access changed. Text kept" }
	retire_keys(p)
	p.file,p.identity = h,q
	access := Access.Edit if q.edit == 1 else .Read
	name := m.next
	if current { m.access = access }
	else { open_text(m,t,access) }
	m.name,v^ = name,{}
	return ""
}

new_file :: proc "contextless" (p: ^App) {
	m := &p.editor
	discard_choice(p)
	if rt.clear_document(&p.ui) != 0 {
		m.notice = "New interrupted. Draft kept"
		return
	}
	release(p)
	p.identity = {}
	retire_keys(p)
	open_text(m,{},.Untitled)
}

abandon :: proc "contextless" (p: ^App) {
	if p.save.tx.request > 0 { rt.close(p.save.tx.request) }
	p.save,p.deadline,p.redraw = {},0,true
	m := &p.editor
	m.saving,m.checking,m.failed,m.uncertain = false,false,true,true
	if p.choice.creator > 0 { end_copy(p) }
	else { release(p) }
	discard_choice(p)
}

record_save :: proc "contextless" (p: ^App, label: string) {
	m := &p.editor
	m.base,m.uncertain,m.failed = p.snapshot,false,false
	m.dirty = !same_text(&m.text,&m.base)
	switch m.refused {
	case .Memory: m.notice = "Saved earlier. Free memory and retry edit"
	case .Limit: m.notice = "Saved earlier. Full at 256 bytes"
	case .None: m.notice = "Saved. Later edits unsaved" if m.dirty else label
	}
	if !can_continue(m) { discard_choice(p) }
	else { sel.confirm(&m.change,true) }
}

// Complete once the stream is free. Declining an offer uses the same
// stream as a frame submission. Do not compete with our own writer loan.
completed :: proc "contextless" (p: ^App) {
	m,s := &p.editor,&p.save
	m.saving,m.checking,p.deadline,p.redraw = false,false,0,true
	if p.choice.creator > 0 { copy_done(p); return }
	if fs.selected_saved(s) && s.tx.doc == p.file && s.tx.revision == p.identity.revision {
		p.identity.revision = s.tx.info.revision
		record_save(p,"Saved")
		return
	}
	discard_choice(p)
	m.failed = true
	switch s.tx.status {
	case abi.NO_SPACE: m.notice = "Storage full. Draft kept"
	case fs.CONFLICT:
		release(p)
		m.notice = "File changed. Draft kept"
	case abi.DENIED:
		release(p)
		m.notice = "Write denied. Ctrl+K saves a copy"
	case fs.UNCERTAIN: abandon(p)
	case: m.notice = "Save failed. Draft kept"
	}
}

publish :: proc "contextless" (p: ^App) {
	q := p.identity
	p.snapshot = p.editor.text
	data := string(p.snapshot.bytes[:p.snapshot.length])
	p.save = fs.start_selected_save(p.file,q.volume,q.object,q.revision,data)
	if p.save.tx.request <= 0 { completed(p) }
}

advance :: proc "contextless" (p: ^App) {
	fs.advance_selected_save(&p.save)
	if p.save.tx.request > 0 && p.save.tx.packet.action == .Recover_Save && p.deadline == 0 {
		p.deadline = rt.monotonic_ns()+3_000_000_000
		p.editor.checking,p.redraw = true,true
	}
}
