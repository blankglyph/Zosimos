package compositor

import "os:protocol"
import term "os:terminal"

// One private, ordered set of named actions. The input owner never grants
// geometry or forwards a key code. Only the controller can take a turn.
Window_Command :: enum u8 {
	None, Menu, Move, Resize, Open, Other, Close, Reopen,
	Left, Right, Up, Down, Fine_Left, Fine_Right, Fine_Up, Fine_Down,
	Edge, Commit, Cancel, Block,
	Highlight, Guide, First, Second, Shut_First, Shut_Second, Minimize, Maximize, Third, Shut_Third,
	Start, Shut_Down, Dismiss_Start,
}
Window_Turn :: struct {
	ticket, generation: u64,
	highlight: Window_Id,
	slot, count: u8,
	commands: [32]Window_Command,
}
Window_Keys :: struct {
	mode: Window_Command,
	menu: u8,
	issued: u8,
	turn: Window_Turn,
}

// Revoking an interval also invalidates any unread answer. Releasing a
// held arrow after this point cannot start a new repeat.
reset_window_keys :: proc "contextless" (s: ^Input_Service) {
	w := &s.adjust
	if w.mode == .None && w.turn.count == 0 { return }
	w^ = {}
	w.turn.count,w.turn.commands[0] = 1,.Cancel
	s.repeating,s.due = 0,0
}

queue_window :: proc "contextless" (s: ^Input_Service, command: Window_Command) {
	w := &s.adjust
	if command == .Cancel {
		reset_window_keys(s)
		return
	}
	// Never reinterpret the Enter following a dropped step as shell input.
	if int(w.turn.count) == len(w.turn.commands) { lose_reader_keys(s); return }
	w.turn.commands[w.turn.count] = command
	w.turn.count += 1
}

window_command :: proc "contextless" (s: ^Input_Service, cmd: Window_Command) {
	w := &s.adjust
	s.repeating,s.due = 0,0
	#partial switch cmd {
	case .Menu, .Move, .Resize:
		w.mode,w.menu = cmd,0
	case .Minimize:
		if s.tasks.ids[s.slot] == 0 { return }
		cancel_input(s)
		s.action,s.close_id = .Minimize,s.tasks.ids[s.slot]
		return
	case .Maximize, .Guide:
		w.mode = .None
	case .Commit:
		w.mode = .None
	case .Other:
		suspend_choice(s)
		s.action,s.peer_only = .Toggle_Focus,true
		return
	case .Open, .Close, .Reopen:
		cancel_input(s)
		if cmd == .Close { s.action,s.close_id = .Close_Window,0 }
		else { s.action = .Open_Terminal }
		return
	}
	queue_window(s,cmd)
}

window_direction :: proc "contextless" (code: u16, fine: bool) -> Window_Command {
	switch code {
	case 105: return .Fine_Left if fine else .Left
	case 106: return .Fine_Right if fine else .Right
	case 103: return .Fine_Up if fine else .Up
	case 108: return .Fine_Down if fine else .Down
	}
	return .None
}

// Remappable function row defaults. Ctrl+Space also opens the menu on
// keyboards where the host owns the function keys.
MENU_KEY :: #config(WINDOW_MENU_KEY, 64)
MOVE_KEY :: #config(WINDOW_MOVE_KEY, 65)
RESIZE_KEY :: #config(WINDOW_RESIZE_KEY, 66)
#assert(MENU_KEY >= 59 && MENU_KEY <= 66 && MOVE_KEY >= 59 && MOVE_KEY <= 66 && RESIZE_KEY >= 59 && RESIZE_KEY <= 66)
#assert(MENU_KEY != MOVE_KEY && MOVE_KEY != RESIZE_KEY && MENU_KEY != RESIZE_KEY)

