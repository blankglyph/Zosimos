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
		if id == 0 { continue }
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
		} else { s.switch_keys.cancelled = true }
		queue_window(s,.Highlight)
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
		cancel_input(s)
		s.action,p.selection = .Point_Window,choice.item.id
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
		if id == 0 { return }
		if cmd == .Shut_First || cmd == .Shut_Second {
			if s.focused && s.slot == i { cancel_input(s) }
			s.action,s.close_id = .Close_Task,id
		} else if !s.switch_keys.held && (!s.focused || i != s.slot) {
			cancel_input(s)
			s.action,p.selection = .Point_Window,id
		}
	} else if s.focused && !s.switch_keys.held {
		window_command(s,cmd)
	}
}
