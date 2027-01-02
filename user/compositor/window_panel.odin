#+build freestanding
package compositor

import "os:abi"
import "os:protocol"
import sel "os:selection"
import rt "os:native"

Panel_Mode :: enum u8 { None, Name, Loading, Start, Running, Stop, Notice, Mode, Leaf, Confirm_File, Browse }
Panel_Request :: struct #packed {
	mode: Panel_Mode,
	length: u8,
	text: [2*TASK_CELLS]u8,
	name: sel.Name,
	row: u16,
	overflow: bool,
}
Panel_Action :: enum u8 { None, Cancel, Launch, Start, Focus, Stop, Read, Edit, Pick, Grant, Browse, Previous, Next, Choose, Back, Fill }
Panel_Result :: struct #packed {
	action: Panel_Action,
	length: u8,
	input: [255]u8,
	overflow: bool,
	instance: u64,
}
// Private to the confirmed scene and input owner, never exposed to a
// window. A poll advertises actual receiver space. A trusted panel
// consumes immediately and does not borrow the application's prefix.
CLIENT_ROOM :: len(protocol.Window_Event{}.keys)
PANEL_ROOM :: CLIENT_ROOM+1
Client_Focus :: struct #packed { version: u8, focus: protocol.Focus }
Client_Receipt :: struct #packed {
	version, count, click: u8,
	generation: u64,
}
Client_Keys :: struct #packed {
	generation: u64,
	count: u8,
	bytes: [CLIENT_ROOM]u8,
	first_key_ns: u64,
	modifiers: [CLIENT_ROOM]u8,
}
PLAIN_KEYS :: u64(offset_of(Client_Keys,modifiers))
#assert(PLAIN_KEYS == 81 && PLAIN_KEYS != size_of(Point_Question) && PLAIN_KEYS != size_of(Window_Turn))
#assert(size_of(Client_Keys) == 145 && size_of(Client_Keys) != size_of(Point_Question))
#assert(size_of(Client_Keys) != size_of(Window_Turn))

