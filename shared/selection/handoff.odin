package selection

// Application-side continuation only. A grant or its validity never
// follows from this state. The client must still validate its candidate
// and accept the exact live offer before disposing of the prior draft.
Intent :: enum { None, Open, New, Close }
Stage :: enum { Idle, Review, Saving, Confirmed }
Handoff :: struct {
	intent: Intent,
	stage: Stage,
	serial: u64,
}

// Losing a pending decision is safe. Reconstructing it from equality of
// the current bytes and the saved bytes would let an edit and Undo revive it.
review :: proc "contextless" (intent: Intent, serial: u64) -> Handoff {
	if intent == .None || intent != .New && serial == 0 { return {} }
	return {intent,.Review,serial}
}

saving :: proc "contextless" (h: ^Handoff) {
	if h.stage == .Review { h.stage = .Saving }
}

confirm :: proc "contextless" (h: ^Handoff, saved: bool) {
	if h.stage != .Saving { return }
	if saved { h.stage = .Confirmed }
	else { h^ = {} }
}

pending :: proc "contextless" (h: Handoff, serial: u64) -> bool {
	return h.stage == .Confirmed && h.serial == serial && h.intent != .None
}
