// Standalone host fixture for test_r3.py. "trial" normally points to user.
// Fixed alternatives have actual circular arrays, no free chain, and an
// independent oldest time only where two samples can occupy one record.
package main

import "core:fmt"
import "core:os"
import "core:reflect"
import term "os:terminal"
import q "trial:compositor"
import "os:gesture"

E :: q.Input_Event
Source :: q.Event_Source
Point :: gesture.Point
ORDERED :: #config(R3_ORDERED,false)
N :: q.EVENT_CAPACITY
B :: size_of(q.Event_Inbox)
#assert(q.EVENT_FLOOR == 32 && q.EDGE_RESERVE == 8 && q.READER_TURN == 6)

Key :: struct {
	generation, time_ns, sequence: u64,
	kind, code, modifiers: u16,
	after_point: u8, // Keep one dependency byte even in the compact representation.
}

Header :: struct {
	queues: [Source]q.Event_Queue,
	edges: int,
	mapping: u64,
	uses_keys, held, crossed: bool,
	origin, previous: Point,
	have_point: bool,
	drag_distance: u32,
	direction: [2]i8,
}

Rings :: struct($K, $P: int, $T: typeid) {
	using header: Header,
	keys: [K]T,
	pointer: [P]E,
	first_ns: [P]u64,
}

// Allocate the entire budget even when a split cannot use the tail.
// Mirrors Reader. The existing Input_Service is charged separately.
when ORDERED {
	Reader :: struct($T: typeid) {
		box: T,
		unused: [B-size_of(T)]u8,
		order: ^q.Event_Order,
		scroll: bool,
		wait: q.Point_Wait,
		selection_typing: bool,
		left_control: bool,
		epoch: u64,
		pending, copied: u64,
		origin: q.Point,
	}
} else {
	Reader :: struct($T: typeid) {
		box: T,
		unused: [B-size_of(T)]u8,
		order: ^q.Event_Order,
		scroll: bool,
		epoch: u64,
		pending, copied: u64,
		origin: q.Point,
	}
}

pack :: proc($T: typeid, e: E) -> T {
	when T == E { return e }
	else {
		assert(e.mapping == 0 && e.point == {} && !e.combine)
		k := Key{e.generation,e.time_ns,e.sequence,u16(e.kind),e.code,e.modifiers,0}
		when ORDERED { k.after_point = e.after_point }
		return k
	}
}

unpack :: proc(k: $T) -> E {
	when T == E { return k }
	else {
		e := E{generation=k.generation,time_ns=k.time_ns,sequence=k.sequence,
		        kind=q.Event_Kind(k.kind),code=k.code,modifiers=k.modifiers}
		when ORDERED { e.after_point = k.after_point }
		return e
	}
}

cancel :: proc(b: ^$T, s: Source) {
	when T == q.Event_Inbox { q.cancel_events(b,s) }
	else {
		for src in ([2]Source{.Keys,.Pointer}) {
			if src != s && !(s == .Keys && b.uses_keys) { continue }
			a := &b.queues[src]
			if a.active { a.cancellations += 1 }
			a.active,a.head,a.tail,a.count = false,0,0,0
			when ORDERED { a.waiting = 0 }
			if src == .Pointer {
				b.mapping,b.edges,b.direction = 0,0,{}
				b.held,b.crossed,b.have_point,b.uses_keys = false,false,false,false
			}
		}
	}
}

bind :: proc(b: ^$T, s: Source, generation: u64, linked: bool, mapping: u64) -> bool {
	when T == q.Event_Inbox { return q.bind_events(b,s,generation,linked,mapping) }
	else {
		a := &b.queues[s]
		if generation <= a.generation || s == .Pointer && mapping == 0 ||
		   linked && (s != .Pointer || !b.queues[.Keys].active) { return false }
		cancel(b,s)
		a.generation,a.active = generation,true
		if s == .Pointer { b.mapping,b.uses_keys = mapping,linked }
		return true
	}
}

