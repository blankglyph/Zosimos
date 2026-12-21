// Local control behavior for one recipient and one button stream. This
// library has no input authority. Games can consume authorized edges directly.
package gesture

Point :: [2]i64

Settings :: struct {
	drag_distance, double_distance: u32,
	double_ns: u64,
}

Event :: struct {
	kind: enum { Press, Move, Release },
	generation, time_ns: u64,
	point: Point,
	button: u16,
	item: u64, // Local item lifetime. Zero means outside any control.
}

Result :: enum { None, Press, Release, Click, Double_Click, Drag_Start, Drag, Drag_End, Cancel }

Recognizer :: struct {
	generation, last_ns: u64,
	settings: Settings,
	held, previous: Event,
	dragging: bool,
}

// Call on independent status changes and before resuming buffered work.
// Only a live status can bind a generation. Events cannot reactivate it.
reconcile :: proc "contextless" (r: ^Recognizer, generation: u64, settings: Settings) -> Result {
	if generation == r.generation && settings == r.settings { return .None }
	cancel := r.held.button != 0
	r^ = {generation=generation, settings=settings}
	return .Cancel if cancel else .None
}

// Axis-aligned tolerance. Unsigned differences also cover opposite signed
// extremes. The service can preserve the first crossing before coalescing.
within :: proc "contextless" (a, b: Point, distance: u32) -> bool {
	for v, i in a {
		if u64(max(v,b[i])) - u64(min(v,b[i])) > u64(distance) { return false }
	}
	return true
}

consume :: proc "contextless" (r: ^Recognizer, e: Event) -> Result {
	if e.generation == 0 || e.generation != r.generation { return .None }
	if e.kind < .Press || e.kind > .Release || e.time_ns < r.last_ns || e.button == 0 ||
	   (r.held.button != 0 && (e.kind == .Press || r.held.button != e.button)) {
		// Contradictory edges cannot complete the old action.
		return reconcile(r, 0, {})
	}
	r.last_ns = e.time_ns
	if e.item != r.previous.item { r.previous = {} }
	if e.kind == .Press {
		r.held = e
		return .Press
	}
	if r.held.button == 0 { return .None }
	press := r.held
	// A drag remains a drag even after returning to the press point.
	crossed := !within(press.point, e.point, r.settings.drag_distance)
	if e.kind == .Move {
		if r.dragging { return .Drag }
		if !crossed { return .None }
		r.dragging = true
		r.previous = {}
		return .Drag_Start
	}

	r.held = {}
	previous := r.previous
	r.previous = {}
	if r.dragging {
		r.dragging = false
		return .Drag_End
	}
	// A release outside the original control or first seen beyond the
	// drag tolerance ends the hold without clicking or inventing a drop.
	if crossed || press.item == 0 || press.item != e.item { return .Release }
	if previous.button == press.button && previous.item == press.item &&
	   r.settings.double_ns != 0 && press.time_ns-previous.time_ns <= r.settings.double_ns &&
	   within(press.point, previous.point, r.settings.double_distance) {
		return .Double_Click
	}
	r.previous = press
	return .Click
}
