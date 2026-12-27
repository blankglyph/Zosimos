package compositor

import "os:abi"
import "os:gesture"
import "os:protocol"

// The paired terminal opts in to scrolling separately from its current
// foreground keyboard reader. Neither endpoint is delegated to commands.
READER_STATUS :: "rows-v1"
READER_VERSION :: 3
// Private wire kind. The preceding click still counts, but the pointer
// left its control before this press. No hover coordinates are sent.
READER_NEW_PRESS :: u16(0x8000) | u16(Event_Kind.Button_Down)
READER_TURN :: 6
SCROLL_BACK :: 256
SCROLL_FORWARD :: 257
Reader :: struct {
	box: Event_Inbox,
	order: ^Event_Order,
	scroll: bool,
	wait: Point_Wait,
	// An untaken focus selection has retired the old delivery interval.
	// Keep only the uncertainty, never an old sequence or a byte.
	selection_typing: bool,
	left_control: bool,
	epoch: u64,
	// The latest deliberate byte admitted and the latest one copied to
	// the terminal. A copy alone is not proof of delivery to a job.
	pending, copied: u64,
	origin: Point,
}

// One-based slots in the unresolved point ring. A primary press can
// redirect all typing. Wheel and track actions affect only navigation,
// Enter (return to live), and keys behind those in the same FIFO.
Point_Wait :: struct {
	press, scroll, text: u8,
	typing: u8, // last point holding a deliberate byte, not yet sequenced
	guarded: u8, // last unresolved press followed by intentional input
	escape: u8, // undecided press that alone tells whose Escape is waiting
}

Reader_Status :: struct {
	keys: protocol.Input_Status,
	pointer: gesture.Mapping,
}

Reader_Request :: struct #packed {
	version, limit: u32,
	keys, pointer, mapping: u64,
}

Reader_Receipt :: struct #packed {
	version, reserved: u32,
	generation, sequence: u64,
}
#assert(size_of(Reader_Receipt) != size_of(Reader_Request))

Reader_Event :: struct #packed {
	kind, code: u16,
	sequence, time_ns, generation, mapping: u64,
	x, y: i64,
}

Reader_Packet :: struct #packed {
	version, count: u32,
	events: [READER_TURN]Reader_Event,
}
#assert(size_of(Reader_Packet) <= size_of(abi.Payload))

reader_pending :: proc "contextless" (r: ^Reader) -> bool {
	return keys_ready(&r.box.queues[.Keys]) || r.box.queues[.Pointer].count > 0
}

reader_key :: proc "contextless" (s: ^Input_Service, code: u16, repeat: bool, now: int) {
	r := s.reader
	if !s.active || s.lost || now <= 0 { return }
	box := &r.box
	if !box.queues[.Keys].active && !bind_events(box,.Keys,s.generation) { return }
	w := &r.wait
	if code == 13 || code == SCROLL_BACK || code == SCROLL_FORWARD { w.text = w.scroll }
	event := Input_Event{kind=.Repeat if repeat else .Key_Down,code=code,generation=s.generation,
	                     time_ns=u64(now),after_point=w.text}
	rc := admit_event(r.order,box,event)
	if rc == .Lost { lose_reader_keys(s) }
	else if rc == .Queued {
		if w.press != 0 { w.guarded = w.press }
		if !repeat && code <= 255 {
			if w.text != 0 { w.typing = w.text }
			else { r.pending = r.order.last }
		}
	}
}

// A receipt can settle a sequenced prefix, never a later held key.
unsettled_typing :: proc "contextless" (r: ^Reader) -> bool {
	return r.pending != 0 || r.wait.typing != 0 || r.selection_typing
}

lose_reader_keys :: proc "contextless" (s: ^Input_Service) {
	cancel_input(s)
	s.lost, s.action = true,.Input_Lost
}

