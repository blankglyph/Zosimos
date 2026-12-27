package compositor

import "os:gesture"
import "os:protocol"

// The controller never replays a recognized gesture. One accepted prefix
// has one recipient per edge and every cancellation has an ordered place.
// Reader epochs can change on every cooked read, independently of this hold.
Frame_Stream :: struct {
	input: Frame_Input,
	interval: u64,
	down: bool,
	// An abandoned resize or move whose Escape may still be on its way.
	// Lasts until the next button change, reset or loss of the window.
	lapsed: Adjust_Owner,
}

withdraw_frame :: proc "contextless" (s: ^Frame_Stream, g: ^Window_Geometry) {
	drop_frame_input(&s.input,g)
	s.down, s.lapsed = false,{}
	// Exhaustion disables new gestures for this controller lifetime.
	if s.interval != max(u64) { s.interval += 1 }
}

// An abandoned prefix cannot start a new drag. Only an Escape for the
// previous hold can survive, received already or in a later question.
// This gives up the hold at once and keeps only its identity.
lose_frame_turn :: proc "contextless" (s: ^Frame_Stream, q: ^Point_Question, g: ^Window_Geometry) {
	lapsed := lose_frame_prefix(s,q,g)
	withdraw_frame(s,g)
	s.lapsed = lapsed
}

// Apply the Escapes already received. Return the hold that a later one may
// still cancel, or nothing once its button changed. Call before giving up
// the hold, then store the result after withdraw_frame.
lose_frame_prefix :: proc "contextless" (s: ^Frame_Stream, q: ^Point_Question, g: ^Window_Geometry) -> Adjust_Owner {
	for i in 0..=min(int(q.count),len(q.samples)) {
		frame_boundary(s,q,i,g)
		if i >= int(q.count) || i == len(q.samples) { break }
		e := q.samples[i].change
		if e.kind == 1 && e.code == protocol.POINTER_LEFT && e.value == 0 { return {} }
	}
	a := &s.input.drag.adjust
	return {a.target,a.serial} if adjust_owns(a,g) else s.lapsed
}

frame_boundary :: proc "contextless" (s: ^Frame_Stream, q: ^Point_Question, i: int,
                                       g: ^Window_Geometry) {
	if q.escapes & (u32(1)<<uint(i)) != 0 {
		escape_frame_drag(&s.input.drag,s.input.drag.target,g)
		escape_lapsed(g,s.lapsed)
		s.lapsed = {}
	}
}

// The receipt names the exact prefix applied by the input owner. A stale,
// repeated or individually rejected press cannot start a new operation.
// Continue tracking motion and button-up outside the pressed frame.
frame_sample :: proc "contextless" (s: ^Frame_Stream, q: ^Point_Question, reply: ^Point_Answer, receipt: Point_Receipt,
                                    i: int) -> (gesture.Event, bool) {
	if s.interval == 0 { s.interval = 1 }
	if s.interval == max(u64) || receipt.ticket == 0 || receipt.ticket != q.ticket ||
	   reply.ticket != q.ticket || reply.count != q.count || i < 0 || i >= int(q.count) { return {},false }
	sample,r := q.samples[i],reply.results[i]
	e := gesture.Event{kind=.Move,generation=s.interval,time_ns=sample.time_ns,button=protocol.POINTER_LEFT,
	                   point={i64(r.pixel[0]),i64(r.pixel[1])}}
	if sample.change.kind == 1 {
		down := sample.change.value == 1
		if sample.change.code == protocol.POINTER_LEFT && s.lapsed != {} {
			// The recognized hold was abandoned, but until its release
			// a repeated down is still the same physical press.
			if !down { s.lapsed = {} }
			return {},false
		}
		if sample.change.code != protocol.POINTER_LEFT || down == s.down { return {},false }
		s.down = down
		e.kind = .Press if down else .Release
		if down && (receipt.frames & (u32(1)<<uint(i)) == 0 || !r.hit.frame || r.hit.window == 0) {
			return {},false
		}
	} else if sample.change.code >= 2 || !s.down {
		return {},false
	}
	return e,true
}
