package compositor

import "os:protocol"
import term "os:terminal"

// Single paired output. Slot order is independent of stacking and history.
// A scene replacement resets the input interval and all these names.
Task_List :: struct {
	ids: [protocol.GRID_WINDOWS]Window_Id,
	recent: Window_Id,
}
#assert(protocol.GRID_WINDOWS == 2)

// The desktop supplies its decision in the same turn that collects a
// shortcut. Names survive view replacement, eligibility does not.
CHOICES_VERSION :: 1
Action_Choices :: struct {
	version: u32,
	focus, block_peer: u16,
	ids: [protocol.GRID_WINDOWS]Window_Id,
}

choice_slot :: proc "contextless" (choices: Action_Choices, id: Window_Id) -> int {
	if id != 0 {
		for member,i in choices.ids {
			if member == id { return i }
		}
	}
	return -1
}

// Retire queued, copied and guarded text immediately. Keep no bytes or
// authority to activate another reader. A superseding cancel forgets this
// interval, even if the next reader belongs to the same terminal.
suspend_choice :: proc "contextless" (s: ^Input_Service) {
	active := s.active && s.focused && !s.paused && !s.lost && s.retry == .None
	uncertain := s.reader != nil && (unsettled_typing(s.reader) || s.reader.wait.guarded != 0)
	cancel_input(s)
	if active { s.suspended = s.generation }
	if s.reader != nil { s.reader.selection_typing = uncertain }
}

choose_window :: proc "contextless" (s: ^Input_Service, p: ^Point_Stream, id: Window_Id) {
	suspend_choice(s)
	s.action,p.selection = .Point_Window,id
}

// Consume the suspension once, before returning the action. An accepted
// choice still waits for scene confirmation. A refusal can only continue
// the already focused route and only across a fresh keyboard boundary.
resume_refused :: proc "contextless" (g: ^Input_Group, choices: Action_Choices, action: protocol.Shortcut, id: Window_Id) -> bool {
	s := &g.targets[g.selected]
	prior := s.suspended
	s.suspended = 0
	if prior == 0 || prior != s.generation || g.scene <= 0 || g.desktop <= 0 ||
	   int(choices.focus) != g.selected+1 || choices.ids[g.selected] == 0 ||
	   !s.focused || s.active || s.paused || s.lost || s.retry != .None || s.action != .None { return false }
	if !(action == .Point_Window && choice_slot(choices,id) < 0 ||
	     action == .Toggle_Focus && choices.block_peer == 1) { return false }
	if s.reader != nil && unsettled_typing(s.reader) {
		lose_reader_keys(s)
		return false
	}
	return true
}

// The desktop serializes close requests and any refusal on INPUT_ACTION.
// A new scene resets both the confirmed list and the pending exclusions.
Close_Refusal :: struct { version: u64, id: Window_Id }
CLOSE_REFUSAL_VERSION :: 1

// The old strip can remain visible through the next render. Once the
// desktop takes the close, no selection can rely on that lifetime alone.
// A refused close can admit a *new* gesture, never refill a frozen hole.
withhold_task :: proc "contextless" (s: ^Input_Service, id: Window_Id) {
	if id == 0 { return }
	for member,i in s.tasks.ids {
		if member == id { s.closing[i] = id }
	}
	for &entry in s.gesture.order[:s.gesture.count] {
		if entry == id { entry = 0 }
	}
	// Withdraw an uncollected offer. If the scene already drew the
	// highlight it removes it with the window, in the same redraw.
	if s.adjust.turn.highlight == id && s.adjust.turn.count != 0 { reset_window_keys(s) }
}

task_closing :: proc "contextless" (s: ^Input_Service, id: Window_Id) -> bool {
	return id != 0 && (id == s.closing[0] || id == s.closing[1])
}

publish_tasks :: proc "contextless" (targets: []Input_Service, list: Task_List) {
	for &s,i in targets {
		s.tasks,s.slot = list,i
		for &id,j in s.closing {
			if id != list.ids[j] { id = 0 }
		}
	}
}

