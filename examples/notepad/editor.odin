package notepad

import "os:protocol"
import ui "os:controls"

// One document, sized to the checked preview. No partial file opens.
Text :: struct {
	bytes: [len(protocol.Window_Preview{}.bytes)]u8,
	length, caret: int,
}

Access :: enum { None, Read, Edit, Ended }
Control :: enum { Body, File, Button, Item, Stay, Discard }
Editor :: struct {
	text, base: Text,
	access: Access,
	focus, prior: Control,
	place: ui.Selection,
	drag: ui.Drag,
	last: protocol.Window_Point,
	width,height: int,
	dirty, saving, uncertain, failed: bool,
	notice: string,
	closing: u64,
	interrupted, control_space: bool,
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
// Retain only the window geometry and the repeat guard for a held key.
open_text :: proc "contextless" (m: ^Editor, t: Text, access: Access) {
	m^ = {text=t,base=t,place={anchor=t.caret},width=m.width,height=m.height,
	      control_space=m.control_space,access=access}
	follow(m)
}

same_text :: proc "contextless" (a,b: ^Text) -> bool {
	return a.length == b.length && a.bytes == b.bytes
}

can_save :: proc "contextless" (m: ^Editor) -> bool {
	return m.access == .Edit && m.dirty && !m.saving && !m.uncertain && m.closing == 0
}

// Every route to Save goes here, once, during dispatch. The caller
// starts the operation before processing the next event.
activate :: proc "contextless" (m: ^Editor, control: Control) -> bool {
	if m.closing != 0 { return false }
	switch control {
	case .Stay, .Discard: return false
	case .Body: m.focus = .Body
	case .File: m.focus = .Body if m.focus == .Item else .Item
	case .Item, .Button:
		if control == .Item && m.focus != .Item { return false }
		m.focus = .Body
		if can_save(m) {
			m.notice,m.saving,m.failed = "",true,false
			return true
		}
		if m.saving || m.uncertain { return false }
		switch m.access {
		case .None: m.notice = "F4 to open a file"
		case .Read: m.notice = "Read only. File unchanged"
		case .Ended: m.notice = "No write access"
		case .Edit: m.notice = "No changes to save"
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

resize :: proc "contextless" (m: ^Editor, w,h: int) {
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
		if m.access == .None { m.notice = "F4 to open a file"; return }
		if m.access == .Read { m.notice = "Read only. File unchanged"; return }
		if del && lo == hi {
			if k == 4 { hi += 1 } else { lo -= 1 }
			if lo < 0 || hi > t.length { return }
		}
		if !del && t.length == len(t.bytes) && lo == hi { m.notice = "Full at 256 bytes"; return }
		n := t.length-(hi-lo)+int(!del)
		if n > t.length {
			for j := t.length; j > lo; j -= 1 { t.bytes[j] = t.bytes[j-1] }
		} else {
			copy(t.bytes[lo+int(!del):],t.bytes[hi:t.length])
			for j in n..<t.length { t.bytes[j] = 0 }
		}
		if !del { t.bytes[lo] = '\n' if k == 13 else k }
		t.caret,t.length = lo+int(!del),n
		m.dirty,m.notice = !same_text(t,&m.base),""
		m.place.anchor = t.caret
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
	if m.uncertain { return "Save unconfirmed. Check the file" }
	if m.interrupted { return "Input lost. Check the text" }
	if m.notice != "" { return m.notice }
	if m.saving { return "Saving..." }
	if m.dirty { return "Unsaved changes" }
	switch m.access {
	case .None: return "F4 to open a file"
	case .Read: return "Read only"
	case .Edit: return "Ready"
	case .Ended: return "Access ended"
	}
	return ""
}