release_keys :: proc "contextless" (r: ^Reader, point: u8) -> bool {
	box := &r.box
	q := &box.queues[.Keys]
	for q.waiting != 0 {
		at := q.waiting-1
		e := &box.events[at]
		if point != 0 && e.after_point != point { break }
		if !sequence_event(r.order,box,e) { return false }
		if e.kind == .Key_Down && e.code <= 255 { r.pending = e.sequence }
		e.after_point = 0
		q.waiting = box.next[at]
	}
	return true
}

// Called after applying or refusing exactly one sample. A selecting
// press will already have retired the entire old interval.
resolve_reader_point :: proc "contextless" (s: ^Input_Service, point: u8, frame := false) {
	r := s.reader
	if r == nil { return }
	w := &r.wait
	if w.escape == point {
		if frame { drop_waiting(&r.box,protocol.KEY_ESCAPE) }
		w.escape = 0
	}
	if w.press == point { w.press = 0 }
	if w.scroll == point { w.scroll = 0 }
	if w.text == point { w.text = 0 }
	if w.typing == point { w.typing = 0 }
	if w.guarded == point { w.guarded = 0 }
	if !release_keys(r,point) { lose_reader_keys(s) }
}

// The reader changed, or an Escape already cancelled its click, while the
// press at this point is still undecided. Only the answer tells if the
// frame took it. Keep a new Escape and the keys behind it in order.
wait_escape :: proc "contextless" (s: ^Input_Service, point: u8, now: int) {
	w := &s.reader.wait
	w.escape = point
	// A new Enter must wait too. A later point already set still covers it.
	if w.text == 0 { w.text = point }
	if w.scroll == 0 { w.scroll = point }
	reader_key(s,protocol.KEY_ESCAPE,false,now)
}

cancel_reader_pointer :: proc "contextless" (s: ^Input_Service) {
	if s.reader == nil { return }
	r := s.reader
	// Never release Enter on a guess about an interrupted selection.
	// Independent keyboard work survives a scroll or drag cancellation.
	uncertain := r.wait.guarded != 0
	// Without an answer the frame may have been pressed. Never let its
	// Escape reach the terminal on a guess.
	if r.wait.escape != 0 { drop_waiting(&r.box,protocol.KEY_ESCAPE) }
	r.wait = {}
	if uncertain || !release_keys(r,0) {
		lose_reader_keys(s)
		return
	}
	clear_reader_pointer(s)
}

// A full handoff has already invalidated keys, including any waiting
// suffix. Never try to make that suffix eligible during retirement.
clear_reader_pointer :: proc "contextless" (s: ^Input_Service) {
	if s.reader.epoch < max(u64) { s.reader.epoch += 1 }
	else { s.reader.scroll = false }
	s.reader.left_control = false
	box := &s.reader.box
	if box.queues[.Pointer].active {
		cancel_events(box,.Pointer)
		s.changed = true
	}
}

reader_wheel :: proc "contextless" (s: ^Input_Service, mapping, time_ns: u64, delta: i32) {
	if delta == 0 { return }
	route_pointer(s,Input_Event{kind=.Wheel,code=protocol.POINTER_WHEEL,point={0,i64(delta)},
	                           mapping=mapping,time_ns=time_ns})
}

route_pointer :: proc "contextless" (s: ^Input_Service, sample: Input_Event) {
	r := s.reader
	if r == nil || !r.scroll || sample.mapping == 0 || r.epoch == max(u64) { return }
	box := &r.box
	q := &box.queues[.Pointer]
	if !q.active || box.mapping != sample.mapping {
		if sample.kind != .Wheel && sample.kind != .Button_Down { return }
		if q.generation == max(u64) || !bind_events(box,.Pointer,q.generation+1,false,sample.mapping) { return }
		r.left_control = false
		box.drag_distance = TRACK_SETTINGS.drag_distance
		s.changed = true
	}
	event := sample
	event.generation = q.generation
	if event.kind == .Button_Down {
		event.new_click = r.left_control
		r.left_control = false
	} else if event.kind == .Wheel {
		r.left_control = false
	}
	if admit_event(r.order,box,event) == .Lost {
		cancel_reader_pointer(s)
		s.changed = true
	}
}