refuse_close :: proc "contextless" (targets: []Input_Service, reply: Close_Refusal) -> bool {
	if reply.version != CLOSE_REFUSAL_VERSION || reply.id == 0 { return false }
	for &s in targets {
		for &id in s.closing {
			if id == reply.id {
				if s.adjust.turn.highlight == id { reset_window_keys(&s) }
				id = 0
			}
		}
	}
	return true
}

Task_Frame :: struct {
	id: Window_Id,
	area, normal: protocol.Rect, // normal is present only while maximized
}

Task_Layout :: struct {
	revision: u64,
	frames: [protocol.GRID_WINDOWS]Task_Frame,
	front, parked: u8,
	history: Task_History,
	guide: bool,
}

// Only a confirmed deliberate selection changes this order. A transfer
// after minimizing or closing is not a selection of the survivor.
Task_History :: struct { recent, prior: u8 } // one-based, zero for an empty entry

activate_task :: proc "contextless" (h: ^Task_History, i: int) {
	if int(h.recent) != i+1 { h.prior,h.recent = h.recent,u8(i+1) }
}

forget_task :: proc "contextless" (h: ^Task_History, i: int) {
	if int(h.recent) == i+1 { h.recent,h.prior = h.prior,0 }
	else if int(h.prior) == i+1 { h.prior = 0 }
}

task_bit :: proc "contextless" (i: int) -> u8 { return 1<<uint(i) }

TASK_CELLS :: 28
TASK_WIDTH :: TASK_CELLS*term.CELL_W
TASK_GAP :: 12
TASK_GUIDE :: "Ctrl+Space then N Minimize   X Max/Back   H Hide keys"
#assert(len(TASK_GUIDE) <= 2*TASK_CELLS)

task_area :: proc "contextless" (extent: protocol.Extent, i: int) -> protocol.Rect {
	x := (extent[0]-2*TASK_WIDTH-TASK_GAP)/2+u32(i)*(TASK_WIDTH+TASK_GAP)
	return {x,extent[1]-term.CELL_H,TASK_WIDTH,term.CELL_H}
}

task_extent :: proc "contextless" (extent: protocol.Extent, guide: bool) -> protocol.Extent {
	return {extent[0],extent[1]-(2*term.CELL_H if guide else term.CELL_H)}
}

task_fit :: proc "contextless" (area: protocol.Rect, work: protocol.Extent) -> protocol.Rect {
	if !protocol.grid_fits({area.width,area.height}) || area.width > work[0] || area.height > work[1] { return {} }
	return {min(area.x,work[0]-area.width),min(area.y,work[1]-area.height),area.width,area.height}
}

// Fill the standing allocation. Never reduce the current column count.
task_maximum :: proc "contextless" (area: protocol.Rect, work: protocol.Extent) -> protocol.Rect {
	w := min(work[0],protocol.GRID_MAX[0],max(area.width,u32(1024)))
	if w == 0 { return {} }
	h := min(work[1],protocol.GRID_MAX[1],protocol.GRID_CAPACITY/w)
	if !protocol.grid_fits({w,h}) { return {} }
	return {(work[0]-w)/2,(work[1]-h)/2,w,h}
}

valid_tasks :: proc "contextless" (t: Task_Layout, ids: [2]Window_Id, extent: protocol.Extent, prior: u64) -> bool {
	h := t.history
	if t.revision <= prior || t.front > 1 || t.parked > 3 || h.recent > 2 || h.prior > 2 ||
	   h.prior != 0 && (h.recent == 0 || h.recent == h.prior) ||
	   ids[0] != 0 && ids[0] == ids[1] { return false }
	work := task_extent(extent,t.guide)
	for f,i in t.frames {
		if f.id != ids[i] { return false }
		if f.id == 0 {
			if f != {} || t.parked & task_bit(i) != 0 || int(h.recent) == i+1 || int(h.prior) == i+1 { return false }
		} else if f.area == {} || task_fit(f.area,work) != f.area ||
		          f.normal != {} && (task_fit(f.normal,extent) != f.normal || task_maximum(f.normal,work) != f.area) {
			return false
		}
	}
	return true
}

