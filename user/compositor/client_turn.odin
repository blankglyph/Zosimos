package compositor

import "os:protocol"

// Local trusted state only. The writer release belongs to Frame_Lease.
// The display owns a different, later receipt. A lost switch reply is
// never treated as proof of failure.
Client_Offer :: struct {
	window: Window_Binding,
	epoch, proposal: u64,
	size: protocol.Extent,
}
Client_Turn :: struct {
	confirmed, wanted, pending: Client_Offer,
	frame: protocol.Frame_Id,
	output: protocol.Frame_Id,
	revision, last_revision: u64,
	withdrawn, correction: bool,
}

request_size :: proc "contextless" (s: ^Client_Turn, next: Client_Offer) -> bool {
	if next.window != s.confirmed.window || next.window.owner != .Application ||
	   next.window.authority <= 0 || next.window.id == 0 || next.epoch == 0 ||
	   next.epoch != s.confirmed.epoch || next.proposal <= max(s.wanted.proposal,s.confirmed.proposal) ||
	   !protocol.client_size(next.size) { return false }
	s.wanted = next
	if s.pending != {} { s.withdrawn = true }
	return true
}

// Call after validating the full image, the exact grant and writable
// scene storage. No other turn may overwrite that slot before settlement.
take_submission :: proc "contextless" (s: ^Client_Turn, offer: Client_Offer, revision: u64,
                                        lease: ^protocol.Frame_Lease, frame: protocol.Frame_Id, grant: int) -> bool {
	if offer != s.wanted || offer == {} || s.pending != {} || s.correction ||
	   revision <= s.last_revision || frame.generation != offer.epoch { return false }
	readers := [1]int{grant}
	if !protocol.accept_frame(lease,frame,readers[:]) { return false }
	s.pending,s.frame,s.revision,s.last_revision = offer,frame,revision,revision
	return true
}

arm_submission :: proc "contextless" (s: ^Client_Turn, frame, output: protocol.Frame_Id, renderer := u64(0)) -> bool {
	if s.pending == {} || renderer == 0 && s.withdrawn || frame != s.frame || s.output != {} ||
	   output.generation != (renderer if renderer != 0 else s.pending.epoch) || output.sequence == 0 || output.allocation == 0 ||
	   output.allocation == frame.allocation { return false }
	s.output = output
	return true
}

// Only after the exact copy has ended and the switch outcome is known.
// A withdrawn image that reached the screen needs a corrective redraw
// from the prior body before it is safe to resume targeting.
settle_submission :: proc "contextless" (s: ^Client_Turn, frame, output: protocol.Frame_Id,
                                          shown: bool, writer: ^protocol.Frame_Lease) -> bool {
	if s.pending == {} || frame != s.frame || output != s.output || shown && output == {} ||
	   writer.id.allocation != frame.allocation || writer.id.sequence < frame.sequence ||
	   writer.id == frame && writer.phase != .Released && writer.phase != .Free { return false }
	if shown {
		if s.withdrawn { s.correction = true }
		else { s.confirmed = s.pending }
	}
	s.pending,s.frame,s.output,s.revision,s.withdrawn = {},{},{},0,false
	return true
}

// The caller has rebuilt the scene from retained content and staged it
// under an output of its own. No client frame or offer takes part, so a
// stalled producer cannot delay this and a newer renderer may draw it.
arm_correction :: proc "contextless" (s: ^Client_Turn, output: protocol.Frame_Id, renderer := u64(0)) -> bool {
	if !s.correction || s.output != {} ||
	   (output.generation != renderer if renderer != 0 else output.generation < s.confirmed.epoch) ||
	   output.sequence == 0 || output.allocation == 0 { return false }
	s.output = output
	return true
}

// Only this attempt can end the correction, and only by being shown. A
// refusal leaves it required. Never report a lost reply as either.
settle_correction :: proc "contextless" (s: ^Client_Turn, output: protocol.Frame_Id, shown: bool) -> bool {
	if !s.correction || output == {} || output != s.output { return false }
	s.output = {}
	if shown { s.correction = false }
	return true
}
