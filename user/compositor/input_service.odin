package compositor

import "os:abi"
import "os:protocol"

// One keyboard stream, with a separate queue and status for each reader.
// While unfocused, keep using the last keymap to recognize shortcuts.
Input_Group :: struct {
	targets: []Input_Service,
	selected: int,
	desktop, scene: int,
}

prompt_active :: proc "contextless" (g: ^Input_Group, route: protocol.Prompt_Route) -> bool {
	if g.desktop <= 0 || g.scene <= 0 || route.version != protocol.FOCUS_VERSION ||
	   int(route.target) != g.selected+1 || route.generation == 0 { return false }
	s := &g.targets[g.selected]
	return s.focused && s.active && !s.paused && !s.lost && s.generation == route.generation
}

// Only the scene can select a route. Leave the old target inactive even
// if the device fails to establish a new generation.
select_input :: proc "contextless" (g: ^Input_Group, target: int, generation: u64, retry := false) -> bool {
	if target < 0 || target > len(g.targets) || retry && target == 0 { return false }
	old := &g.targets[g.selected]
	cancel_input(old)
	old.focused, old.action, old.retry = false, .None, .None
	if generation <= old.generation { return false }
	if target > 0 && target-1 != g.selected {
		old.reactivate = false
		g.selected = target-1
		g.targets[g.selected].keys.caps = old.keys.caps
	}
	next := &g.targets[g.selected]
	if !bind_input(next, generation, target != 0) { return false }
	if retry {
		next.active = false
		next.retry = .Retry_First if target == 1 else .Retry_Second
		return true
	}
	// A replacement reader in a background terminal has not received a
	// deliberate reactivation. Signal its interruption on first selection.
	if target != 0 && next.lost && !next.paused { next.action = .Input_Lost }
	return true
}

// Match the complete kernel-checked method before decoding the payload.
input_method :: proc "contextless" (g: ^Input_Group, op: u64) -> (^Input_Service, u64) {
	for &s, i in g.targets {
		if i == CLIENT_INDEX { break }
		route := protocol.input_route(i)
		switch op {
		case route.read:   return &s, protocol.INPUT_READ
		case route.status: return &s, protocol.INPUT_STATUS
		case route.target: return &s, protocol.INPUT_TARGET
		}
	}
	return nil, 0
}

REPEAT_DELAY_NS :: 450_000_000
REPEAT_PERIOD_NS :: 40_000_000

// This gesture belongs to the desktop, never to either reader's keymap.
// A fresh ] press while switching can supersede a slow presentation.
Focus_Cycle :: struct {
	left, right, bracket, alt, alt_gr: bool,
	pending: int,
}

cycle_key :: proc "contextless" (c: ^Focus_Cycle, key: protocol.Key) {
	if !(c.left || c.right) || key.value > 1 { return }
	down := key.value == 1
	switch key.code {
	case 29: c.left = down
	case 97: c.right = down
	case 56: c.alt = down
	case 100: c.alt_gr = down
	case 27:
		if down && !c.bracket && !c.alt && !c.alt_gr && c.pending < protocol.KEY_RING {
			c.pending += 1
		}
		c.bracket = down
	}
}

Input_Service :: struct {
	reader: ^Reader,
	keys: Keymap,
	cycle: Focus_Cycle,
	adjust: Window_Keys,
	close_id: Window_Id,
	peer_only: bool,
	switch_keys: Switch_Keys,
	switch_other: bool,
	slot: int,
	tasks: Task_List,
	closing: [FLOATING_LIMIT]Window_Id,
	gesture: Window_Switch,
	generation: u64,
	suspended: u64, // Only the active interval interrupted by this choice.
	focused, paused, active, lost, changed, reactivate, cancel: bool,
	action, retry: protocol.Shortcut,
	fresh: u8,
	bytes: [64]u8,
	head, count: int,
	repeating: u16,
	staged: u8, // Client keys still awaiting pickup in this generation.
	staged_click: bool,
	detailed: bool, // Only for the current application focus, never a panel.
	modifiers: [64]u8,
	taken, first_key_ns: u64,
	due: int,
}

