package notepad

import "os:protocol"

// One document, sized to the checked preview. No partial file opens.
Text :: struct {
	bytes: [len(protocol.Window_Preview{}.bytes)]u8,
	length, caret: int,
}

Access :: enum { None, Read, Edit, Ended }
Control :: enum { Body, File, Button, Item }
Editor :: struct {
	text, base: Text,
	access: Access,
	focus: Control,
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

edit_key :: proc "contextless" (m: ^Editor, k: u8) {
	t := &m.text
	at := t.caret
	switch k {
	case 1: for t.caret > 0 && t.bytes[t.caret-1] != '\n' { t.caret -= 1 }
	case 5: for t.caret < t.length && t.bytes[t.caret] != '\n' { t.caret += 1 }
	case 2: t.caret = max(0,at-1)
	case 6: t.caret = min(t.length,at+1)
	case:
		if k != 4 && k != 8 && k != 127 && k != 13 && (k < 32 || k > 126) { return }
		if m.access == .None { m.notice = "F4 to open a file"; return }
		if m.access == .Read { m.notice = "Read only. File unchanged"; return }
		if k == 4 || k == 8 || k == 127 {
			if k != 4 { at -= 1 }
			if at < 0 || at == t.length { return }
			copy(t.bytes[at:],t.bytes[at+1:t.length])
			t.length -= 1
			t.bytes[t.length],t.caret = 0,at
		} else {
			if t.length == len(t.bytes) { m.notice = "Full at 256 bytes"; return }
			for j := t.length; j > at; j -= 1 { t.bytes[j] = t.bytes[j-1] }
			t.bytes[at] = '\n' if k == 13 else k
			t.length += 1
			t.caret += 1
		}
		m.dirty,m.notice = !same_text(t,&m.base),""
	}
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
