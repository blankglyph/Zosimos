package compositor

import "os:abi"

// Diagnostic surface numbers are one-based, local to this scene and
// assigned by the compositor. Zero means no target. Only the trusted
// caller decides which actions should actually change focus.
hit_test :: proc "contextless" (surfaces: []Surface, x, y: u32) -> int {
	#reverse for s, i in surfaces {
		r := s.area
		if s.visible && x >= r.x && y >= r.y && x-r.x < r.width && y-r.y < r.height {
			return i+1
		}
	}
	return 0
}

// Synthetic key identifiers for the diagnostic. Text and physical keyboard
// formats are deliberately outside the focus mechanism.
Key_Event :: struct {
	kind: enum u8 { Press, Repeat, Release, Cancel },
	key: u8,
}

Keyboard :: struct {
	target: int,
	revision: u64,
	held: [256]bool,
	cancel: [len(Layout{}.windows)]bool,
	events: [16]Key_Event,
	first, count: int,
}

// Scene requests run serially with display submission. A new selection,
// layout or paint binding invalidates even a half-painted focus frame.
// Ordinary in-progress writes on moving windows can still finish.
cancel_selection :: proc "contextless" (frames: []Copy_Frame) {
	for &frame in frames { cancel_activation(&frame) }
}

cancel_activation :: proc "contextless" (frame: ^Copy_Frame) {
	frame.focus_request = 0
	if frame.activation == 0 { return }
	// An accepted frame must still drain. Withdraw only its right
	// to activate input if display completion is outstanding.
	if frame.phase == .Presenting { frame.activation = 0 }
	else { cancel_frame(frame, frame.sequence) }
}

// Queued intent and an already submitted cue have different lifetimes.
// Only the latter names the exact retained image in this output switch.
Retained_Cue :: struct { selection, image: u64 }

confirm_retained :: proc "contextless" (cue: Retained_Cue, k: ^Keyboard, f: ^Copy_Frame, visible: bool) -> bool {
	if !visible || k.target != 0 || cue.selection == 0 || k.revision != cue.selection ||
	   f.focus_request != cue.selection || cue.image == 0 || f.published != cue.image { return false }
	f.focus_request = 0
	return true
}

prepare_selection :: proc "contextless" (k: ^Keyboard, frames: []Copy_Frame, target: int) -> int {
	if k.target != 0 { return abi.BUSY }
	if target <= 0 || target > len(frames) || k.revision >= u64(max(int)) { return abi.INVALID }
	cancel_selection(frames)
	k.revision += 1
	frames[target-1].focus_request = k.revision
	return int(k.revision)
}

change_focus :: proc "contextless" (k: ^Keyboard, surfaces: []Surface, target: int) -> bool {
	if target < 0 || target > min(len(surfaces), len(k.cancel)) ||
	   (target != 0 && !surfaces[target-1].visible) { return false }
	if target == k.target { return true }
	if k.target != 0 { k.cancel[k.target-1] = true }
	// Discard undelivered input and stop repeat. Even an A -> B -> A
	// switch must reject delayed events from the first focus interval.
	k.held = {}
	k.first, k.count = 0, 0
	k.target = 0
	if k.revision == max(u64) { return false }
	k.revision += 1
	k.target = target
	return true
}

enqueue_key :: proc "contextless" (k: ^Keyboard, revision: u64, event: Key_Event) -> int {
	if k.target == 0 || revision != k.revision { return abi.DENIED }
	if event.key == 0 || event.kind > .Release { return abi.INVALID }
	down := k.held[event.key]
	if (event.kind == .Press) == down { return abi.INVALID }
	if k.count == len(k.events) { return abi.WOULD_BLOCK }
	k.held[event.key] = event.kind != .Release
	k.events[(k.first+k.count)%len(k.events)] = event
	k.count += 1
	return 0
}

input_ready :: proc "contextless" (k: ^Keyboard, target: int) -> bool {
	return target > 0 && target <= len(k.cancel) &&
	       (k.cancel[target-1] || (target == k.target && k.count > 0))
}

take_key :: proc "contextless" (k: ^Keyboard, target: int) -> (Key_Event, int) {
	if !input_ready(k, target) { return {}, abi.WOULD_BLOCK }
	if k.cancel[target-1] {
		k.cancel[target-1] = false
		return {kind=.Cancel}, 0
	}
	event := k.events[k.first]
	k.first = (k.first+1)%len(k.events)
	k.count -= 1
	return event, 0
}