// The order freezes at the first physical Tab, even if the scene is busy.
// Only named choices leave the input owner. No shortcut uses a slot as a
// fallback for a retired lifetime.
task_chord :: proc "contextless" (s: ^Input_Service, p: ^Point_Stream, event: protocol.Key) -> bool {
	if s.lost || s.action != .None && !s.switch_keys.held { return false }
	action := switch_chord(&s.switch_keys,&s.keys,event)
	if action == .Pass { return false }
	translate(&s.keys,event)
	s.due,s.repeating = 0,0
	if action == .Consume { return true }
	view := Switch_Context{scene=1,input=s.generation}
	items: [2]Switch_Item
	n := 0
	for id,i in s.tasks.ids {
		if id == 0 || task_closing(s,id) { continue }
		items[n] = {id=id,workspace=1,display=1}
		n += 1
		if s.focused && i == s.slot { view.focused = id }
	}
	view.items = items[:n]
	// The second entry is necessarily the other live terminal.
	history := Frame_History{generation=1}
	history.recent[0] = s.tasks.recent
	s.adjust = {mode=.Highlight}
	if action == .Forward || action == .Backward {
		if s.reader != nil { cancel_reader_pointer(s) }
		if p.frame_down || undecided_press(p) != 0 { p.escape_tail = true }
		if step_switch(&s.gesture,view,&history,action) {
			s.adjust.turn.highlight = switch_highlight(&s.gesture,view).id
			queue_window(s,.Highlight)
		} else {
			// The last visible entry can itself be closing. The cancelled
			// Alt release is consumed, so clear the tentative mode now.
			s.switch_keys.cancelled = true
			reset_window_keys(s)
		}
		return true
	}
	// A later primary press can be a close on either lifetime. Do
	// not let the Alt release overtake the unresolved scene decision,
	// even when the matching button release is already in the ring.
	if s.action != .None { action = .Cancel }
	if action == .Commit {
		for i in 0..<p.count {
			e := p.samples[(p.head+i)%len(p.samples)].change
			if e.kind == 1 && e.code == protocol.POINTER_LEFT && e.value == 1 {
				action = .Cancel
				break
			}
		}
	}
	choice := finish_switch(&s.gesture,view,action)
	reset_window_keys(s)
	if choice.item.id != 0 {
		choose_window(s,p,choice.item.id)
	}
	return true
}

task_hit :: proc "contextless" (menu: Window_Menu, extent: protocol.Extent, pixel: Point, time: u64) -> Window_Command {
	for id,i in menu.tasks.ids {
		if id == 0 { continue }
		a := task_area(extent,i)
		if !point_in(pixel,a) { continue }
		if time <= menu.tasks_at || menu.changing { return .Block }
		column := (pixel[0]-a.x)/term.CELL_W
		if column >= 25 { return .Shut_First if i == 0 else .Shut_Second }
		if i+1 == menu.focus {
			if column >= 19 { return .Maximize }
			if column >= 14 { return .Minimize }
		}
		return .First if i == 0 else .Second
	}
	return .None
}

task_press :: proc "contextless" (s: ^Input_Service, p: ^Point_Stream, cmd: Window_Command) {
	if cmd == .First || cmd == .Second || cmd == .Shut_First || cmd == .Shut_Second {
		i := int(cmd == .Second || cmd == .Shut_Second)
		id := s.tasks.ids[i]
		if id == 0 || task_closing(s,id) { return }
		if cmd == .Shut_First || cmd == .Shut_Second {
			if s.focused && s.slot == i { cancel_input(s) }
			s.action,s.close_id = .Close_Task,id
		} else if !s.switch_keys.held && (!s.focused || i != s.slot) {
			choose_window(s,p,id)
		}
	} else if s.focused && !s.switch_keys.held {
		window_command(s,cmd)
	}
}
