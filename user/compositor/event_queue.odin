package compositor

import "os:gesture"

// Private input-service storage. One clock per device group, one inbox per
// authorized reader. These are diagnostic capacities, not wire formats.
EVENT_FLOOR :: 32
EVENT_BURST :: 32
EVENT_CAPACITY :: 2*EVENT_FLOOR + EVENT_BURST
#assert(EVENT_CAPACITY <= max(u8))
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
	// A key waiting for a point occupies its normal storage, without a
	// delivery sequence. The point slot cannot be reused until resolved.
	after_point: u8,
	new_click: bool, // This press cannot continue the preceding click.
}

// Floors are admission guarantees. They do not partition the backing
// storage. Only the service selects these limits when creating a reader.
Event_Limits :: struct { keys, pointer, burst: int }
DEFAULT_EVENT_LIMITS :: Event_Limits{EVENT_FLOOR, EVENT_FLOOR, EVENT_BURST}

Event_Queue :: struct {
	generation: u64,
	active: bool,
	head, tail, waiting: u8,
	count, peak: int,
	combined, suppressed, losses, cancellations: u64,
}

// One-based links. Zero means end of chain. A zeroed inbox needs no
// allocation or initialization pass. A cancelled chain can be returned
// intact without copying events or walking the other source's queue.
Event_Inbox :: struct {
	queues: [Event_Source]Event_Queue,
	limits: Event_Limits,
	events: [EVENT_CAPACITY]Input_Event,
	first_ns: [EVENT_CAPACITY]u64, // Before combining adjacent motion.
	next: [EVENT_CAPACITY]u8,
	free, used: u8,
	edges: int, // Transition room still owed after ordinary motion.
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

configure_events :: proc "contextless" (box: ^Event_Inbox, limits: Event_Limits) -> bool {
	if box.queues[.Keys].generation != 0 || box.queues[.Pointer].generation != 0 ||
	   limits.keys < 2 || limits.keys > EVENT_CAPACITY ||
	   limits.pointer <= EDGE_RESERVE || limits.pointer > EVENT_CAPACITY-limits.keys ||
	   limits.burst < 0 || limits.burst > EVENT_CAPACITY-limits.keys-limits.pointer { return false }
	box.limits = limits
	return true
}

// Age of the oldest undelivered contribution at each source head.
// Event timestamps still name the latest sample in a combined record.
pending_age :: proc "contextless" (box: ^Event_Inbox, source: Event_Source, now_ns: u64) -> u64 {
	head := box.queues[source].head
	if head == 0 { return 0 }
	first := box.first_ns[head-1]
	return now_ns-min(now_ns,first)
}

release_events :: proc "contextless" (box: ^Event_Inbox, q: ^Event_Queue) {
	if q.head != 0 {
		box.next[q.tail-1] = box.free
		box.free = q.head
	}
	if q.active { q.cancellations += 1 }
	q.active, q.head, q.tail, q.waiting, q.count = false, 0, 0, 0, 0
}

// Invalidate already copied batches too. The last generation remains a
// high-water mark. Only explicit reauthorization can start a fresh stream.
cancel_events :: proc "contextless" (box: ^Event_Inbox, source: Event_Source) {
	if source == .Keys {
		release_events(box, &box.queues[.Keys])
		if !box.uses_keys { return }
	}
	release_events(box, &box.queues[.Pointer])
	box.edges = 0
	box.held, box.crossed, box.uses_keys, box.have_point = false, false, false, false
	box.direction = {}
	box.mapping = 0
}

bind_events :: proc "contextless" (box: ^Event_Inbox, source: Event_Source, generation: u64, uses_keys := false, mapping: u64 = 0) -> bool {
	if source == .Pointer && mapping == 0 { return false }
	q := &box.queues[source]
	if generation <= q.generation || uses_keys && (source != .Pointer || !box.queues[.Keys].active) { return false }
	if box.limits == {} { box.limits = DEFAULT_EVENT_LIMITS }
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

// Reserve slots for dependent keys immediately. Only the eligible prefix
// participates in the merge. Assign order when the dependency is decided,
// before the next point, even when both points share a timestamp.
sequence_event :: proc "contextless" (order: ^Event_Order, box: ^Event_Inbox, e: ^Input_Event) -> bool {
	if order.last == max(u64) {
		source := event_source(e.kind)
		box.queues[source].losses += 1
		cancel_events(box,source)
		return false
	}
	order.last += 1
	e.sequence = order.last
	return true
}

// Forget every key of this code that still waits for a point. It never got
// a place in the delivery order. The keys around it keep theirs.
drop_waiting :: proc "contextless" (box: ^Event_Inbox, code: u16) {
	q := &box.queues[.Keys]
	last: u8
	for slot := q.head; slot != 0; {
		next := box.next[slot-1]
		e := &box.events[slot-1]
		if e.after_point == 0 || e.code != code {
			last = slot
		} else {
			if last == 0 { q.head = next } else { box.next[last-1] = next }
			if q.waiting == slot { q.waiting = next }
			if q.tail == slot { q.tail = last }
			box.next[slot-1], box.free = box.free, slot
			q.count -= 1
		}
		slot = next
	}
}

keys_ready :: proc "contextless" (q: ^Event_Queue) -> bool {
	return q.head != 0 && q.head != q.waiting
}

// Called in fair source order after trusted controls and authorization.
// Admission order resolves ties. Timestamps belong to the original samples.
admit_event :: proc "contextless" (order: ^Event_Order, box: ^Event_Inbox, sample: Input_Event) -> Admission {
	source := event_source(sample.kind)
	q := &box.queues[source]
	if !event_current(box, sample) { return .Stale }
	e := sample
	if e.after_point != 0 {
		if source != .Keys { return .Stale }
		e.sequence = 0
	} else {
		if q.waiting != 0 { return .Stale }
		if !sequence_event(order,box,&e) { return .Lost }
	}
	// Never catch up a delayed automatic repeat in a burst.
	if e.kind == .Repeat && (e.after_point != 0 || q.count >= box.limits.keys/2) {
		q.suppressed += 1
		return .Suppressed
	}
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
			last := &box.events[q.tail-1]
			if merge_motion(box, last, e) {
				q.combined += 1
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
	// Charge only demand above each floor to the shared reserve. Include
	// promised edge slots in the pointer demand even when keys arrive last.
	keys, pointer := box.queues[.Keys].count, box.queues[.Pointer].count
	edges := box.edges
	if source == .Keys {
		keys += 1
	} else {
		pointer += 1
		edges = EDGE_RESERVE if motion && !crossing else max(edges-1,0)
	}
	limits := box.limits
	if max(keys-limits.keys,0) + max(pointer+edges-limits.pointer,0) > limits.burst {
		q.losses += 1
		cancel_events(box, source)
		return .Lost
	}
	box.edges = edges
	slot := box.free
	if slot == 0 {
		box.used += 1
		slot = box.used
	} else {
		box.free = box.next[slot-1]
	}
	box.next[slot-1] = 0
	box.events[slot-1], box.first_ns[slot-1] = e, e.time_ns
	if q.tail != 0 { box.next[q.tail-1] = slot }
	else { q.head = slot }
	if e.after_point != 0 && q.waiting == 0 { q.waiting = slot }
	q.tail = slot
	q.count += 1
	q.peak = max(q.peak,q.count)
	return .Queued
}

// Drain immediately up to the caller's bound. Reconcile current status
// again before dispatching an event from a previously returned batch.
read_events :: proc "contextless" (box: ^Event_Inbox, dst: []Input_Event) -> int {
	keys, pointer := &box.queues[.Keys], &box.queues[.Pointer]
	for &e, i in dst {
		if !keys_ready(keys) && pointer.count == 0 { return i }
		q := keys
		if !keys_ready(keys) || pointer.count > 0 &&
		   box.events[pointer.head-1].sequence < box.events[keys.head-1].sequence { q = pointer }
		slot := q.head
		e = box.events[slot-1]
		q.head = box.next[slot-1]
		box.next[slot-1] = box.free
		box.free = slot
		q.count -= 1
		if q.head == 0 {
			q.tail = 0
			if q == pointer { box.edges = 0 }
		}
	}
	return len(dst)
}