current :: proc(b: ^$T, e: E) -> bool {
	when T == q.Event_Inbox { return q.event_current(b,e) }
	else {
		s := q.event_source(e.kind)
		a := b.queues[s]
		return a.active && e.generation == a.generation && (s == .Keys || b.mapping == e.mapping)
	}
}

age :: proc(b: ^$T, s: Source, now: u64) -> u64 {
	when T == q.Event_Inbox { return q.pending_age(b,s,now) }
	else {
		a := b.queues[s]
		if a.count == 0 { return 0 }
		t := b.keys[a.head].time_ns if s == .Keys else b.first_ns[a.head]
		return now-min(now,t)
	}
}

// Same motion eligibility and arithmetic as the queue. The ring tail
// points to the next insertion, including after a complete wrap.
combine :: proc(h: ^Header, old: ^E, sample: E) -> bool {
	if !sample.combine || !old.combine || old.sequence+1 != sample.sequence ||
	   old.kind != sample.kind || old.mapping != sample.mapping ||
	   old.generation != sample.generation || old.modifiers != sample.modifiers ||
	   old.code != sample.code { return false }
	next := sample
	dir := h.direction
	for v,i in sample.point {
		u := old.point[i]
		if sample.kind == .Relative {
			if (u < 0 && v > 0) || (u > 0 && v < 0) ||
			   (v > 0 && u > max(i64)-v) || (v < 0 && u < min(i64)-v) { return false }
			next.point[i] += u
		} else if v != u {
			d: i8 = 1 if v > u else -1
			if dir[i] != 0 && dir[i] != d { return false }
			dir[i] = d
		}
	}
	h.direction,old^,h.previous = dir,next,sample.point
	return true
}

admit :: proc(b: ^$T, order: ^q.Event_Order, sample: E) -> q.Admission {
	when T == q.Event_Inbox { return q.admit_event(order,b,sample) }
	else {
		if !current(b,sample) { return .Stale }
		s := q.event_source(sample.kind)
		a := &b.queues[s]
		e := sample
		held := false
		when ORDERED {
			held = e.after_point != 0
			if held && s != .Keys || !held && a.waiting != 0 { return .Stale }
		}
		if !held {
			if order.last == max(u64) {
				a.losses += 1
				cancel(b,s)
				return .Lost
			}
			order.last += 1
			e.sequence = order.last
		} else { e.sequence = 0 }
		if e.kind == .Repeat && (held || a.count >= q.EVENT_FLOOR/2) {
			a.suppressed += 1
			return .Suppressed
		}
		capacity := len(b.keys)
		owed := 0
		if s == .Pointer {
			capacity = len(b.pointer)
			if !b.uses_keys { e.modifiers = 0 }
			motion := e.kind == .Absolute || e.kind == .Relative
			cross := false
			if e.kind == .Button_Down {
				b.held,b.crossed,b.origin = true,false,e.point
			} else if e.kind == .Button_Up { b.held = false }
			else if e.kind == .Absolute && b.held && !b.crossed && !gesture.within(b.origin,e.point,b.drag_distance) {
				b.crossed,cross,e.combine = true,true,false
			}
			at := (int(a.tail)+capacity-1)%capacity
			if motion && a.count > 0 && combine(&b.header,&b.pointer[at],e) {
				a.combined += 1
				return .Combined
			}
			b.direction = {}
			if e.kind == .Absolute {
				if !b.have_point { e.combine = false }
				for v,i in e.point {
					if v != b.previous[i] { b.direction[i] = 1 if v > b.previous[i] else -1 }
				}
			}
			b.previous = e.point
			b.have_point = e.kind == .Absolute || e.kind == .Button_Down || e.kind == .Button_Up
			owed = q.EDGE_RESERVE if motion && !cross else max(0,b.edges-1)
		}
		if a.count+1+owed > capacity {
			a.losses += 1
			cancel(b,s)
			return .Lost
		}
		if s == .Keys {
			b.keys[a.tail] = pack(type_of(b.keys[0]),e)
			when ORDERED {
				if held && a.waiting == 0 { a.waiting = a.tail+1 }
			}
		} else { b.pointer[a.tail],b.first_ns[a.tail],b.edges = e,e.time_ns,owed }
		a.tail = u8((int(a.tail)+1)%capacity)
		a.count += 1
		a.peak = max(a.count,a.peak)
		return .Queued
	}
}