// Called after translation has recorded the physical edge, but before
// any text, page action or repeat can enter the terminal queue.
window_key :: proc "contextless" (s: ^Input_Service, event: protocol.Key, fresh: bool, now: int,
                                 stream: ^Point_Stream) -> bool {
	k := &s.keys.held
	ctrl,shift := k[29] || k[97],k[42] || k[54]
	code := event.code
	w := &s.adjust
	if !fresh { return w.mode != .None }
	if w.mode == .None {
		if !s.focused || s.lost || s.action != .None || k[56] || k[100] ||
		   stream.primary || stream.frame_down || undecided_press(stream) != 0 { return false }
		cmd := Window_Command.None
		if ctrl && code == 57 { cmd = .Menu }
		if !ctrl {
			switch code {
			case MENU_KEY: cmd = .Menu
			case MOVE_KEY: cmd = .Move
			case RESIZE_KEY: cmd = .Resize
			}
		}
		if cmd == .None { return false }
		window_command(s,cmd)
		return true
	}
	// Escape, supervisor shortcuts and job cancellation remain independent.
	if ctrl && (code == 27 || code == 28 || code == 96 || code == 17 || code == 20 || code == 46 || code == 2 || code == 3 || code == 19 && s.retry != .None) {
		reset_window_keys(s)
		return false
	}
	if code == 1 || code == MENU_KEY || ctrl && code == 57 {
		window_command(s,.Cancel)
		return true
	}
	if w.mode == .Start { return true }
	if w.mode == .Menu {
		cmd := Window_Command.None
		switch code {
		case 105,103: w.menu = (w.menu+4)%5; cmd = .Left
		case 106,108,15: w.menu = (w.menu+1)%5; cmd = .Right
		case 28,96: cmd = Window_Command(u8(Window_Command.Move)+w.menu)
		case 49: if s.tasks.ids != {} { cmd = .Minimize }
		case 45: if s.tasks.ids != {} { cmd = .Maximize }
		case 35: if s.tasks.ids != {} { cmd = .Guide }
		case 50,MOVE_KEY: cmd = .Move
		case 19,RESIZE_KEY: cmd = .Resize
		}
		if cmd != .None { window_command(s,cmd) }
		return true
	}
	if code == 28 || code == 96 { window_command(s,.Commit); return true }
	if code == 15 && w.mode == .Resize { window_command(s,.Edge); return true }
	cmd := window_direction(code,shift)
	if cmd != .None {
		window_command(s,cmd)
		if w.mode != .None && now <= max(int)-REPEAT_DELAY_NS { s.repeating,s.due = code,now+REPEAT_DELAY_NS }
	}
	return true
}

// A short second exchange validates the issued prefix against withdrawal.
// New keys behind it remain queued. No action is replayed on a lost reply.
offer_window_turn :: proc "contextless" (s: ^Input_Service, slot: int, ticket: u64) -> Window_Turn {
	w := &s.adjust
	w.issued = w.turn.count
	w.turn.slot,w.turn.generation,w.turn.ticket = u8(slot+1),s.generation,ticket
	return w.turn
}

take_window_turn :: proc "contextless" (s: ^Input_Service, ticket: u64) -> bool {
	w := &s.adjust
	if ticket == 0 || w.issued == 0 || w.turn.ticket != ticket || w.turn.generation != s.generation { return false }
	n := int(w.turn.count-w.issued)
	for i in 0..<n { w.turn.commands[i] = w.turn.commands[i+int(w.issued)] }
	w.turn.count,w.issued,w.turn.ticket = u8(n),0,0
	return true
}

Window_Menu :: struct {
	focus: int, // one-based confirmed target
	shown: Window_Command,
	changed_at: u64,
	unsettled, empty, changing: bool,
	tasks: Task_List,
	tasks_at: u64,
	start: Start_Mode,
	start_at: u64,
	start_pending: bool,
}

REOPEN_LABEL :: "Ctrl+Enter to reopen a terminal"
reopen_area :: proc "contextless" (extent: protocol.Extent) -> protocol.Rect {
	w, h :: len(REOPEN_LABEL)*term.CELL_W, term.CELL_H
	#assert(w <= protocol.WINDOW_WIDTH && h <= protocol.WINDOW_HEIGHT)
	if extent[0] < w || extent[1] < h { return {} }
	return {(extent[0]-w)/2,(extent[1]-h)/2,w,h}
}

title_hit :: proc "contextless" (slot: int, size: protocol.Extent, local: Point) -> Window_Command {
	owner := Window_Owner.Application if slot == CLIENT_INDEX else Window_Owner.Terminal
	if !frame_fits(owner,size) { return .None }
	r := title_buttons(size[0],owner)
	if !point_in(local,r) { return .None }
	switch (local[0]-r.x)/TITLE_STEP {
	case 0: return .Minimize
	case 1: return .Maximize
	}
	return .Shut_First if slot == 0 else .Shut_Second if slot == 1 else .Shut_Third
}

// The mark and title share the exact same margin as the glyphs. These
// actions are considered only after cursor, stacking and hit validation.
window_hit :: proc "contextless" (menu: Window_Menu, extent: protocol.Extent, a: ^Point_Reply($N),
                                 r: Point_Result, time: u64, owner := Window_Owner.None) -> Window_Command {
	if cmd := task_hit(menu,extent,r.pixel,time); cmd != .None { return cmd }
	if menu.empty && menu.focus == 0 && r.slot == 0 && time > menu.changed_at &&
	   point_in(r.pixel,reopen_area(extent)) { return .Reopen }
	i := int(r.slot)-1
	if i >= 0 && i < N && r.hit.frame {
		if cmd := title_hit(i,a.sizes[i],r.hit.local); cmd != .None {
			if menu.tasks.ids[i] != r.hit.window || menu.changing || time <= menu.tasks_at ||
			   menu.unsettled || time <= menu.changed_at { return .Block }
			return cmd
		}
	}
	if menu.focus == 0 || int(r.slot) != menu.focus || !r.hit.frame { return .None }
	// The mark and menu below are laid out on terminal cells.
	if owner == .Application { return .None }
	x,y := int(r.hit.local[0]),int(r.hit.local[1])
	if y < FRAME_EDGE || y >= FRAME_HEADER { return .None }
	margin := int(term.cell_area(point_size(a,menu.focus-1)).x)
	if x < margin-8 || x >= margin+40+30*term.CELL_W { return .None }
	if menu.unsettled || time <= menu.changed_at { return .Block }
	if x < margin+30 { return .Menu if menu.shown == .None else .Cancel }
	if x >= margin+40 && menu.shown == .Menu {
		return Window_Command(int(Window_Command.Move)+(x-margin-40)/(6*term.CELL_W))
	}
	return .None
}

