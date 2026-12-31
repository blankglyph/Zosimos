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
		p.file,p.identity = 0,{}
		p.editor.access = .Ended
	}
}

// Inspect before replacing the grant. Until the full replacement dialog
// exists, decline any offer that would displace an unsaved draft.
receive :: proc "contextless" (p: ^App) -> string {
	m := &p.editor
	c := &p.choice
	requested := c.open.ticket != 0
	c.open,c.waiting = {},false
	v: protocol.Window_Preview
	rc := rt.inspect_file(&p.ui,&v)
	if rc == abi.DENIED {
		if m.saving { abandon(p) }
		end_copy(p)
		release(p)
		return "Access revoked"
	}
	accepted := false
	defer if !accepted { rt.decline_file(&p.ui) }
	if rc != 0 { return "Open interrupted. Text kept" }
	if m.saving { return "Saving. Choose again later" }
	if m.closing != 0 || p.ui.event.close != 0 { return "Open cancelled. Text kept" }
	n: protocol.Selection_Result
	if !rt.proposal_name(&p.ui,&n) || n.file != v.file || !sel.assign(&c.next,string(n.name[:n.length])) {
		return "Open interrupted. Text kept"
	}
	current := p.file > 0 && p.identity.volume == v.file.volume && p.identity.object == v.file.object
	if current && p.identity.revision != v.file.revision { return "File changed. Draft kept" }
	if !current && m.dirty || m.uncertain {
		if requested && !m.uncertain {
			c.waiting,accepted = true,true
			return "File waiting. Ctrl+K copy / Esc cancel"
		}
		return "Unsaved changes. File kept"
	}
	if v.length > len(v.bytes) { return "File exceeds 256 bytes" }
	t,valid := decode(v.bytes[:v.length])
	if !valid { return "Needs plain ASCII text" }
	q,h := rt.selected_file(&p.ui)
	if h == fs.CONFLICT { return "File changed. Choose again" }
	if h <= 0 { return "Open interrupted. Text kept" }
	accepted = true
	release(p)
	if q != v.file { rt.close(h); return "Access changed. Text kept" }
	p.file,p.identity,c.name = h,q,c.next
	access := Access.Edit if q.edit == 1 else .Read
	if current { m.access = access }
	else { open_text(m,t,access) }
	return ""
}

abandon :: proc "contextless" (p: ^App) {
	if p.save.tx.request > 0 { rt.close(p.save.tx.request) }
	p.save,p.deadline = {},0
	if p.choice.creator > 0 {
		end_copy(p)
		p.editor.notice,p.editor.saving,p.redraw = "Copy unconfirmed. Check the file",false,true
		return
	}
	p.editor.saving,p.editor.uncertain,p.redraw = false,true,true
	release(p)
}

completed :: proc "contextless" (p: ^App) {
	m := &p.editor
	s := &p.save
	m.saving,p.deadline,p.redraw = false,0,true
	if p.choice.creator > 0 { copy_done(p); return }
	if fs.selected_saved(s) && s.tx.doc == p.file && s.tx.revision == p.identity.revision {
		p.identity.revision = s.tx.info.revision
		m.base = p.snapshot
		m.dirty = !same_text(&m.text,&m.base)
		// A late acknowledgement must not hide a refused edit.
		if m.notice == NO_MEMORY {
			m.notice = "Saved earlier. Free memory and retry edit"
		} else {
			m.notice = "Saved. Later edits unsaved" if m.dirty else "Saved"
		}
	} else if s.tx.status == abi.NO_SPACE {
		m.failed,m.notice = true,"Storage full. Draft kept"
	} else if s.tx.status == fs.CONFLICT {
		release(p)
		m.failed,m.notice = true,"File changed. Draft kept"
	} else {
		abandon(p)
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
	if p.save.tx.request <= 0 { completed(p) }
	else if p.save.tx.packet.action == .Recover_Save && p.deadline == 0 {
		p.deadline = rt.monotonic_ns()+3_000_000_000
		p.editor.notice,p.redraw = "Checking save...",true
	}
}
