#+build freestanding
package notepad

import "os:abi"
import rt "os:native"
import "os:protocol"
import fs "os:storage"
import sel "os:selection"

Choice :: struct {
	open,copy: rt.Selection,
	creator: int,
	waiting: bool,
	name,next,destination: sel.Name,
}

request_file :: proc "contextless" (p: ^App,kind: protocol.Selection_Kind) {
	c,m := &p.choice,&p.editor
	if m.saving || c.open.ticket != 0 || c.copy.ticket != 0 || kind == .Open && c.waiting { return }
	h,rc := rt.choose_file(&p.ui,kind)
	if rc != 0 { m.notice = "Picker unavailable. Try again"; return }
	if kind == .Open { c.open = h }
	else { c.copy = h }
}

discard_choice :: proc "contextless" (p: ^App) {
	c := &p.choice
	if c.waiting { rt.decline_file(&p.ui) }
	if c.open.ticket != 0 { rt.cancel_selection(&p.ui,c.open) }
	c.open,c.waiting,c.next = {},false,{}
}

end_copy :: proc "contextless" (p: ^App) {
	c := &p.choice
	if c.creator > 0 { rt.close(c.creator) }
	if c.copy.ticket != 0 { rt.cancel_selection(&p.ui,c.copy) }
	c.creator,c.copy,c.destination = 0,{},{}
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
			m.saving,m.failed,m.notice = true,false,""
			p.save = fs.start_selected_save(c.creator,r.file.volume,r.file.object,0,string(p.snapshot.bytes[:p.snapshot.length]))
			if p.save.tx.request <= 0 { completed(p) }
			return
		}
		rc = c.creator
	} else { c.copy = {} }
	end_copy(p)
	if rc != abi.CANCELLED { m.notice = "Selection failed. Draft kept" }
}

copy_done :: proc "contextless" (p: ^App) {
	c,m,s := &p.choice,&p.editor,&p.save
	defer end_copy(p)
	if !fs.selected_saved(s) || s.tx.doc != c.creator {
		if s.tx.status == fs.UNCERTAIN { m.notice = "Copy unconfirmed. Check the file" }
		else if s.tx.status == abi.NO_SPACE { m.notice = "Storage full. Draft kept" }
		else { m.notice = "Copy failed. Draft kept" }
		m.failed = true
		return
	}
	info := s.tx.info
	h := rt.destination(&p.ui,c.copy,info.id)
	if h <= 0 { m.notice = "Copy saved. Reopen to edit it"; return }
	release(p)
	p.file,p.identity = h,{version=protocol.WINDOW_VERSION,edit=1,instance=p.ui.instance,epoch=p.ui.event.epoch,
	                      volume=info.volume,object=info.id,revision=1,serial=c.copy.ticket}
	c.name,m.access,m.base = c.destination,.Edit,p.snapshot
	m.dirty = !same_text(&m.text,&m.base)
	m.notice = "Saved. Later edits unsaved" if m.dirty else "Copy saved"
	if c.waiting {
		if m.dirty { discard_choice(p) }
		else { m.notice = receive(p) }
	}
}

// These two non-repeating commands only ask for a separately confirmed
// trusted dialog. They never authorize a file, publish or discard by
// themselves. The active input interval survives a focus-only repaint.
selection_key :: proc "contextless" (p: ^App,k,modifiers: u8) -> bool {
	c := &p.choice
	if modifiers & protocol.KEY_CONTROL != 0 && (k == 'o' || k == 'O') {
		request_file(p,.Open)
		return true
	}
	if k == protocol.KEY_SAVE_AS {
		request_file(p,.Save_As)
		return true
	}
	if k == protocol.KEY_ESCAPE && c.waiting {
		discard_choice(p)
		p.editor.notice = ""
		return true
	}
	return false
}
