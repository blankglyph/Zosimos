package notepad

import "os:protocol"
import sel "os:selection"
import ui "os:controls"

// Retain the meaning of the confirmed picture independently of a
// submitted loan. Equal dimensions do not identify a file or an action.
View :: struct {
	sequence, epoch, proposal, selection, revision, closing: u64,
	size: protocol.Extent,
	focus: Control,
	access: Access,
	active, saving, enabled, failed, copy_only: bool,
	change: sel.Handoff,
	page: int,
	message: string,
	draft: Text,
	draft_dirty: bool,
	place: ui.Selection,
}

matches :: proc "contextless" (e: ^protocol.Window_Event, shown,live: View, sample: u64, shortcut := false) -> bool {
	if shown.failed || !shown.active || shown.epoch != live.epoch || !protocol.matches_window_view(e,sample,shown.sequence) { return false }
	// An ordered text edit can enable Ctrl+S in this same batch. It
	// cannot change the document or turn the shortcut into another action.
	if shortcut {
		return shown.selection == live.selection && shown.revision == live.revision &&
		       shown.access == live.access && shown.closing == live.closing && !shown.saving
	}
	return shown == live
}

// Two complete clicks can be delivered in the same window batch. The
// first click moves the caret without moving the underlying text. Only
// a press inside that text may ignore these two logical endpoints.
matches_point :: proc "contextless" (e: ^protocol.Window_Event, shown,live: View, p: protocol.Window_Point) -> bool {
	current := live
	if p.kind == .Down && p.outside == 0 && shown.focus == .Body && shown.closing == 0 {
		f := form(shown)
		if ui.hit(&f,int(p.position[0]),int(p.position[1])).key == id(.Body) {
			current.draft.caret = shown.draft.caret
			current.place.anchor = shown.place.anchor
		}
	}
	return matches(e,shown,current,p.view)
}

// The input service marks repeats and ambiguous batches with view zero.
// After a modal or document change require one fresh key sampled on a
// later, actually presented frame. Ordinary typing may then repeat across
// redraws until the next boundary. A pointer cannot rearm the keyboard.
Key_Boundary :: struct {
	through: u64,
	waiting: bool,
}

accept_keys :: proc "contextless" (b: ^Key_Boundary, e: ^protocol.Window_Event, sample, shown: u64) -> bool {
	if !b.waiting { return true }
	if sample <= b.through || !protocol.matches_window_view(e,sample,shown) { return false }
	b^ = {}
	return true
}

Press :: ui.Press

cancel :: proc "contextless" (m: ^Editor) {
	ui.cancel(&m.drag,&m.place,&m.text.caret)
	m.last = {}
}

// Check the control on both descriptions. No action runs from paint.
clicked :: proc "contextless" (m: ^Editor, held: ^Press, shown: View, p: protocol.Window_Point, valid: bool) -> u16 {
	if !valid || p.outside != 0 || p.kind == .Wheel { held^ = {}; return 0 }
	x,y := int(p.position[0]),int(p.position[1])
	f := form(shown)
	live := description(m,int(shown.size[0]),int(shown.size[1]))
	a,b := ui.hit(&f,x,y),ui.hit(&live,x,y)
	if ui.click(held,p.view,a,b,p.kind == .Down,p.kind == .Up) { return a.key }
	return 0
}

near :: proc "contextless" (a,b: protocol.Window_Point) -> bool {
	for value,i in a.position { if abs(int(value)-int(b.position[i])) > 4 { return false } }
	return true
}

