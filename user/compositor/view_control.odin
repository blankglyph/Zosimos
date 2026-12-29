package compositor

import "os:abi"
import "os:protocol"

// Separate methods per slot. The desktop revokes both before reusing a
// slot. One binding and one selection can be current for a given view.
VIEW_BIND :: 70
VIEW_ACTION :: 72
#assert(VIEW_BIND+protocol.GRID_WINDOWS <= VIEW_ACTION)
VIEW_VERSION :: 1
View_Action :: enum u8 { Bind, Select, Replace, Repaint }
View_Message :: struct #packed {
	version: u8,
	action: View_Action,
	binding, selection: u64,
}

view_message :: proc "contextless" (m: ^abi.Message) -> (View_Message, bool) {
	if m.length != size_of(View_Message) { return {}, false }
	msg: View_Message
	copy((cast(^[size_of(msg)]u8)&msg)[:], m.bytes[:m.length])
	return msg, msg.version == VIEW_VERSION && msg.action <= .Repaint && msg.binding != 0 &&
	            (msg.action == .Select) == (msg.selection != 0)
}

View_Control :: struct {
	binding, selection: u64,
	binding_pending, attached, replace, repaint: bool,
	due: int,
}

next_action :: proc "contextless" (v: ^View_Control) -> (View_Message, bool) {
	msg := View_Message{version=VIEW_VERSION, binding=v.binding}
	if v.replace { msg.action = .Replace }
	else if !v.attached { return {}, false }
	else if v.repaint { msg.action = .Repaint }
	else if v.selection != 0 { msg.action, msg.selection = .Select, v.selection }
	else { return {}, false }
	return msg, true
}

// Acknowledgements carry no authority to enable input. The scene alone
// can do that on the corresponding live frame.
acknowledge :: proc "contextless" (v: ^View_Control, msg: View_Message) -> bool {
	if v.binding != msg.binding || v.binding_pending { return false }
	switch msg.action {
	case .Bind:
		if v.attached { return false }
		v.attached = true
	case .Select:
		if !v.attached || msg.selection == 0 || v.selection != msg.selection { return false }
		v.selection, v.due = 0, 0
	case .Repaint:
		if !v.repaint { return false }
		v.repaint = false
	case .Replace: return false
	}
	return true
}
