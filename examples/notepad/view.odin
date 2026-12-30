package notepad

import "os:protocol"

Rect :: struct { x,y,w,h: int }
Layout :: struct { file,button,item: Rect }
layout :: proc "contextless" (width: int) -> Layout {
	return {{16,10,104,40},{width-120,10,104,40},{16,54,248,52}}
}

contains :: proc "contextless" (r: Rect, x,y: int) -> bool {
	return x >= r.x && x < r.x+r.w && y >= r.y && y < r.y+r.h
}

// Retain the meaning of the confirmed picture independently of a
// submitted loan. Equal dimensions do not identify a file or an action.
View :: struct {
	sequence, proposal, selection, revision, closing: u64,
	size: protocol.Extent,
	focus: Control,
	access: Access,
	active, saving, enabled: bool,
	message: string,
}

hit :: proc "contextless" (v: View, x,y: int) -> Control {
	l := layout(int(v.size[0]))
	if contains(l.file,x,y) { return .File }
	if contains(l.button,x,y) { return .Button }
	if v.focus == .Item && contains(l.item,x,y) { return .Item }
	return .Body
}

matches :: proc "contextless" (e: ^protocol.Window_Event, shown,live: View, sample: u64, shortcut := false) -> bool {
	if !shown.active || !protocol.matches_window_view(e,sample,shown.sequence) { return false }
	// An ordered text edit can enable Ctrl+S in this same batch. It
	// cannot change the document or turn the shortcut into another action.
	if shortcut {
		return shown.selection == live.selection && shown.revision == live.revision &&
		       shown.access == live.access && shown.closing == live.closing && !shown.saving
	}
	return shown == live
}

Press :: struct { view: u64, target: Control }

point :: proc "contextless" (m: ^Editor, held: ^Press, shown: View, p: protocol.Window_Point, valid: bool) -> bool {
	if p.kind == .Wheel { return false }
	if !valid || p.outside != 0 || m.closing != 0 { held^ = {}; return false }
	target := hit(shown,int(p.position[0]),int(p.position[1]))
	if p.kind == .Down { held^ = {p.view,target}; return false }
	if held.view != p.view || held.target != target { held^ = {}; return false }
	if p.kind != .Up { return false }
	held^ = {}
	return activate(m,target)
}

key :: proc "contextless" (m: ^Editor, k: u8, valid: bool, modifiers: u8 = 0, sampled := true) -> bool {
	if m.closing != 0 { return false }
	// A click can move focus without releasing Space. Repeats never
	// have a sampled view. A different key cancels the repeat timer.
	// An ambiguous Space after a control press is still that gesture.
	if k != ' ' || sampled { m.control_space = false }
	if k == ' ' {
		if m.focus != .Body { m.control_space = true }
		else if m.control_space { return false }
	}
	// Command letters are still printable bytes in the detailed stream.
	if modifiers & protocol.KEY_CONTROL != 0 && k >= 32 && k <= 126 { return false }
	switch k {
	case protocol.KEY_ESCAPE: m.focus = .Body
	case protocol.KEY_CTRL_S:
		if valid { return activate(m,.Button) }
	case protocol.KEY_TAB:
		switch m.focus {
		case .Body: m.focus = .File
		case .File: m.focus = .Button
		case .Button, .Item: m.focus = .Body
		}
	case:
		if m.focus == .Body { edit_key(m,k) }
		else if valid && (k == 13 || k == ' ') {
			target := m.focus
			save := activate(m,target)
			// Space repeats. Leave keyboard focus on the button or
			// the menu owner until explicit navigation back to text.
			if k == ' ' && target != .File {
				m.focus = .File if target == .Item else target
			}
			return save
		}
	}
	return false
}