// A tap can arrive during an active interval or before the scene grants
// the next one. Suspend that grant exactly once. Only the desktop gesture
// survives cancellation of the reader's input, including later taps.
suspend_cycle :: proc "contextless" (s: ^Input_Service) {
	if !s.active || s.cycle.pending == 0 { return }
	cycle := s.cycle
	suspend_choice(s)
	s.cycle = cycle
}

// Only an uninterrupted scene can continue a Ctrl+] gesture. Reconcile
// releases and further taps at the exact reset boundary. Never translate
// the old batch as text or apply a shortcut to the incoming application.
finish_focus_reset :: proc "contextless" (g: ^Input_Group, target: int, generation: u64,
                                         retry: bool, m: ^abi.Message) -> bool {
	old := &g.targets[g.selected]
	cycle := old.cycle
	if m.length != 0 {
		batch: protocol.Key_Batch
		n := protocol.decode_keys(m, true, &batch)
		if n == 0 || batch.generation != old.generation { return false }
		for key in batch.keys[:n] { cycle_key(&cycle, key) }
	}
	if !select_input(g, target, generation, retry) { return false }
	next := &g.targets[g.selected]
	if next.action != .Input_Lost {
		next.cycle = cycle
		suspend_cycle(next)
	}
	return true
}

next_shortcut :: proc "contextless" (s: ^Input_Service, targets: []Input_Service = nil) -> protocol.Shortcut {
	if s.action != .None {
		action := s.action
		s.action = .None
		if action == .Close_Task {
			withhold_task(s,s.close_id)
			for &other in targets {
				if &other != s { withhold_task(&other,s.close_id) }
			}
		}
		return action
	}
	if s.cycle.pending == 0 { return .None }
	s.cycle.pending -= 1
	return .Toggle_Focus
}

// The single service loop observes and acknowledges the same snapshot.
// No later acknowledgement from the client can erase a newer change.
observe_input :: proc "contextless" (s: ^Input_Service) -> protocol.Input_Status {
	status := protocol.Input_Status{s.generation, u32(s.active), u32(s.lost), u32(s.cancel)}
	s.changed, s.cancel = false, false
	return status
}

drop_text :: proc "contextless" (s: ^Input_Service) {
	if s.reader != nil {
		s.reader.pending, s.reader.copied = 0,0
		s.reader.wait, s.reader.selection_typing = {},false
		cancel_events(&s.reader.box,.Keys)
		clear_reader_pointer(s)
	}
	reset_window_keys(s)
	s.keys.held = {}
	s.cycle = {}
	s.switch_keys, s.switch_other, s.gesture = {},false,{}
	s.head, s.count, s.repeating, s.due = 0, 0, 0, 0
	s.staged,s.staged_click = 0,false
	s.taken,s.first_key_ns = 0,0
}

// Walk only a bounded, validated snapshot. Examine releases as well so
// the next tap of the same key is distinct. Never apply discarded input.
interrupted_typing :: proc "contextless" (layout: ^Keymap, generation: u64, m: ^abi.Message, snapshot: bool, detailed := false) -> bool {
	batch: protocol.Key_Batch
	n := protocol.decode_keys(m,snapshot,&batch)
	if n == 0 || batch.generation != generation { return true }
	for key in batch.keys[:n] {
		if key.value == 2 { continue }
		fresh := key.value == 1 && key.code < len(layout.held) && !layout.held[key.code]
		ch := translate(layout,key)
		if ch != 0 || detailed && fresh && window_symbol(layout,key.code,ch) != 0 { return true }
	}
	return false
}

// The same reader is continuing. Preserve cancellation, pending desktop
// actions, focus and loss state. Only typing belongs to the old interval.
refresh_target :: proc "contextless" (s: ^Input_Service, generation: u64) -> bool {
	if !s.active || generation <= s.generation { return false }
	drop_text(s)
	s.generation, s.changed = generation, true
	return true
}