when abi.OFFLINE_KIT {
	panel: struct {
		request: Panel_Request,
		result: Panel_Result,
		sequence, flight, shown: u64,
		armed: bool,
		field: sel.Field,
		offset: int,
		pressed: u8,
	}

	dismiss_panel :: proc "contextless" () {
		if panel.request.mode == .None { return }
		panel.armed,panel.result,panel.request,panel.pressed = false,{},{},0
		floating.dirty = true
	}

	open_panel :: proc "contextless" (request: Panel_Request) -> int {
		if floating.factory <= 0 || request.length > len(request.text) { return protocol.NO_SURFACE }
		dismiss_panel()
		if request.mode != .None {
			dismiss_start()
			if panel.sequence == max(u64) { return abi.NO_SPACE }
			panel.sequence += 1
			panel.request = request
			panel.field,panel.offset = {name=request.name,at=int(request.name.count)},0
			if request.overflow { panel.field.error = .Overflow }
			panel.result.instance = scene_app.event.instance
			floating.dirty = true
		}
		return 0
	}

	show_panel :: proc "contextless" (offset: int,area: protocol.Rect) {
		q := &panel.request
		paper,ink := protocol.RGB{23,37,53},protocol.RGB{240,243,249}
		line := task_line(area,offset,paper)
		if q.mode == .Confirm_File || q.mode == .Browse || q.mode == .Leaf {
			display_choice(line,q,ink)
			return
		}
		task_text(line,0,string(q.text[:q.length]),ink)
		if q.mode == .Name {
			v := &panel.result
			task_text(line,int(q.length),string(v.input[:v.length]),{104,221,207})
			task_text(line,int(q.length+v.length),"_",ink)
		}
	}

	confirm_panel :: proc "contextless" (k: ^Keyboard) {
		if panel.flight != panel.shown { strip.changed_at = u64(rt.monotonic_ns()) }
		panel.shown = panel.flight
		if panel.shown == 0 || panel.shown != panel.sequence || panel.armed ||
		   panel.request.mode == .None || panel.result.action != .None || k.target != 0 { return }
		if apply_focus(CLIENT_INDEX+1) == 0 { panel.armed = true }
		else { dismiss_panel() }
	}

	panel_key :: proc "contextless" (key: u8) {
		if !panel.armed { return }
		panel.pressed = 0
		v := &panel.result
		if key == protocol.KEY_ESCAPE { v.action = .Cancel }
		else {
			switch panel.request.mode {
			case .Mode:
				if key == 'r' || key == 'R' { v.action = .Read }
				if key == 'e' || key == 'E' { v.action = .Edit }
			case .Confirm_File,.Browse,.Leaf:
				choice_key(key)
			case .Name:
				if key == 8 && v.length > 0 {
					v.length -= 1
					v.input[v.length] = 0
				} else if key == 13 && panel.request.mode == .Name && protocol.valid_selector(string(v.input[:v.length])) { v.action = .Launch }
				else if key >= 32 && key < 127 {
					if int(v.length) == protocol.WINDOW_NAME { v.action = .Cancel }
					else { v.input[v.length] = key; v.length += 1 }
				}
				floating.dirty = true
			case .Start:
				if key == 13 { v.action = .Start }
			case .Running:
				if key == 13 { v.action = .Focus }
				if key == 'x' || key == 'X' {
					text := "Force quit? Unsaved work will be lost. Y yes / Esc stay"
					panel.request.mode = .Stop
					panel.request.length = u8(copy(panel.request.text[:],transmute([]u8)text))
					if panel.sequence == max(u64) { v.action = .Cancel }
					else { panel.sequence += 1 }
					panel.armed,floating.dirty = false,true
					_ = apply_focus(0)
				}
			case .Stop:
				if key == 'y' || key == 'Y' { v.action = .Stop }
			case .Notice:
				if key == 13 { v.action = .Cancel }
			case .None, .Loading:
			}
		}
		if v.action != .None {
			panel.armed = false
			_ = apply_focus(0)
			require(rt.set_ready(SOURCE,true) == 0)
		}
	}

	collect_keys :: proc "contextless" (s: ^Input_Service,m: ^abi.Message,room: u32) -> int {
		// Only the current desktop scene may read the application route.
		// A device reset discards the previous generation at the owner.
		q := Client_Keys{generation=s.generation}
		if room != PANEL_ROOM {
			q.first_key_ns = s.first_key_ns
			q.count = u8(stage_client_keys(s,q.bytes[:room],q.modifiers[:]))
		} else {
			for q.count < len(q.bytes) && s.count > 0 {
				key := read_input(s,s.generation)
				if key <= 0 { return abi.DENIED }
				q.bytes[q.count] = u8(key)
				q.count += 1
			}
		}
		if q.count == 0 { return abi.WOULD_BLOCK }
		m.length = size_of(q) if s.detailed && room != PANEL_ROOM else PLAIN_KEYS
		copy(m.bytes[:],(cast(^[size_of(q)]u8)&q)[:m.length])
		return 0
	}

	deliver_keys :: proc "contextless" (k: ^Keyboard,m: ^abi.Message) {
		q: Client_Keys
		copy((cast(^[size_of(q)]u8)&q)[:],m.bytes[:m.length])
		if q.generation == 0 || q.count == 0 || q.count > len(q.bytes) { return }
		if panel.armed {
			for key in q.bytes[:q.count] { panel_key(key) }
			return
		}
		e := &scene_app.event
		if k.target != CLIENT_INDEX+1 || e.active == 0 || e.instance == 0 { return }
		client_generation(q.generation)
		require(int(q.count) <= len(e.keys)-int(e.count))
		d := &scene_app.input
		view := client_view(q.first_key_ns)
		if e.count == 0 { d.key_view = view }
		else if d.key_view != view { d.key_view = 0 }
		if scene_app.detailed { copy(d.modifiers[e.count:],q.modifiers[:q.count]) }
		copy(e.keys[e.count:],q.bytes[:q.count])
		e.count += q.count
		notify_client()
	}

	panel_control :: proc "contextless" (m: ^abi.Message) -> int {
		if m.length == 1 {
			p := panel.result
			if p.action == .None { m^ = {}; return abi.WOULD_BLOCK }
			dismiss_panel()
			m^ = {length=size_of(p)}
			copy(m.bytes[:],(cast(^[size_of(p)]u8)&p)[:])
			return 0
		}
		request: Panel_Request
		copy((cast(^[size_of(request)]u8)&request)[:],m.bytes[:m.length])
		m^ = {}
		return open_panel(request)
	}
}
