package compositor

import "os:protocol"
import term "os:terminal"

// The input owner alone chooses the state. A scene can acknowledge only
// the exact invitation it actually presented on its current focus grant.
Pointer_Notice :: enum u32 { Normal, Checking, Release, Resume, Spare, Unavailable, Returning }
Pointer_Cue :: struct {
	serial: u64,
	state: Pointer_Notice,
}
Point_Recovery :: struct {
	cue: Pointer_Cue,
	key_generation: u64,
	buttons: u8,
	checking_keys, armed, down, pressed, confirmed, spent: bool,
	resuming: bool, // Confirmation already consumed by an outstanding Resume.
}

point_title :: proc "contextless" (state: Pointer_Notice) -> string {
	switch state {
	case .Normal: return term.WINDOW_TITLE
	case .Checking: return "Checking pointer"
	case .Release, .Returning: return "Release buttons"
	case .Resume: return "F11 resume pointer"
	case .Spare: return "F11 spare pointer"
	case .Unavailable: return "Pointer offline"
	}
	return ""
}

reset_invitation :: proc "contextless" (r: ^Point_Recovery) {
	r.armed, r.checking_keys, r.pressed, r.confirmed = false,false,false,false
}

notice :: proc "contextless" (p: ^Point_Stream, state: Pointer_Notice) {
	r := &p.recovery
	reset_invitation(r)
	if r.cue.serial == max(u64) { r.cue.state = .Unavailable }
	else { r.cue = {r.cue.serial+1,state} }
	if r.cue.state != .Resume { r.resuming = false }
	if r.resuming { r.confirmed = true }
	withdraw_points(p)
}

acknowledge_invitation :: proc "contextless" (r: ^Point_Recovery, shown: Pointer_Cue) -> bool {
	if r.cue != shown || shown.serial == 0 || r.armed || r.confirmed ||
	   r.checking_keys || (shown.state != .Resume && shown.state != .Spare) { return false }
	// A bounded keyboard snapshot processes preceding typing normally.
	// Keys already in the ring at acknowledgement cannot confirm recovery.
	r.checking_keys = true
	return true
}

// A reset can discard the physical release. Neither half a press nor
// a confirmation awaiting consumption can move to a new interval.
check_key_interval :: proc "contextless" (r: ^Point_Recovery, generation: u64) {
	if r.key_generation == generation { return }
	r.key_generation = generation
	r.pressed, r.down = false,false
	if r.confirmed && !r.resuming { r.confirmed, r.armed = false,true }
}

confirm_key :: proc "contextless" (r: ^Point_Recovery, k: protocol.Key) {
	if k.code != 87 || k.value > 1 { return }
	if k.value == 1 {
		if !r.down && r.armed { r.pressed = true }
		r.down = true
	} else {
		if r.down && r.armed && r.pressed {
			r.confirmed, r.armed = true,false
		}
		r.pressed, r.down = false,false
	}
}

finish_key_check :: proc "contextless" (r: ^Point_Recovery) {
	if r.checking_keys {
		r.checking_keys, r.armed, r.pressed = false,true,false
	}
}

// A pause is the single attempt after a lost read. Resume confirms the
// boundary after deliberate action. No stale coordinate is carried over.
confirm_state :: proc "contextless" (p: ^Point_Stream, action: protocol.Point_Barrier, state: protocol.Point_State) -> bool {
	if state.version != protocol.POINT_BARRIER_VERSION || state.action != action || state.buttons > 7 ||
	   state.spent > 1 || (action == .Pause || action == .Resume) && state.spent != 1 ||
	   state.absolute > 1 || p.announced && state.absolute != u8(p.absolute) { return false }
	if action == .Start {
		if state.buttons != 0 || p.recovery.cue.state != .Checking { return false }
		p.announced, p.absolute = true,state.absolute == 1
		p.recovery.buttons, p.recovery.spent = 0,state.spent == 1
		notice(p,.Normal)
		return true
	}
	if !p.announced { return false }
	r := &p.recovery
	r.buttons = state.buttons
	if action == .Flush {
		if r.spent != (state.spent == 1) { return false }
		if r.cue.state == .Resume || r.cue.state == .Release {
			notice(p,.Release if state.buttons != 0 else .Resume)
		} else if r.cue.state == .Normal || r.cue.state == .Returning {
			notice(p,.Returning if state.buttons != 0 else .Normal)
		} else { return false }
	} else if action == .Pause {
		if r.cue.state != .Checking || r.spent { return false }
		r.spent = true
		notice(p,.Release if state.buttons != 0 else .Resume)
	} else if action == .Resume {
		if !r.confirmed || r.cue.state != .Resume || state.buttons != 0 { return false }
		notice(p,.Normal)
	} else { return false }
	return true
}

filter_recovery :: proc "contextless" (p: ^Point_Stream) {
	r := &p.recovery
	if r.cue.state != .Resume && r.cue.state != .Release && r.cue.state != .Returning { return }
	for i in 0..<p.count {
		protocol.note_button(&r.buttons,p.samples[(p.head+i)%len(p.samples)].change)
	}
	p.count, p.head = 0,0
	if r.buttons == 0 && r.cue.state == .Returning { notice(p,.Normal) }
	if r.buttons == 0 && r.cue.state == .Release { notice(p,.Resume) }
	if r.buttons != 0 && r.cue.state == .Resume { notice(p,.Release) }
}