read :: proc(b: ^$T, dst: []E) -> int {
	when T == q.Event_Inbox { return q.read_events(b,dst) }
	else {
		k,p := &b.queues[.Keys],&b.queues[.Pointer]
		for &e,i in dst {
			ready := k.count > 0
			when ORDERED { ready = ready && k.head+1 != k.waiting }
			if !ready && p.count == 0 { return i }
			if p.count == 0 || ready && b.keys[k.head].sequence < b.pointer[p.head].sequence {
				e = unpack(b.keys[k.head])
				k.head = u8((int(k.head)+1)%len(b.keys))
				k.count -= 1
			} else {
				e = b.pointer[p.head]
				p.head = u8((int(p.head)+1)%len(b.pointer))
				p.count -= 1
				if p.count == 0 { b.edges = 0 }
			}
		}
		return len(dst)
	}
}

// The waiting index is one-based, independent of the physical ring head.
// Releasing a prefix never moves or copies the remaining records.
when ORDERED {
	release_ring :: proc(b: ^$T, order: ^q.Event_Order, pending: ^u64, point: u8) -> bool {
		k := &b.queues[.Keys]
		for k.waiting != 0 {
			at := k.waiting-1
			e := &b.keys[at]
			if point != 0 && e.after_point != point { break }
			if order.last == max(u64) {
				k.losses += 1
				cancel(b,.Keys)
				return false
			}
			order.last += 1
			e.sequence,e.after_point = order.last,0
			if u16(e.kind) == u16(q.Event_Kind.Key_Down) && e.code <= 255 { pending^ = e.sequence }
			next := u8((int(at)+1)%len(b.keys))
			k.waiting = 0 if next == k.tail else next+1
		}
		return true
	}
}

// Explicit common allowance for a bounded read, including one full
// conversion cell and one packed key. The receipt alternative is smaller and is not concurrent.
Read_Work :: struct {
	request: q.Reader_Request,
	events: [q.READER_TURN]E,
	packet: q.Reader_Packet,
	cell: E,
	short: Key,
}

shape :: proc(label: string, $T: typeid) {
	fmt.print("shape ",label," ",size_of(T)," ",align_of(T))
	for name,i in reflect.struct_field_names(T) {
		f := reflect.struct_field_at(T,i)
		fmt.printf(" %s:%d:%d:%d",name,f.offset,f.type.size,f.type.align)
	}
	fmt.println()
}

// Input is little-endian signed words. One record per operation.
// Print every read event and the affected reader state after every step.
Op :: [10]i64

