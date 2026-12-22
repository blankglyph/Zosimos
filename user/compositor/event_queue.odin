package compositor

import "os:gesture"

// Private input-service storage. One clock per device group, one inbox per
// authorized reader. These are diagnostic capacities, not wire formats.
EVENT_CAPACITY :: 32
EDGE_RESERVE :: 8
Event_Order :: struct { last: u64 }
Event_Source :: enum { Keys, Pointer }
Event_Kind :: enum { Key_Down, Key_Up, Repeat, Button_Down, Button_Up, Absolute, Relative, Wheel }
Input_Event :: struct {
	kind: Event_Kind,
	code, modifiers: u16,
	generation, mapping, time_ns, sequence: u64,
	point: gesture.Point, // Signed local position, or deltas for Relative and Wheel.
	// Set only after resolving hit regions, acceleration and path requirements.
	combine: bool,
}

Event_Queue :: struct {
	generation: u64,
	active: bool,
	head, count: int,
	events: [EVENT_CAPACITY]Input_Event,
}

Event_Inbox :: struct {
	queues: [Event_Source]Event_Queue,
	mapping: u64, // Confirmed pointer layout within this generation.
	// A route using keyboard modifiers depends on that keyboard binding.
	uses_keys: bool,
	held, crossed: bool,
	origin, previous: gesture.Point,
	have_point: bool,
	drag_distance: u32,
	direction: [2]i8,
}

event_source :: proc "contextless" (kind: Event_Kind) -> Event_Source {
	return .Keys if kind == .Key_Down || kind == .Key_Up || kind == .Repeat else .Pointer
}

// Invalidate already copied batches too. The last generation remains a
// high-water mark. Only explicit reauthorization can start a fresh stream.
cancel_events :: proc "contextless" (box: ^Event_Inbox, source: Event_Source) {
	if source == .Keys {
		keys := &box.queues[.Keys]
		keys.active, keys.head, keys.count = false, 0, 0
		if !box.uses_keys { return }
	}
	p := &box.queues[.Pointer]
	p.active, p.head, p.count = false, 0, 0
	box.held, box.crossed, box.uses_keys, box.have_point = false, false, false, false
	box.direction = {}
	box.mapping = 0
}

bind_events :: proc "contextless" (box: ^Event_Inbox, source: Event_Source, generation: u64, uses_keys := false, mapping: u64 = 0) -> bool {
	if source == .Pointer && mapping == 0 { return false }
	q := &box.queues[source]
	if generation <= q.generation || uses_keys && (source != .Pointer || !box.queues[.Keys].active) { return false }
	cancel_events(box, source)
	q.generation, q.active = generation, true
	if source == .Pointer { box.uses_keys, box.mapping = uses_keys, mapping }
	return true
}

// Recheck this status at dispatch. Only the client library with retained
// hit data can interpret an older absolute sample from the same grant.
pointer_status :: proc "contextless" (box: ^Event_Inbox) -> gesture.Mapping {
	q := &box.queues[.Pointer]
	if !q.active { return {} }
	return {q.generation, box.mapping}
}

event_current :: proc "contextless" (box: ^Event_Inbox, event: Input_Event) -> bool {
	q := &box.queues[event_source(event.kind)]
	return q.active && q.generation == event.generation &&
	       (event_source(event.kind) == .Keys || event.mapping == box.mapping)
}

// Never cross another admitted event, including a transition on a different
// stream. Keep turns, first drag crossings and opt-out samples observable.
merge_motion :: proc "contextless" (box: ^Event_Inbox, last: ^Input_Event, next: Input_Event) -> bool {
	if !next.combine || !last.combine || next.sequence-last.sequence != 1 ||
	   last.kind != next.kind || last.mapping != next.mapping || last.code != next.code ||
	   last.modifiers != next.modifiers || last.generation != next.generation { return false }
	merged := next
	direction := box.direction
	for v, i in next.point {
		old := last.point[i]
		if next.kind == .Relative {
			if old > 0 && v < 0 || old < 0 && v > 0 ||
			   v > 0 && old > max(i64)-v || v < 0 && old < min(i64)-v { return false }
			merged.point[i] = old+v
		} else if v != old {
			step: i8 = 1 if v > old else -1
			if direction[i] != 0 && direction[i] != step { return false }
			direction[i] = step
		}
	}
	box.direction = direction
	last^ = merged
	return true
}

Admission :: enum { Queued, Combined, Suppressed, Stale, Lost }

// Called in fair source order after trusted controls and authorization.
// Admission order resolves ties. Timestamps belong to the original samples.
admit_event :: proc "contextless" (order: ^Event_Order, box: ^Event_Inbox, sample: Input_Event) -> Admission {
	source := event_source(sample.kind)
	q := &box.queues[source]
	if !event_current(box, sample) { return .Stale }
	if order.last == max(u64) {
		cancel_events(box, source)
		return .Lost
	}
	order.last += 1
	e := sample
	e.sequence = order.last
	if e.kind == .Repeat && q.count >= EVENT_CAPACITY/2 { return .Suppressed }
	motion := e.kind == .Absolute || e.kind == .Relative
	crossing := false
	if source == .Pointer {
		if !box.uses_keys { e.modifiers = 0 }
		if e.kind == .Button_Down {
			box.held, box.crossed, box.origin = true, false, e.point
		} else if e.kind == .Button_Up {
			box.held = false
		} else if e.kind == .Absolute && box.held && !box.crossed &&
		          !gesture.within(box.origin, e.point, box.drag_distance) {
			box.crossed, crossing, e.combine = true, true, false
		}
		if motion && q.count > 0 {
			last := &q.events[(q.head+q.count-1)%EVENT_CAPACITY]
			if merge_motion(box, last, e) {
				box.previous = e.point
				return .Combined
			}
		}
		box.direction = {}
		if e.kind == .Absolute {
			if !box.have_point { e.combine = false }
			for v, i in e.point {
				if v != box.previous[i] { box.direction[i] = 1 if v > box.previous[i] else -1 }
			}
		}
		box.have_point = e.kind == .Absolute || e.kind == .Button_Down || e.kind == .Button_Up
		box.previous = e.point
	}
	// A non-equivalent sample cannot be silently replaced. Reserve space
	// before admitting ordinary motion. Cancellation uses no queue slot.
	if q.count == EVENT_CAPACITY || motion && !crossing && q.count >= EVENT_CAPACITY-EDGE_RESERVE {
		cancel_events(box, source)
		return .Lost
	}
	q.events[(q.head+q.count)%EVENT_CAPACITY] = e
	q.count += 1
	return .Queued
}

// Drain immediately up to the caller's bound. Reconcile current status
// again before dispatching an event from a previously returned batch.
read_events :: proc "contextless" (box: ^Event_Inbox, dst: []Input_Event) -> int {
	keys, pointer := &box.queues[.Keys], &box.queues[.Pointer]
	for &e, i in dst {
		if keys.count == 0 && pointer.count == 0 { return i }
		q := keys
		if keys.count == 0 || pointer.count > 0 &&
		   pointer.events[pointer.head].sequence < keys.events[keys.head].sequence { q = pointer }
		e = q.events[q.head]
		q.head = (q.head+1)%EVENT_CAPACITY
		q.count -= 1
	}
	return len(dst)
}
