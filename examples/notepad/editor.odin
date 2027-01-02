package notepad

import "os:protocol"
import sel "os:selection"
import ui "os:controls"

// One document, sized to the checked preview. No partial file opens.
Text :: struct {
	bytes: [len(protocol.Window_Preview{}.bytes)]u8,
	length, caret: int,
}

Access :: enum { None, Read, Edit, Ended, Untitled }
Control :: enum { Body, File, Button, Item, Stay, Discard, New, Open, Copy, Save_Answer, Back, More }

menu :: proc "contextless" (k: Control) -> bool {
	return k == .Item || k == .New || k == .Open || k == .Copy
}

copy_needed :: proc "contextless" (m: ^Editor) -> bool {
	return m.access != .Edit || m.uncertain
}
Edit_Refusal :: enum { None, Memory, Limit }

Editor :: struct {
	text, base, clip: Text,
	history: ^History,
	access: Access,
	focus, prior, invoked: Control,
	change: sel.Handoff,
	name, next: sel.Name,
	page: int,
	refused: Edit_Refusal,
	checking, edited: bool,
	place: ui.Selection,
	drag: ui.Drag,
	last: protocol.Window_Point,
	width,height: int,
	dirty, saving, uncertain, failed: bool,
	notice: string,
	closing: u64,
	interrupted: bool,
	control_key: u8,
}

decode :: proc "contextless" (data: []u8) -> (Text,bool) {
	t: Text
	if len(data) > len(t.bytes) { return {},false }
	for b in data {
		if b != '\n' && (b < 32 || b > 126) { return {},false }
	}
	t.length = copy(t.bytes[:],data)
	t.caret = t.length
	return t,true
}

// Replacing a document retires its menu, selection and captured drag.
// Reuse the allocation but start a new, empty history.
open_text :: proc "contextless" (m: ^Editor, t: Text, access: Access) {
	if h := m.history; h != nil { h.start,h.used,h.cursor = 0,0,0 }
	m^ = {text=t,base=t,clip=m.clip,history=m.history,place={anchor=t.caret},width=m.width,height=m.height,
	      control_key=m.control_key,access=access}
	follow(m)
}

same_text :: proc "contextless" (a,b: ^Text) -> bool {
	return a.length == b.length && a.bytes == b.bytes
}

// The save reply and the displayed result are separate turns. Input
// in between can fail without changing the draft or undo history.
can_continue :: proc "contextless" (m: ^Editor) -> bool {
	return !m.dirty && m.refused == .None && !m.interrupted
}

can_save :: proc "contextless" (m: ^Editor) -> bool {
	return (m.access == .Edit && m.dirty || m.access == .Untitled) &&
	       !m.saving && !m.uncertain && m.closing == 0 && m.change.stage != .Review
}

// Every route to Save goes here, once, during dispatch. The caller
// starts the operation before processing the next event.
activate :: proc "contextless" (m: ^Editor, control: Control) -> bool {
	if m.closing != 0 { return false }
	switch control {
	case .Stay, .Discard, .Save_Answer, .Back, .More: return false
	case .New, .Open, .Copy:
		if m.focus != control && !menu(m.focus) { return false }
		m.invoked,m.focus = control,.Body
	case .Body: m.focus = .Body
	case .File: m.focus = .Body if menu(m.focus) else .Item
	case .Item, .Button:
		if control == .Item && !menu(m.focus) { return false }
		m.focus = .Body
		if can_save(m) {
			if m.access == .Untitled { m.invoked = .Copy; return false }
			m.notice,m.saving,m.failed = "",true,false
			return true
		}
		if m.saving || m.uncertain { return false }
		switch m.access {
		case .None: m.notice = "Ctrl+N new / Ctrl+O open / F4 choose"
		case .Read: m.notice = "Read only. File unchanged"
		case .Ended: m.notice = "No write access"
		case .Edit, .Untitled: m.notice = "No changes to save"
		}
	}
	return false
}