play :: proc($T: typeid, name: string, kcap, pcap, burst, ksize, meta: int, ops: []Op) {
	#assert(size_of(Reader(T))-B == size_of(q.Reader)-size_of(q.Reader{}.box))
	#assert(align_of(Reader(T)) == align_of(q.Reader))
	shape("mirror",Reader(T))
	shape("storage",T)
	#assert(offset_of(Reader(T),order) == B)
	fmt.println("layout",name,N,kcap,pcap,burst,ksize,meta,size_of(T),B-size_of(T),size_of(Reader(T)))
	delivery_cases(T,kcap,burst)
	pair: [2]Reader(T)
	order: q.Event_Order
	last: [2]E
	for op in ops {
		id,now := int(op[1]),u64(op[2])
		if op[0] == -1 {
			pair,order,last = {},{},{}
			for &r in pair {
				r.order = &order
				r.box.drag_distance = 4
				when T == q.Event_Inbox { assert(q.configure_events(&r.box,{32,32,N-64})) }
				assert(bind(&r.box,.Keys,1,false,0))
				assert(bind(&r.box,.Pointer,2,op[3] != 0,11))
			}
			continue
		}
		b := &pair[id].box
		rc := 0
		switch op[0] {
		case 0..=7:
			e := E{kind=q.Event_Kind(op[0]),time_ns=now,code=u16(op[3]),modifiers=u16(op[4]),
			       point={op[5],op[6]},combine=op[7] != 0,generation=u64(op[8]),mapping=u64(op[9])}
			rc = int(admit(b,pair[id].order,e))
		case 8:
			work: Read_Work
			rc = read(b,work.events[:op[3]])
			for e in work.events[:rc] {
				last[id] = e
				fmt.println("e",int(e.kind),e.time_ns,e.code,e.modifiers,e.point.x,e.point.y,
				            int(e.combine),e.generation,e.mapping,e.sequence)
			}
		case 9: cancel(b,Source(op[3]))
		case 10: rc = int(bind(b,Source(op[3]),u64(op[8]),op[4] != 0,u64(op[9])))
		case 11: rc = int(current(b,last[id]))
		case: panic("unknown operation")
		}
		k,p := b.queues[.Keys],b.queues[.Pointer]
		when T == q.Event_Inbox {
			status := q.pointer_status(b)
			assert(status.generation == (p.generation if p.active else 0) && status.layout == b.mapping)
		}
		fmt.println("s",rc,order.last,k.count,p.count,k.peak,p.peak,b.edges,
		            age(b,.Keys,now),age(b,.Pointer,now),p.combined,k.suppressed,
		            k.losses,p.losses,k.cancellations,p.cancellations,
		            int(k.active),int(p.active),k.generation,p.generation,b.mapping,int(b.held))
	}
}