cancel_input :: proc "contextless" (s: ^Input_Service) {
	drop_text(s)
	s.suspended = 0
	s.active, s.changed, s.cancel = false, true, false
}

bind_input :: proc "contextless" (s: ^Input_Service, generation: u64, active: bool) -> bool {
	cancel_input(s)
	if generation <= s.generation { return false }
	s.generation = generation
	s.focused = active
	s.action = .None
	if active && s.reactivate && !s.paused { s.lost = false }
	s.reactivate = false
	s.active = s.focused && !s.paused && !s.lost
	return true
}

// Only the scene can change focus. A foreground handoff invalidates the
// old stream independently, even when focus and the next reader coincide.
pause_target :: proc "contextless" (s: ^Input_Service) {
	cancel_input(s)
	s.paused, s.reactivate = true, false
	s.action = .None
}

start_target :: proc "contextless" (s: ^Input_Service, generation: u64, recover: bool) -> bool {
	pause_target(s)
	if generation <= s.generation { return false }
	s.generation = generation
	s.paused = false
	s.lost = s.lost || recover
	if s.lost { s.action = .Input_Lost }
	s.active = s.focused && !s.lost
	return true
}

current_client_input :: proc "contextless" (s: ^Input_Service, generation: u64) -> bool {
	return generation != 0 && generation == s.generation && s.active && s.focused && !s.lost && !s.paused
}

// Only the input owner can settle the exact ordered prefix. A later
// activation (even of the same window) cannot authorize an old copy.
claim_client_input :: proc "contextless" (s: ^Input_Service, generation: u64, count: u8, click: bool) -> bool {
	if count == 0 && !click || !current_client_input(s,generation) ||
	   count != s.staged || click != s.staged_click { return false }
	s.staged,s.staged_click = 0,false
	return true
}

// The scene advertises its actual free suffix. Retain an equal debit
// here until the same generation's pickup, including the last key.
stage_client_keys :: proc "contextless" (s: ^Input_Service, dst: []u8, mods: []u8 = nil) -> int {
	if !s.active || !s.focused || s.lost || s.paused { return 0 }
	n := min(len(dst),len(s.bytes)-int(s.staged),s.count)
	for i in 0..<n {
		if len(mods) > i { mods[i] = s.modifiers[s.head] }
		dst[i] = u8(read_input(s,s.generation))
	}
	s.taken += u64(n)
	s.staged += u8(n)
	return n
}

queue_input :: proc "contextless" (s: ^Input_Service, key: u8, repeat: bool, now := 0) {
	// Leave headroom for physical taps. A lost intentional action cancels
	// pending Enter as well as repeats and requires deliberate refocus.
	if repeat && s.count+int(s.staged) >= len(s.bytes)/2 { return }
	if s.count == len(s.bytes) {
		cancel_input(s)
		s.lost = true
		s.action = .Input_Lost
		return
	}
	at := (s.head+s.count)%len(s.bytes)
	// A repeat is continuation of an earlier press. It cannot authorize
	// an action on a newly displayed image. Still deliver ordinary text.
	if s.count == 0 { s.first_key_ns = u64(now) }
	if repeat { s.first_key_ns = 0 }
	if s.detailed { s.modifiers[at] = key_modifiers(&s.keys) }
	s.bytes[at] = key
	s.count += 1
}

read_input :: proc "contextless" (s: ^Input_Service, generation: u64) -> int {
	if !s.active || generation != s.generation { return abi.DENIED }
	if s.count == 0 { return abi.WOULD_BLOCK }
	key := s.bytes[s.head]
	s.head = (s.head+1)%len(s.bytes)
	s.count -= 1
	return int(key)
}