over_title :: proc "contextless" (held: Title_Hold, r: Point_Result, a: ^Point_Answer) -> bool {
	i := int(r.slot)-1
	return i >= 0 && i < len(a.windows) && r.hit.frame && held.button.window == r.hit.window &&
	       title_hit(i,a.sizes[i],r.hit.local) == held.button.command
}

title_candidate :: proc "contextless" (s: ^Input_Service, p: ^Point_Stream, selected, at: int,
                                      r: Point_Result, a: ^Point_Answer, targets: []Input_Service) -> Title_Hold {
	i := int(r.slot)-1
	if i < 0 || i >= len(targets) || i >= len(a.windows) || !r.hit.frame || r.hit.window == 0 ||
	   s.tasks.ids[i] != r.hit.window || task_closing(s,r.hit.window) ||
	   s.lost || s.retry != .None || s.action != .None || s.cycle.pending != 0 ||
	   s.reader != nil && s.reader.wait.guarded != 0 || !point_grant_current(p,at,s,selected) { return {} }
	owner := Window_Owner.Application if i == CLIENT_INDEX else Window_Owner.Terminal
	if !current_hit(r,a,i,owner) || r.command == .None || r.command != title_hit(i,a.sizes[i],r.hit.local) { return {} }
	if r.command == .Minimize || r.command == .Maximize {
		if s.switch_keys.held || s.adjust.mode != .None && s.adjust.mode != .Menu ||
		   !point_grant_current(p,at,&targets[i],i) || targets[i].fresh & task_bit(i) != 0 { return {} }
	}
	area := protocol.Rect{a.origins[i][0],a.origins[i][1],a.sizes[i][0],a.sizes[i][1]}
	return {{r.hit.window,r.command},area,selected,s.generation,targets[i].generation}
}

press_control :: proc "contextless" (s: ^Input_Service, p: ^Point_Stream, slot: int, at: int,
                                    r: Point_Result, a: ^Point_Answer, targets: []Input_Service = nil) -> bool {
	cmd := r.command
	if cmd == .None {
		// A click outside the menu dismisses it. Selecting a sibling
		// still follows the normal one-press focus and drag path.
		if s.adjust.mode == .None { return false }
		if s.switch_keys.held {
			s.switch_keys.cancelled = true
			s.gesture = {}
		}
		window_command(s,.Cancel)
		return r.slot == 0 || int(r.slot) == slot+1
	}
	if s.lost || s.retry != .None || s.action != .None || s.cycle.pending != 0 ||
	   !point_grant_current(p,at,s,slot) { return true }
	if cmd >= .First && cmd <= .Shut_Third {
		if s.reader != nil && s.reader.wait.guarded != 0 { lose_reader_keys(s); return true }
		if r.slot == 0 { task_press(s,p,cmd); return true }
		p.title = title_candidate(s,p,slot,at,r,a,targets)
		p.frame_down = p.title != {}
		return true
	}
	if s.switch_keys.held { return true }
	if cmd == .Start || cmd == .Shut_Down || cmd == .Dismiss_Start {
		if r.slot != 0 || s.reader != nil && s.reader.wait.guarded != 0 { return true }
		if cmd == .Start && s.adjust.mode == .None {
			s.adjust.mode = .Start
			window_command(s,.Start)
		} else if cmd == .Shut_Down && s.adjust.mode == .Start {
			window_command(s,.Shut_Down)
		} else if cmd == .Dismiss_Start {
			s.adjust.mode = .None
			window_command(s,.Dismiss_Start)
		}
		return true
	}
	if cmd == .Reopen {
		if !s.focused && r.slot == 0 && a.windows == {} { window_command(s,cmd) }
		return true
	}
	if int(r.slot) != slot+1 || !r.hit.frame || !s.focused || !current_hit(r,a,slot) { return true }
	// A press that changes what Enter means cannot release a guarded
	// suffix to the shell. Ask the user to resume at the existing warning.
	if s.reader != nil && s.reader.wait.guarded != 0 { lose_reader_keys(s); return true }
	if cmd == .Menu && s.adjust.mode == .None || cmd == .Cancel && s.adjust.mode != .None {
		window_command(s,cmd)
	} else if s.adjust.mode == .Menu && cmd >= .Move && cmd <= .Close {
		if cmd == .Other {
			if id := a.windows[1-slot]; id != 0 && !task_closing(s,id) {
				choose_window(s,p,id)
			} else { window_command(s,.Cancel) }
		} else {
			window_command(s,cmd)
			if cmd == .Close { s.close_id = r.hit.window }
		}
	}
	return true
}