main :: proc() {
	assert(len(os.args) == 2)
	bytes,err := os.read_entire_file(os.args[1],context.allocator)
	assert(err == nil && len(bytes)%size_of(Op) == 0)
	defer delete(bytes)
	ops := make([]Op,len(bytes)/size_of(Op))
	defer delete(ops)
	copy((cast([^]u8)raw_data(ops))[:len(bytes)],bytes)
	fmt.println("sizes",N,B,size_of(E),align_of(E),size_of(q.Event_Queue),size_of(q.Event_Limits),
	            size_of(Header),size_of(Key),size_of(q.Input_Service),size_of(q.Reader_Status),
	            size_of(q.Reader_Packet),size_of(q.Event_Order),size_of(q.Point_Stream),size_of(q.Input_Group),
	            size_of(q.Reader),size_of(q.Reader_Event),size_of(q.Reader_Request))
	shape("reader",q.Reader)
	shape("receipt",q.Reader_Receipt)
	shape("service",q.Input_Service)
	shape("stream",q.Point_Stream)
	shape("recovery",q.Point_Recovery)
	when ORDERED { shape("wait",q.Point_Wait) }
	shape("group",q.Input_Group)
	shape("inbox",q.Event_Inbox)
	shape("event",E)
	shape("queue",q.Event_Queue)
	shape("header",Header)
	shape("compact",Key)
	shape("request",q.Reader_Request)
	shape("packet",q.Reader_Packet)
	shape("wire",q.Reader_Event)
	shape("status",q.Reader_Status)
	shape("terminal",term.Queue)
	shape("scratch",Read_Work)
	fmt.println("event",offset_of(E,kind),offset_of(E,code),offset_of(E,modifiers),offset_of(E,generation),
	            offset_of(E,mapping),offset_of(E,time_ns),offset_of(E,sequence),offset_of(E,point),offset_of(E,combine))
	Q :: q.Event_Inbox
	fmt.println("queue",offset_of(q.Event_Queue,generation),offset_of(q.Event_Queue,active),
	            offset_of(q.Event_Queue,head),offset_of(q.Event_Queue,tail),offset_of(q.Event_Queue,count),
	            offset_of(q.Event_Queue,peak),offset_of(q.Event_Queue,combined),offset_of(q.Event_Queue,cancellations))
	fmt.println("inbox",offset_of(Q,queues),offset_of(Q,limits),offset_of(Q,events),offset_of(Q,first_ns),
	            offset_of(Q,next),offset_of(Q,free),offset_of(Q,used),offset_of(Q,edges),offset_of(Q,mapping),
	            offset_of(Q,uses_keys),offset_of(Q,origin),offset_of(Q,previous),offset_of(Q,have_point),
	            offset_of(Q,drag_distance),offset_of(Q,direction))
	fmt.println("header",offset_of(Header,edges),offset_of(Header,mapping),offset_of(Header,uses_keys),
	            offset_of(Header,origin),offset_of(Header,previous),offset_of(Header,have_point),
	            offset_of(Header,drag_distance),offset_of(Header,direction))
	fmt.println("service",offset_of(q.Input_Service,generation),offset_of(q.Input_Service,focused),
	            offset_of(q.Input_Service,lost),offset_of(q.Input_Service,changed),offset_of(q.Input_Service,cancel),
	            offset_of(q.Input_Service,bytes),offset_of(q.Input_Service,due))
	H :: size_of(Header)
	room :: B-H
	key :: size_of(E)
	ptr :: size_of(E)+size_of(u64)
	eq :: room/(key+ptr)
	pp :: (room-32*key)/ptr
	kk :: (room-32*ptr)/key
	// A second mixed split trades four keys for additional wheel/gesture room.
	mix_p :: (room-(eq-4)*key)/ptr
	short_p :: (room-64*size_of(Key))/ptr
	// Match the isolated pointer maximum of the shared profile. Use
	// every remaining whole compact record on the keyboard side.
	match_p :: N-32
	match_k :: (room-match_p*ptr)/size_of(Key)
	#assert(eq >= 32 && pp >= 32 && kk >= 32 && short_p >= 32)
	play(Q,"adaptive",32,32,N-64,key,B-N*(ptr+1),ops)
	play(Rings(eq,eq,E),"equal",eq,eq,0,key,H,ops)
	play(Rings(32,pp,E),"pointer",32,pp,0,key,H,ops)
	play(Rings(kk,32,E),"keyboard",kk,32,0,key,H,ops)
	play(Rings(eq-4,mix_p,E),"mixed",eq-4,mix_p,0,key,H,ops)
	play(Rings(64,short_p,Key),"compact",64,short_p,0,size_of(Key),H,ops)
	play(Rings(match_k,match_p,Key),"matched",match_k,match_p,0,size_of(Key),H,ops)
}

// Additional paired-byte scenarios. Use the real storage for each layout.
// This fixture separates copying from handoff. The independently staged
// service/terminal tests in r3_delivery.py check the implementation itself.
open_reader :: proc(r: ^Reader($T), order: ^q.Event_Order) {
	r^ = {order=order,scroll=true}
	when T == q.Event_Inbox { assert(q.configure_events(&r.box,{32,32,N-64})) }
	assert(bind(&r.box,.Keys,3,false,0) && bind(&r.box,.Pointer,1,false,11))
}

offer_key :: proc(r: ^Reader($T), code: u16, t: int, repeat := false) -> q.Admission {
	e := E{kind=.Repeat if repeat else .Key_Down,code=code,time_ns=u64(t),generation=r.box.queues[.Keys].generation}
	rc := admit(&r.box,r.order,e)
	if rc == .Queued && !repeat && code <= 255 { r.pending = r.order.last }
	if rc == .Lost {
		r.pending,r.copied = 0,0
		cancel(&r.box,.Pointer)
	}
	return rc
}

wheel :: proc(r: ^Reader($T), t: int) -> q.Admission {
	return admit(&r.box,r.order,{kind=.Wheel,time_ns=u64(t),generation=1,mapping=11,code=8,point={0,1}})
}