// Validate the complete reply before applying even its first key. The
// generation belongs to the driver snapshot, including any prefetched key.
input_reports :: proc "contextless" (s: ^Input_Service, m: ^abi.Message, expired: bool, now: int,
                                     recovery: ^Point_Recovery = nil, current: ^bool = nil,
                                     stream: ^Point_Stream = nil) -> bool {
	batch: protocol.Key_Batch
	n := protocol.decode_keys(m, expired, &batch)
	if n == 0 { return false }
	// Validate the interval before any protected key or snapshot side
	// effect. A well-formed late batch is consumed without acting on it.
	if current != nil { current^ = batch.generation == s.generation }
	if batch.generation != s.generation { return true }
	if recovery != nil { check_key_interval(recovery,s.generation) }
	for key in batch.keys[:n] {
		if recovery != nil && key.code == 87 {
			confirm_key(recovery,key)
			continue
		}
		input_key(s, {batch.generation, key}, now, stream)
	}
	return true
}

// The routing fixture has exactly two fixed clients for its entire input
// interval. Both directions reach the same peer, so the existing desktop
// action can carry the final result without reporting intermediate steps.
// A changing population requires ordered steps and lifetime revalidation.
routing_switch_key :: proc "contextless" (s: ^Input_Service, event: protocol.Key) -> bool {
	if !s.active || s.action != .None { return false }
	action := switch_chord(&s.switch_keys,&s.keys,event)
	if action == .Pass { return false }
	// Track physical releases even when cancelling. No gesture byte or
	// repeat from the original reader may escape to the next interval.
	translate(&s.keys,event)
	s.due, s.repeating = 0,0
	switch action {
	case .Forward,.Backward: s.switch_other = !s.switch_other
	case .Cancel: s.switch_other = false
	case .Commit:
		if s.switch_other {
			cancel_input(s)
			s.action = .Toggle_Focus
		}
	case .Pass,.Consume:
	}
	return true
}

