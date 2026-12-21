package compositor

import "os:abi"
import "os:protocol"

// A private, bounded copy path. The surface endpoint scopes the sequence
// number. A replacement compositor always supplies a new endpoint.
Copy_Frame :: struct {
	pending: Surface,
	sequence, published: u64,
	// Only the hit-tested paint grant can claim this request. Once
	// claimed it belongs to the single write in progress.
	focus_request, activation: u64,
	damage: Damage,
	caret: Grid_Caret,
	phase: enum { Free, Writing, Presenting },
}

acquire :: proc "contextless" (frame: ^Copy_Frame, front: ^Surface = nil, base: u64 = 0, focus: u64 = 0) -> (u64, int) {
	if frame.phase != .Free { return 0, abi.BUSY }
	if focus != 0 && focus != frame.focus_request { return 0, abi.DENIED }
	if frame.sequence == max(u64) { return 0, abi.INVALID }
	// Zero requests a full replacement. A partial writer must name
	// the exact display-acknowledged frame of this surface grant.
	if base != 0 {
		if base != frame.published || front == nil || !front.visible ||
		   front.area != frame.pending.area || len(front.pixels) != len(frame.pending.pixels) {
			return 0, abi.INVALID
		}
		repair_staging(frame, front)
	} else {
		frame.pending.visible = false
	}
	frame.damage.count = 0
	if focus != 0 {
		frame.focus_request = 0
		frame.activation = focus
	}
	frame.sequence += 1
	frame.phase = .Writing
	return frame.sequence, 0
}

write_region :: proc "contextless" (frame: ^Copy_Frame, sequence: u64, r: protocol.Rect, colors: []protocol.RGB) -> bool {
	if frame.phase != .Writing || sequence != frame.sequence || !paint(&frame.pending, r, colors) { return false }
	record_damage(&frame.damage, frame.pending.area, r)
	return true
}

cancel_frame :: proc "contextless" (frame: ^Copy_Frame, sequence: u64) -> bool {
	if frame.phase != .Writing || sequence != frame.sequence { return false }
	frame.activation = 0
	frame.phase = .Free
	return true
}

// Publish only the completed image. The front remains private to the
// compositor. Its previous backing becomes the next staging allocation.
present_frame :: proc "contextless" (output: ^Frame_Output, frame: ^Copy_Frame, sequence: u64, front: ^Surface, metadata := false) -> int {
	if frame.phase != .Writing || sequence != frame.sequence ||
	   (!metadata && frame.damage.count == 0) || !frame.pending.visible || frame.pending.area != front.area { return abi.INVALID }
	// Backpressure precedes the swap. The presenter can still cancel
	// or update its own staging image while a sibling is in flight.
	if output.frame != nil { return abi.BUSY }
	output^ = {frame, sequence}
	front^, frame.pending = frame.pending, front^
	frame.phase = .Presenting
	return 0
}

// All display copies succeeded. The front is still retained for repair
// and exposure. Return the selection only once, on this acknowledgement.
acknowledge_display :: proc "contextless" (output: ^Frame_Output, frame: ^Copy_Frame, sequence: u64) -> (u64, bool) {
	if output.frame != frame || output.sequence != sequence ||
	   frame.phase != .Presenting || sequence != frame.sequence { return 0, false }
	output^ = {}
	selection := frame.activation
	frame.activation = 0
	frame.published = sequence
	frame.phase = .Free
	return selection, true
}

// The scene serializes this with Present and revokes the paint method
// first. Keep the sequence monotonic even when reusing the same slot.
retire_surface :: proc "contextless" (front: ^Surface, frame: ^Copy_Frame) -> bool {
	if frame.phase == .Presenting { return false }
	for &pixel in front.pixels { pixel = {} }
	for &pixel in frame.pending.pixels { pixel = {} }
	front^ = {}
	frame^ = Copy_Frame{sequence=frame.sequence}
	return true
}