copy_batch :: proc(r: ^Reader($T), work: ^Read_Work, limit: int) -> int {
	work.request = {q.READER_VERSION,u32(limit),r.box.queues[.Keys].generation,1,11}
	n := read(&r.box,work.events[:limit])
	work.packet = {version=q.READER_VERSION,count=u32(n)}
	for e,i in work.events[:n] {
		work.cell = e
		when T != q.Event_Inbox {
			when type_of(r.box.keys[0]) == Key {
				if q.event_source(e.kind) == .Keys {
					work.short = pack(Key,e)
					assert(unpack(work.short) == work.cell)
				}
			}
		}
		if e.kind == .Key_Down && e.code <= 255 { r.copied = e.sequence }
		work.packet.events[i] = {u16(e.kind),e.code,e.sequence,e.time_ns,e.generation,e.mapping,e.point.x,e.point.y}
	}
	return n
}

pay :: proc(r: ^Reader($T), a: q.Reader_Receipt) -> bool {
	k := &r.box.queues[.Keys]
	if a.version != q.READER_VERSION || a.reserved != 0 || a.sequence == 0 ||
	   !k.active || k.generation != a.generation || a.sequence != r.copied { return false }
	r.copied = 0
	if a.sequence == r.pending { r.pending = 0 }
	return true
}

blur :: proc(r: ^Reader($T)) -> bool {
	warn := r.pending != 0
	cancel(&r.box,.Keys)
	cancel(&r.box,.Pointer)
	r.pending,r.copied = 0,0
	return warn
}

// Report the two watermarks immediately before the scripted boundary,
// count bytes already handed off and distinguish warning from rejection.
result :: proc(label: string, pending,copied: u64, handed: int, warning: bool,
               rejected: int, keys,points: int) {
	fmt.println("delivery",label,pending,copied,handed,int(warning),rejected,keys,points)
}