input_key :: proc "contextless" (s: ^Input_Service, report: protocol.Key_Report, now: int,
                                 stream: ^Point_Stream = nil) {
	event := report.key
	if report.generation != s.generation || event.value > 1 { return }
	if s.cycle.left || s.cycle.right {
		cycle_key(&s.cycle, event)
		suspend_cycle(s)
		return
	}
	if s.cycle.pending > 0 { return }
	when #config(INPUT_ROUTING_TEST, false) {
		if routing_switch_key(s,event) { return }
	}
	when abi.OFFLINE_KIT {
		if stream != nil && (s.tasks.ids != {} || s.switch_keys.held) && task_chord(s,stream,event) { return }
	}
	page := s.reader != nil && (event.code == 104 || event.code == 109) &&
	        event.value == 1 && !s.keys.held[event.code] && (s.keys.held[42] || s.keys.held[54]) &&
	        !s.keys.held[29] && !s.keys.held[97] && !s.keys.held[56] && !s.keys.held[100]
	fresh := event.value == 1 && event.code < len(s.keys.held) && !s.keys.held[event.code]
	key := translate(&s.keys, event)
	if event.value == 0 && s.repeating == event.code { s.due, s.repeating = 0, 0 }
	if stream != nil && window_key(s,event,fresh,now,stream) { return }
	when abi.OFFLINE_KIT {
		if fresh && event.code >= 61 && event.code <= 63 && s.action == .None {
			// A fixed terminal has no task strip or application panel.
			// Its trusted notice never transfers or interrupts the reader.
			if s.tasks.ids != {} || s.reader == nil { cancel_input(s) }
			s.action = .Applications if event.code == 63 else (.Choose_File if event.code == 62 else .Revoke_File)
			return
		}
	}
	if fresh && s.detailed { key = window_symbol(&s.keys,event.code,key) }
	if page && s.action == .None && s.active {
		s.repeating, s.due = 0, 0
		reader_key(s,SCROLL_BACK if event.code == 104 else SCROLL_FORWARD,false,now)
		return
	}
	if key == protocol.KEY_ESCAPE && stream != nil && stream.primary {
		press := undecided_press(stream)
		if press != 0 || stream.frame_down || s.detailed && stream.buttons[0] {
			// Cancellation remains available during a selection handoff and
			// for a new reader. It changes nothing if the press is refused.
			stream.escape_tail = true
			s.repeating, s.due = 0,0
			if s.reader != nil {
				// An unresolved press may also have held typing for the reader.
				if s.reader.wait.press != 0 { cancel_reader_pointer(s) }
				else if press != 0 && s.action == .None { wait_escape(s,press,now) }
			}
			return
		}
	}
	if key == 0 || s.action != .None { return }
	if key == protocol.KEY_ESCAPE && s.reader != nil {
		held := s.reader.box.held || s.reader.wait.press != 0
		cancel_reader_pointer(s)
		if held {
			s.repeating, s.due = 0,0
			return
		}
	}
	// The desktop arms a numbered shortcut only after its loss panel
	// is visible. Never deliver these private codes as application bytes.
	if key == 0xf1 || key == 0xf2 {
		if s.fresh & (1<<uint(key-0xf1)) == 0 { return }
		cancel_input(s)
		s.action = .Fresh_First if key == 0xf1 else .Fresh_Second
		return
	}
	when abi.OFFLINE_KIT {
		// The confirmed application is not a terminal reader. An
		// unavailable view command must not suspend that input interval.
		if s.slot == CLIENT_INDEX && (key == 0x14 ||
		   key == 0x0e && s.tasks.ids[0] != 0 && s.tasks.ids[1] != 0) { return }
	}
	// Keep navigation available even after a shell exhausts its retries.
	if key == 0x1d || key == 0x14 || key == 0x0e || key == 0x17 {
		left, right := s.keys.held[29], s.keys.held[97]
		if key == 0x1d { suspend_choice(s) }
		else { cancel_input(s) }
		s.reactivate = s.lost && key == 0x1d
		switch key {
		case 0x1d:
			s.action,s.peer_only = .Toggle_Focus,false
			s.cycle = {left=left, right=right, bracket=true}
		case 0x14: s.action = .Replace_View
		case 0x0e: s.action = .Open_Terminal
		case 0x17: s.action,s.close_id = .Close_Window,0
		}
		return
	}
	// A stopped shell has no reader. The scene installed this one-shot
	// action after drawing its own header and resetting the device.
	if s.retry != .None {
		if s.focused && key == protocol.KEY_CTRL_R {
			s.action, s.retry = s.retry, .None
			cancel_input(s)
		}
		return
	}
	// The foreground command may never read. Keep Ctrl+C available
	// even when the terminal and keyboard byte queues are full.
	if key == 0x03 {
		if !s.focused || s.lost { return }
		s.cancel, s.changed = true, true
		s.repeating, s.due = 0, 0
		return
	}
	if s.paused || !s.active { return }
	if s.reader != nil { reader_key(s,u16(key),false,now) }
	else { queue_input(s, key, false,now) }
	// Only the latest repeatable press owns the timer. Control chords,
	// Enter and Tab act once per press.
	s.repeating, s.due = 0, 0
	if s.active && !s.keys.held[29] && !s.keys.held[97] && key != 13 && key != protocol.KEY_TAB && now <= max(int)-REPEAT_DELAY_NS {
		s.repeating, s.due = event.code, now+REPEAT_DELAY_NS
	}
}

repeat_input :: proc "contextless" (s: ^Input_Service, now: int) {
	if !s.active && s.adjust.mode == .None || s.due == 0 || now < s.due { return }
	// Keep the original cadence, skipping missed intervals after a stall.
	delta := REPEAT_PERIOD_NS - (now-s.due)%REPEAT_PERIOD_NS
	s.due = now+delta if now <= max(int)-delta else 0
	if s.adjust.mode != .None {
		cmd := window_direction(s.repeating,s.keys.held[42] || s.keys.held[54])
		if cmd != .None { queue_window(s,cmd) }
		return
	}
	key := translate(&s.keys, {s.repeating, 2})
	if s.detailed && key_modifiers(&s.keys) & protocol.KEY_CONTROL == 0 {
		key = window_symbol(&s.keys,s.repeating,key)
	}
	if key != 0 {
		if s.reader != nil { reader_key(s,u16(key),true,now) }
		else { queue_input(s, key, true,now) }
	}
}