point :: proc "contextless" (m: ^Editor, held: ^Press, shown: View, p: protocol.Window_Point, valid: bool) -> bool {
	if m.closing != 0 { held^ = {}; return false }
	x,y := int(p.position[0]),int(p.position[1])
	t := &m.text
	pos: Positions
	if p.kind == .Down || p.kind == .Wheel {
		held^ = {}
		ui.cancel(&m.drag,&m.place,&t.caret)
		if !valid || p.outside != 0 { m.last = {}; return false }
		f := form(shown)
		if ui.hit(&f,x,y).key == id(.Body) {
			l := metrics(m,&pos)
			if p.kind == .Wheel {
				m.last = {}
				ui.scroll(l,&m.place,-int(p.wheel))
				return false
			}
			m.drag = {true,t.caret,m.place}
			m.focus = .Body
			t.caret = ui.pick(l,x,y)
			prev := m.last
			m.last = {}
			if p.modifiers & protocol.KEY_SHIFT == 0 {
				m.place.anchor = t.caret
				if prev.time_ns != 0 && p.time_ns >= prev.time_ns && p.time_ns-prev.time_ns <= 500_000_000 && near(p,prev) {
					for m.place.anchor > 0 && t.bytes[m.place.anchor-1] > ' ' { m.place.anchor -= 1 }
					for t.caret < t.length && t.bytes[t.caret] > ' ' { t.caret += 1 }
					m.drag = {}
				} else { m.last = p }
			}
			return false
		}
		m.last = {}
	} else if m.drag.held {
		// The captured text gesture survives its own selection redraw.
		// Changes of document, width, focus or input generation cancel it.
		if !near(p,m.last) || p.outside != 0 { m.last = {} }
		if p.outside & 4 != 0 { t.caret = 0 }
		else if p.outside & 8 != 0 { t.caret = t.length }
		else { t.caret = ui.pick(metrics(m,&pos),x,y) }
		if p.kind == .Up { m.drag = {} }
		follow(m)
		return false
	}
	k := clicked(m,held,shown,p,valid)
	if k != 0 { return activate(m,Control(k-1)) }
	return false
}

// A release of Shift can change the spelling of the same repeating key.
control_key :: proc "contextless" (k: u8) -> u8 {
	if k == 'Y' || k == 'y' { return 'y' }
	if k == ' ' { return ' ' }
	return 0
}

key :: proc "contextless" (m: ^Editor, k: u8, valid: bool, modifiers: u8 = 0, sampled := true) -> bool {
	if m.closing != 0 { return false }
	if k == protocol.KEY_ESCAPE && m.drag.held { cancel(m); return false }
	m.drag,m.last = {},{}
	// A click or a dialog answer can return to text with the key still
	// down. Ambiguous repeats belong to that control, even after Open.
	physical := control_key(k)
	if sampled || physical != m.control_key { m.control_key = 0 }
	if m.focus != .Body { m.control_key = physical }
	else if m.control_key != 0 { return false }
	// Command letters are still printable bytes in the detailed stream.
	if modifiers & protocol.KEY_CONTROL != 0 && k >= 32 && k <= 126 {
		command(m,k,modifiers)
		return false
	}
	if menu(m.focus) && (k == protocol.KEY_UP || k == protocol.KEY_DOWN) {
		options := [?]Control{.Item,.Copy,.Open,.New}
		for control,i in options {
			if m.focus == control {
				m.focus = options[(i+(1 if k == protocol.KEY_DOWN else 3))%4]
				break
			}
		}
		return false
	}
	switch k {
	case protocol.KEY_ESCAPE:
		if m.focus == .Body { m.place.anchor = m.text.caret }
		m.focus = .Body
	case protocol.KEY_CTRL_S:
		if valid { return activate(m,.Button) }
	case protocol.KEY_TAB:
		if menu(m.focus) { m.focus = .Body; return false }
		f := describe(max(m.width,640),max(m.height,384),m.focus,can_save(m),false,m.saving,m.dirty)
		m.focus = Control(ui.next(&f,id(m.focus),modifiers & protocol.KEY_SHIFT != 0)-1)
	case:
		if m.focus == .Body { edit_key(m,k,modifiers & protocol.KEY_SHIFT != 0) }
		else if valid && (k == 13 || k == ' ') {
			target := m.focus
			save := activate(m,target)
			// Space repeats. Leave keyboard focus on the button or
			// the menu owner until explicit navigation back to text.
			if k == ' ' && target != .File {
				m.focus = .File if menu(target) else target
			}
			return save
		}
	}
	return false
}
