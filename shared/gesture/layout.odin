package gesture

// One recipient's immutable hit data, independent of paint frequency.
// The caller owns any referenced storage. Use compact values or handles.
// Confirm only from trusted presentation status, never an incoming event.
Mapping :: struct { generation, layout: u64 }
Layout_History :: struct($T: typeid) {
	current: Mapping,
	previous: u64,
	now, before: T,
}

confirm_layout :: proc "contextless" (h: ^Layout_History($T), status: Mapping, data: T) -> bool {
	if status.generation == 0 || status.layout == 0 || status.generation < h.current.generation { return false }
	if status.generation == h.current.generation {
		if status.layout <= h.current.layout { return false }
		h.previous, h.before = h.current.layout, h.now
	} else {
		h.previous, h.before = 0, {}
	}
	h.current, h.now = status, data
	return true
}

// Resolve each sample against what was presented at admission. Stable item
// lifetimes (including text anchors) are local to the client. Check them
// against the live model, even when the layout has not changed. A missing
// snapshot cancels the gesture and double-click chain, never retargets it.
consume_mapped :: proc "contextless" (r: ^Recognizer, h: ^Layout_History($T), status: Mapping,
                                      layout: u64, sample: Event,
                                      hit: proc "contextless" (^T, Point) -> u64,
                                      live: proc "contextless" (^T, u64) -> bool,
                                      target: ^u64 = nil) -> Result {
	if target != nil { target^ = 0 }
	if status.generation == 0 || status.generation != r.generation || status.layout == 0 {
		return reconcile(r, 0, {})
	}
	if sample.generation != status.generation { return .None }
	data := &h.now
	if layout != h.current.layout { data = &h.before }
	valid := status == h.current && layout != 0 && (layout == h.current.layout || layout == h.previous)
	e := sample
	if valid {
		e.item = hit(data, e.point)
		valid = (e.item == 0 || live(&h.now, e.item)) &&
		        (r.held.item == 0 || live(&h.now, r.held.item))
	}
	if !valid {
		cancel := r.held.button != 0
		r.held, r.previous, r.dragging = {}, {}, false
		return .Cancel if cancel else .None
	}
	result := consume(r, e)
	if target != nil && result != .None && result != .Cancel { target^ = e.item }
	return result
}