metrics :: proc "contextless" (m: ^Editor, scratch: ^Positions) -> ui.Layout {
	w,h := m.width,m.height
	if w == 0 { w,h = 800,512 }
	l,_ := ui.measure(body(w,h),m.text.bytes[:m.text.length],m.place.first,scratch[:])
	return l
}

follow :: proc "contextless" (m: ^Editor) {
	pos: Positions
	ui.reveal(metrics(m,&pos),&m.place,m.text.caret)
}

resize_view :: proc "contextless" (m: ^Editor, w,h: int) {
	pos: Positions
	l := metrics(m,&pos)
	r := l.pos[m.text.caret].row
	m.width,m.height = w,h
	m.last = {}
	if r >= l.top && r < l.top+l.rows { follow(m) }
}

edit_key :: proc "contextless" (m: ^Editor, k: u8, extend := false) {
	t := &m.text
	at := t.caret
	lo,hi := min(at,m.place.anchor),max(at,m.place.anchor)
	switch k {
	case 1: for t.caret > 0 && t.bytes[t.caret-1] != '\n' { t.caret -= 1 }
	case 5: for t.caret < t.length && t.bytes[t.caret] != '\n' { t.caret += 1 }
	case 2: t.caret = lo if !extend && lo != hi else max(0,at-1)
	case 6: t.caret = hi if !extend && lo != hi else min(t.length,at+1)
	case protocol.KEY_UP,protocol.KEY_DOWN,protocol.KEY_PAGE_UP,protocol.KEY_PAGE_DOWN:
		pos: Positions
		l := metrics(m,&pos)
		p := l.pos[at]
		step := l.rows if k >= protocol.KEY_PAGE_UP else 1
		if k == protocol.KEY_UP || k == protocol.KEY_PAGE_UP { step = -step }
		t.caret = ui.index(l,p.col,p.row+step)
	case:
		del := k == 4 || k == 8 || k == 127
		if !del && k != 13 && (k < 32 || k > 126) { return }
		if del && lo == hi {
			if k == 4 { hi += 1 } else { lo -= 1 }
			if lo < 0 || hi > t.length { return }
		}
		b := [1]u8{'\n' if k == 13 else k}
		replace(m,lo,hi,b[:int(!del)])
		return
	}
	if !extend { m.place.anchor = t.caret }
	follow(m)
}

status :: proc "contextless" (m: ^Editor) -> string {
	if m.closing != 0 {
		if m.saving { return "Saving. Esc to stay" }
		if m.uncertain { return "Save unconfirmed. Y discard / Esc stay" }
		if m.failed { return "Save failed. Y discard / Esc stay" }
		if m.dirty { return "Discard changes? Y discard / Esc stay" }
		if m.interrupted { return "Input cancelled. Y close / Esc stay" }
		return "Saved. Y close / Esc stay"
	}
	if m.change.stage == .Review {
		if m.notice != "" { return m.notice }
		if m.uncertain { return "Save unconfirmed. Check your file first" }
		return "Tab choices   Esc cancel   Ctrl+K save as"
	}
	if m.uncertain {
		if m.checking { return "Prior save unconfirmed. Checking copy" }
		if m.saving { return "Prior save unconfirmed. Saving copy" }
		return "Save unconfirmed. Ctrl+K saves a copy"
	}
	if m.interrupted { return "Input lost. Check the text" }
	if m.checking {
		switch m.refused {
		case .Memory: return "Checking save. Free memory and retry edit"
		case .Limit: return "Checking save. Full at 256 bytes"
		case .None: return "Checking save..."
		}
	}
	if m.notice != "" { return m.notice }
	if m.saving { return "Saving..." }
	if m.dirty && m.access == .Read { return "Read only. Unsaved changes" }
	if m.dirty { return "Unsaved changes" }
	switch m.access {
	case .None: return "Ctrl+N new / Ctrl+O open / F4 choose"
	case .Read: return "Read only"
	case .Edit: return "Ready"
	case .Ended: return "Access ended. Ctrl+K saves a copy"
	case .Untitled: return "New document. Ctrl+S saves as"
	}
	return ""
}