// Report status even on an empty queue. A stale read cannot drain a
// replacement's first event. One event is enough to complete a request.
reader_reply :: proc "contextless" (s: ^Input_Service, m: ^abi.Message, length: u64) -> int {
	if length == size_of(Reader_Receipt) {
		a: Reader_Receipt
		copy((cast(^[size_of(a)]u8)&a)[:],m.bytes[:size_of(a)])
		m.length = 0
		if a.version != READER_VERSION || a.reserved != 0 || a.sequence == 0 { return abi.INVALID }
		if !s.active || a.generation != s.generation || a.sequence != s.reader.copied { return abi.DENIED }
		s.reader.copied = 0
		if a.sequence == s.reader.pending { s.reader.pending = 0 }
		return 0
	}
	req: Reader_Request
	if length != size_of(req) { return abi.INVALID }
	copy((cast(^[size_of(req)]u8)&req)[:],m.bytes[:length])
	if req.version != READER_VERSION || req.limit == 0 || req.limit > READER_TURN { return abi.INVALID }
	box := &s.reader.box
	if req.keys != s.generation || s.changed ||
	   pointer_status(box) != (gesture.Mapping{req.pointer,req.mapping}) { return abi.DENIED }
	events: [READER_TURN]Input_Event
	n := read_events(box,events[:req.limit])
	if n == 0 { return abi.WOULD_BLOCK }
	packet := Reader_Packet{version=READER_VERSION,count=u32(n)}
	for e, i in events[:n] {
		if e.kind == .Key_Down && e.code <= 255 { s.reader.copied = e.sequence }
		kind := READER_NEW_PRESS if e.new_click else u16(e.kind)
		packet.events[i] = {kind,e.code,e.sequence,e.time_ns,e.generation,e.mapping,e.point[0],e.point[1]}
	}
	m.length = 8+u64(n)*size_of(Reader_Event)
	copy(m.bytes[:m.length],(cast(^[size_of(packet)]u8)&packet)[:m.length])
	return 0
}

decode_reader :: proc "contextless" (req: Reader_Request, last: u64, m: ^abi.Message, packet: ^Reader_Packet) -> bool {
	if m.length < 8 || m.length > size_of(packet^) { return false }
	copy((cast(^[size_of(packet^)]u8)packet)[:m.length],m.bytes[:m.length])
	if packet.version != READER_VERSION || packet.count == 0 || packet.count > req.limit ||
	   packet.count > READER_TURN || m.length != 8+u64(packet.count)*size_of(Reader_Event) { return false }
	seq := last
	for e in packet.events[:packet.count] {
		if e.sequence <= seq || e.time_ns == 0 || e.generation == 0 { return false }
		seq = e.sequence
		switch e.kind {
		case u16(Event_Kind.Key_Down),u16(Event_Kind.Repeat):
			if e.generation != req.keys || e.mapping != 0 || e.x != 0 || e.y != 0 ||
			   e.code == 0 || e.code > SCROLL_FORWARD { return false }
		case u16(Event_Kind.Wheel):
			if e.generation != req.pointer || e.mapping == 0 || e.mapping != req.mapping ||
			   e.code != protocol.POINTER_WHEEL || e.x != 0 || e.y == 0 || e.y != i64(i32(e.y)) { return false }
		case READER_NEW_PRESS,u16(Event_Kind.Button_Down),u16(Event_Kind.Button_Up),u16(Event_Kind.Absolute):
			if e.generation != req.pointer || e.mapping == 0 || e.mapping != req.mapping ||
			   e.code != protocol.POINTER_LEFT || e.x != i64(i32(e.x)) || e.y != i64(i32(e.y)) { return false }
		case: return false
		}
	}
	return true
}
