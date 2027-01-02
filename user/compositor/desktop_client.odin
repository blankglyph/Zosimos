#+build freestanding
package compositor

import "os:abi"
import "os:protocol"
import sel "os:selection"
import rt "os:native"
import fs "os:storage"

Desktop_App :: struct {
	factory: int,
	state: protocol.Instance,
	file: File_Picker,
	id: Window_Id,
	active, shown, panel, closing: bool,
}

when abi.OFFLINE_KIT {
	call_factory :: proc "contextless" (d: ^Grid_Desktop,action: protocol.Instance_Command,key := "") -> int {
		a := &d.app
		if a.factory <= 0 { return protocol.NO_SURFACE }
		r := protocol.Instance_Request{version=protocol.WINDOW_VERSION,action=action,id=a.state.id,scene=a.state.scene}
		if len(key) > len(r.selector) { return abi.INVALID }
		r.length = u8(copy(r.selector[:],transmute([]u8)key))
		packet := transmute([size_of(r)]u8)r
		rc := rt.request(a.factory,protocol.WINDOW_FACTORY,string(packet[:]))
		if rc != 0 { return rc }
		m := rt.message()
		if m.length != size_of(a.state) { return abi.INVALID }
		copy((cast(^[size_of(a.state)]u8)&a.state)[:],m.bytes[:m.length])
		if a.state.version != protocol.WINDOW_VERSION { return abi.INVALID }
		return 0
	}

	send_client :: proc "contextless" (d: ^Grid_Desktop,action: Client_Command) -> int {
		a := &d.app.state
		q := Client_Control{action,a.id,a.scene,a.requested,a.length,a.selector,d.app.id}
		packet := transmute([size_of(q)]u8)q
		return rt.request(d.source,SOURCE,string(packet[:]))
	}

	desktop_panel :: proc "contextless" (d: ^Grid_Desktop,mode: Panel_Mode,text: string) {
		clear_selection(d)
		p := Panel_Request{mode=mode}
		p.length = u8(copy(p.text[:],transmute([]u8)text))
		if mode == .Leaf || mode == .Confirm_File || mode == .Browse {
			p.name,p.row = d.app.file.leaf,d.app.file.row
			p.overflow = mode == .Leaf && d.app.file.overflow
		}
		if mode == .Running || mode == .Start {
			state := &d.app.state
			left := len(p.text)-int(p.length)
			p.length += u8(copy(p.text[p.length:],state.selector[:min(left,int(state.length))]))
		}
		packet := transmute([size_of(p)]u8)p
		d.app.panel = rt.request(d.source,SOURCE,string(packet[:])) == 0
	}

	failure_label :: proc "contextless" (rc: int) -> string {
		switch rc {
		case protocol.NO_SURFACE: return "App needs more desktop memory. Esc to return"
		case protocol.NO_ROUTE: return "App needs a spare route. Finish a job and try again."
		case protocol.NO_BUILD: return "No build slot. Close another job and try again."
		case protocol.NO_WORKER: return "Loader needs free memory or a task slot."
		case protocol.NO_CHILD: return "App needs free memory or a task slot."
		case protocol.NO_IMAGE: return "Not enough memory for the program."
		case protocol.NO_WRITER: return "Not enough memory for the window."
		case protocol.NO_INSTANCE: return "Window limit reached. Restart to try again."
		case protocol.LOAD_COMMAND: return "Command only. Run it in a terminal."
		case fs.CONFLICT, protocol.LOAD_CHANGED: return "Package changed. Check it before opening again."
		case fs.CORRUPT, abi.BAD_IMAGE, protocol.LOAD_FAILED: return "App failed verification. Check apps."
		case fs.NEWER_APP, fs.RECORDED_WINDOW: return "Recorded app needs another reader. Keep this disk."
		case abi.DENIED: return "App access denied. Check the installed build."
		case fs.IO, fs.OFFLINE, protocol.LOAD_OFFLINE: return "Storage offline. Check storage in a terminal."
		case abi.NOT_FOUND: return "No installed window by that name. F5 to retry."
		case abi.CANCELLED: return "Cancelled. Select a window to continue."
		case abi.NO_SPACE: return "App resources busy. Finish a job and try again."
		}
		return "Cannot open this build. Check installation. Esc back"
	}

	client_status :: proc "contextless" (d: ^Grid_Desktop) {
		switch d.app.state.phase {
		case .Vacant,.Ended: desktop_panel(d,.Name,"Open app (Esc back): ")
		case .Loading: desktop_panel(d,.Loading,"Checking package. Esc to cancel")
		case .Prepared: desktop_panel(d,.Start,"Enter open/Esc back > ")
		case .Retiring: desktop_panel(d,.Notice,"App stopping. Esc back")
		case .Running: desktop_panel(d,.Running,"Enter focus/X stop/Esc  ")
		}
	}

	bind_instance :: proc "contextless" (d: ^Grid_Desktop,launch: bool) {
		a := &d.app
		id := send_client(d,.Bind)
		rc := id
		if id > 0 {
			rc = call_factory(d,.Commit if launch else .Attach)
			if rc == 0 { a.id = Window_Id(id); return }
			_ = send_client(d,.Detach)
		}
		if launch { _ = call_factory(d,.Cancel) }
		if rc != abi.CLOSED { desktop_panel(d,.Notice,failure_label(rc)) }
	}

	refresh_app :: proc "contextless" (d: ^Grid_Desktop,restore := false) {
		a := &d.app
		phase := a.state.phase
		if restore { a.file.ticket,a.file.create = 0,false; cancel_choice(&a.file); drop_grant(&a.file.offered); drop_grant(&a.file.granted) }
		if restore { a.id,a.shown,a.active,a.panel,a.closing = 0,false,false,false,false }
		if call_factory(d,.Inspect) != 0 { return }
		switch a.state.phase {
		case .Prepared:
			if restore || !a.panel { _ = call_factory(d,.Cancel) }
			else { client_status(d) }
		case .Running:
			if a.id == 0 { bind_instance(d,false) }
		case .Ended:
			if a.id != 0 || restore && a.state.id != 0 {
				a.file.ticket,a.file.create = 0,false
				cancel_choice(&a.file)
				drop_grant(&a.file.offered)
				drop_grant(&a.file.granted)
				if a.active || a.panel { clear_selection(d) }
				_ = send_client(d,.Detach)
				a.id,a.shown,a.closing = 0,false,false
				d.parked &~= task_bit(CLIENT_INDEX)
				d.record.frames[CLIENT_INDEX] = {}
				d.record.parked &~= task_bit(CLIENT_INDEX)
				forget_task(&d.record.history,CLIENT_INDEX)
			}
			if !restore && a.state.reason != 0 {
				if phase == .Running {
					if !d.focused { desktop_panel(d,.Notice,"App ended unexpectedly. F5 to reopen.") }
				} else if a.panel {
					// Only the loader can establish an ABI mismatch. Never
					// interpret a running application's exit as this status.
					buf: protocol.ABI_Message
					code := a.state.reason
					if n := protocol.abi_requirement(code); phase == .Loading && n != 0 {
						line := protocol.abi_message(&buf,n,true)
						for &b in buf[:len(line)] { if b == 13 || b == 10 { b = ' ' } }
						desktop_panel(d,.Notice,line)
					} else { desktop_panel(d,.Notice,failure_label(code)) }
				}
			}
		case .Vacant,.Loading,.Retiring:
		}
	}

	select_app :: proc "contextless" (d: ^Grid_Desktop,transfer: bool) {
		if !d.app.shown || d.app.id == 0 { return }
		clear_selection(d)
		q := Selection{version=SELECTION_VERSION,kind=.Transfer if transfer else .Window,window=d.app.id}
		if request_selection(d.source,q) > 0 {
			d.app.active = true
			d.parked &~= task_bit(CLIENT_INDEX)
		}
	}

	read_panel :: proc "contextless" (d: ^Grid_Desktop,actions: int) {
		a := &d.app
		if a.id != 0 {
			settle_file(d)
			rc := send_client(d,.Poll)
			if rc > 0 { a.shown = true }
			if rc == 2 && a.closing {
				refusal := Close_Refusal{CLOSE_REFUSAL_VERSION,a.id}
				packet := transmute([size_of(refusal)]u8)refusal
				_ = rt.request(actions,protocol.INPUT_ACTION,string(packet[:]))
				a.closing = false
			}
		}
		requested_choice(d)
		if !a.panel || rt.request(d.source,SOURCE,"A") != 0 { return }
		p: Panel_Result
		m := rt.message()
		if m.length != size_of(p) { return }
		copy((cast(^[size_of(p)]u8)&p)[:],m.bytes[:m.length])
		clear_selection(d)
		switch p.action {
		case .Launch:
			rc := call_factory(d,.Prepare,string(p.input[:p.length]))
			if rc == 0 { client_status(d) }
			else { desktop_panel(d,.Notice,failure_label(rc)) }
		case .Start:
			if a.state.phase == .Prepared { bind_instance(d,true) }
		case .Focus:
			if p.instance == a.state.id { select_app(d,false) }
		case .Stop:
			if p.instance == a.state.id { _ = call_factory(d,.Stop) }
		case .Read,.Edit:
			a.file.edit = u8(p.action == .Edit)
			if p.instance != a.state.id || !protocol.window_access(a.state.requested,a.file.edit) {
				desktop_panel(d,.Notice,"This build cannot use that mode.")
			} else if rc := start_choice(d); rc != 0 { choice_failure(d,rc) }
		case .Pick,.Browse,.Previous,.Next,.Choose,.Back,.Fill,.Grant:
			file := &a.file
			if p.instance != a.state.id || file.route <= 0 { choice_failure(d,abi.CLOSED); return }
			#partial switch p.action {
			case .Pick:
				name := sel.Name{p.length,p.input}
				listed := file.filled && name == file.leaf
				file.leaf = name
				step_choice(d,.Select if listed else .Resolve)
			case .Browse:
				file.row,file.filter = 0,sel.Name{p.length,p.input}
				file.overflow = p.overflow
				step_choice(d,.Browse)
			case .Previous,.Next:
				if p.action == .Previous && file.row > 0 { file.row -= 1 }
				if p.action == .Next && file.row < fs.LIST_LIMIT-1 { file.row += 1 }
				step_choice(d,.Browse)
			case .Back:
				file.leaf,file.filled = file.filter,false
				choice_field(d)
			case .Fill:
				file.filled,file.overflow = true,false
				choice_field(d)
			case .Choose: step_choice(d,.Select)
			case .Grant: step_choice(d,.Authorize)
			}
		case .Cancel:
			end_choice(d,true)
			if a.state.phase == .Loading || a.state.phase == .Prepared { _ = call_factory(d,.Cancel) }
		case .None:
		}
	}
}