delivery_cases :: proc($T: typeid, kc,burst: int) {
	r,peer: Reader(T)
	o: q.Event_Order
	w: Read_Work
	ack := q.Reader_Receipt{q.READER_VERSION,0,3,1}
	for phase in 0..<4 {
		o = {}
		open_reader(&r,&o)
		assert(offer_key(&r,13,1) == .Queued)
		assert(!pay(&r,ack))
		if phase > 0 {
			assert(copy_batch(&r,&w,1) == 1 && w.packet.events[0].code == 13)
		}
		if phase == 3 { assert(pay(&r,ack) && !pay(&r,ack)) }
		p,c := r.pending,r.copied
		warn := blur(&r)
		assert(!pay(&r,ack) && copy_batch(&r,&w,1) == 0)
		assert(bind(&r.box,.Keys,4,false,0))
		assert(offer_key(&r,'b',2) == .Queued && copy_batch(&r,&w,1) == 1)
		assert(w.events[0].code == 'b' && !pay(&r,ack) && r.pending == 2)
		assert(pay(&r,{q.READER_VERSION,0,4,2}))
		labels := [4]string{"pending-enter","copied-enter","handoff-race","confirmed-enter"}
		result(labels[phase],p,c,int(phase>=2),warn,3+int(phase==3),0,0)
	}

	o = {}
	open_reader(&r,&o)
	assert(offer_key(&r,'a',1) == .Queued && copy_batch(&r,&w,1) == 1)
	assert(offer_key(&r,13,2) == .Queued)
	assert(pay(&r,ack) && !pay(&r,ack))
	assert(r.pending == 2 && r.copied == 0)
	result("older-ack-newer-key",r.pending,r.copied,1,true,1,1,0)
	assert(blur(&r))

	o = {}
	open_reader(&r,&o)
	assert(offer_key(&r,'a',1) == .Queued && offer_key(&r,13,2) == .Queued)
	assert(copy_batch(&r,&w,1) == 1 && copy_batch(&r,&w,1) == 1)
	for bad in ([5]q.Reader_Receipt{ack,{q.READER_VERSION,0,2,2},{q.READER_VERSION,0,3,0},
	                                 {q.READER_VERSION,1,3,2},{0,0,3,2}}) {
		assert(!pay(&r,bad) && r.copied == 2 && r.pending == 2)
	}
	assert(pay(&r,{q.READER_VERSION,0,3,2}))
	result("stale-after-recopy",r.pending,r.copied,2,blur(&r),5,0,0)

	o = {}
	open_reader(&r,&o)
	assert(offer_key(&r,'a',1) == .Queued && wheel(&r,2) == .Queued && offer_key(&r,13,3) == .Queued)
	assert(copy_batch(&r,&w,2) == 2 && w.events[0].code == 'a' && w.events[1].kind == .Wheel)
	assert(r.pending == 3 && r.copied == 1 && r.box.queues[.Keys].count == 1)
	p,c := r.pending,r.copied
	warn := blur(&r)
	assert(!current(&r.box,w.events[0]) && !current(&r.box,w.events[1]) && !pay(&r,ack))
	assert(copy_batch(&r,&w,1) == 0)
	result("partial-cancel",p,c,0,warn,1,1,0)

	o = {}
	open_reader(&r,&o)
	assert(offer_key(&r,256,1) == .Queued && offer_key(&r,'a',2,true) == .Queued)
	assert(wheel(&r,3) == .Queued && copy_batch(&r,&w,6) == 3)
	assert(r.pending == 0 && r.copied == 0 && !pay(&r,ack))
	result("navigation-repeat",0,0,0,blur(&r),1,0,0)

	o = {}
	open_reader(&r,&o)
	assert(offer_key(&r,'x',1) == .Queued && wheel(&r,2) == .Queued)
	assert(copy_batch(&r,&w,1) == 1)
	cancel(&r.box,.Pointer)
	assert(current(&r.box,w.events[0]) && r.pending == 1 && r.copied == 1)
	assert(pay(&r,ack) && copy_batch(&r,&w,1) == 0)
	result("pointer-only-exit",0,0,1,blur(&r),0,0,0)

	o = {}
	open_reader(&r,&o)
	open_reader(&peer,&o)
	assert(offer_key(&r,13,1) == .Queued && copy_batch(&r,&w,1) == 1)
	for i in 0..<kc+burst {
		assert(offer_key(&r,'a',2+i) == .Queued)
		assert(offer_key(&peer,'b',2+i) == .Queued && wheel(&peer,2+i) == .Queued)
		assert(copy_batch(&peer,&w,2) == 2 && w.events[0].code == 'b' && w.events[1].kind == .Wheel)
		assert(!pay(&peer,ack) && pay(&peer,{q.READER_VERSION,0,3,w.events[0].sequence}))
	}
	p,c = r.pending,r.copied
	assert(offer_key(&r,'y',200) == .Lost && r.pending == 0 && r.copied == 0)
	assert(!pay(&r,ack) && copy_batch(&r,&w,6) == 0)
	result("stalled-overflow",p,c,kc+burst,true,kc+burst+1,kc+burst,0)

	// The same schedule on every layout. A delayed consumer competes
	// with already authorized wheel work. This is occupancy, not a
	// claim that the current service has a selection barrier.
	for demand in ([3][2]int{{52,44},{44,54},{50,68}}) {
		o = {}
		open_reader(&r,&o)
		for i in 0..<demand[1] { _ = wheel(&r,1+i) }
		for i in 0..<demand[0] { _ = offer_key(&r,13 if i == 0 else 'a',100+i) }
		lost := r.box.queues[.Keys].losses != 0
		p,c = r.pending,r.copied
		k,pt := r.box.queues[.Keys].count,r.box.queues[.Pointer].count
		done := 0
		for copy_batch(&r,&w,6) != 0 {
			for e in w.events[:w.packet.count] {
				if e.kind == .Key_Down {
					assert(e.code == (13 if done == 0 else 'a'))
					done += 1
				}
			}
		}
		if done != 0 { assert(pay(&r,{q.READER_VERSION,0,3,r.copied}) && r.pending == 0) }
		label := "delay-52-44" if demand[0] == 52 else "delay-44-54" if demand[0] == 44 else "delay-50-68"
		result(label,p,c,done,lost,0,k,pt)
	}
}
