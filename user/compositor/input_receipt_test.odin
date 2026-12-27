#+build !freestanding
package compositor

import "core:testing"
import "os:abi"

// The reference keeps every deliberate byte through delivery and settlement.
// No queue heads, point slots, high-water marks or readiness predicates are
// used to derive the expected interruption outcome.
Typing_Phase :: enum { Held, Eligible, Copied, Delivered, Settled }
Typing_Entry :: struct {
	slot: int,
	generation, sequence: u64,
	phase: Typing_Phase,
}

typing_uncertain :: proc(entries: []Typing_Entry, slot: int, generation: u64) -> bool {
	for e in entries {
		if e.slot == slot && e.generation == generation && e.phase != .Settled { return true }
	}
	return false
}

typing_settle :: proc(entries: []Typing_Entry, slot: int, gen, seq: u64) -> bool {
	for e,i in entries {
		if e.slot != slot || e.generation != gen || e.sequence != seq || seq == 0 { continue }
		if e.phase != .Delivered { return false }
		for prior in entries[:i] {
			if prior.slot == slot && prior.generation == gen && prior.phase < .Delivered { return false }
		}
		for &prior in entries[:i+1] {
			if prior.slot == slot && prior.generation == gen { prior.phase = .Settled }
		}
		return true
	}
	return false
}

submit_receipt :: proc(s: ^Input_Service, a: Reader_Receipt) -> int {
	m: abi.Message
	bytes := transmute([size_of(a)]u8)a
	copy(m.bytes[:],bytes[:])
	return reader_reply(s,&m,len(bytes))
}

@(test)
receipt_reference_rejects_partial_delivery_and_held_tail :: proc(t: ^testing.T) {
	h := [4]Typing_Entry{{0,3,1,.Copied},{1,3,2,.Delivered},{0,3,3,.Delivered},{0,3,0,.Held}}
	testing.expect(t,!typing_settle(h[:],0,3,3) && !typing_settle(h[:],0,3,0))
	testing.expect(t,!typing_settle(h[:],0,3,2) && !typing_settle(h[:],1,2,2))
	testing.expect(t,typing_settle(h[:],1,3,2) && !typing_uncertain(h[:],1,3))
	h[0].phase = .Delivered
	testing.expect(t,typing_settle(h[:],0,3,3) && typing_uncertain(h[:],0,3))
	testing.expect(t,!typing_settle(h[:],0,3,3))
}

@(test)
receipts_never_confirm_an_unsequenced_suffix :: proc(t: ^testing.T) {
	for seed in u32(1)..=32 {
		f: Route_Trial
		slot := int(seed%2)
		route_start(t,&f,slot)
		route_aim(t,&f,300+720*slot,505)
		s := &f.services[slot]
		r := s.reader
		route_key(t,&f,30,1)
		first := route_read(t,&f,slot,1)
		testing.expect(t,first.count == 1 && first.events[0].sequence == 1 && first.events[0].code == 'a')
		route_accept(t,&f,WHEEL_UP)
		route_key(t,&f,28,1)
		// The only valid old receipt can settle a, even if the wheel and
		// later Enter have already been made eligible by a scene answer.
		a := route_question(t,&f)
		if seed%4 < 2 { route_finish(t,&f,&a) }
		testing.expect(t,r.pending == (3 if seed%4 < 2 else 1) && r.copied == 1)
		testing.expect(t,submit_receipt(s,{READER_VERSION,0,3,1}) == 0)
		testing.expect(t,r.pending == (3 if seed%4 < 2 else 0) && r.copied == 0)
		if seed%4 >= 2 { route_finish(t,&f,&a) }
		testing.expect(t,r.pending == 3 && r.copied == 0)
		testing.expect(t,submit_receipt(s,{READER_VERSION,0,3,3}) == abi.DENIED)
		if seed%8 < 4 {
			wheel := route_read(t,&f,slot,1)
			testing.expect(t,wheel.count == 1 && wheel.events[0].sequence == 2 && r.copied == 0)
		}
		p := route_read(t,&f,slot)
		testing.expect(t,p.count == (1 if seed%8 < 4 else 2) && r.copied == 3)
		old := Reader_Receipt{READER_VERSION,0,3,3}
		for invalid,i in ([6]Reader_Receipt{{0,0,3,3},{READER_VERSION,1,3,3},{READER_VERSION,0,3,0},
		                                    {READER_VERSION,0,4,3},{READER_VERSION,0,3,2},{READER_VERSION,0,3,1}}) {
			testing.expect(t,submit_receipt(s,invalid) == (abi.INVALID if i < 3 else abi.DENIED))
			testing.expect(t,r.pending == 3 && r.copied == 3)
		}
		testing.expect(t,submit_receipt(&f.services[1-slot],old) == abi.DENIED)
		if seed%16 < 8 {
			testing.expect(t,submit_receipt(s,old) == 0 && r.pending == 0 && r.copied == 0)
		}
		testing.expect(t,refresh_target(s,4))
		route_key(t,&f,48,1)
		q := route_read(t,&f,slot,1)
		testing.expect(t,q.count == 1 && q.events[0].code == 'b' && q.events[0].generation == 4)
		testing.expect(t,submit_receipt(s,old) == abi.DENIED && r.copied == 4 && r.pending == 4)
		testing.expect(t,submit_receipt(s,{READER_VERSION,0,4,4}) == 0 && r.pending == 0)
	}
}

@(test)
delayed_navigation_is_never_a_typing_receipt :: proc(t: ^testing.T) {
	f: Route_Trial
	route_start(t,&f)
	route_aim(t,&f,300,505)
	route_accept(t,&f,WHEEL_UP)
	s := &f.services[0]
	reader_key(s,13,false,f.clock)
	reader_key(s,SCROLL_FORWARD,false,f.clock)
	reader_key(s,'a',true,f.clock)
	a := route_question(t,&f)
	route_finish(t,&f,&a)
	p := route_read(t,&f,0)
	testing.expect(t,p.count == 3 && p.events[1].code == 13 && p.events[2].code == SCROLL_FORWARD)
	testing.expect(t,s.reader.pending == 2 && s.reader.copied == 2)
	testing.expect(t,submit_receipt(s,{READER_VERSION,0,3,3}) == abi.DENIED)
	testing.expect(t,submit_receipt(s,{READER_VERSION,0,3,2}) == 0 && s.reader.pending == 0)
}

@(test)
native_console_coordinates_survive_a_delayed_focus_press :: proc(t: ^testing.T) {
	f: Route_Trial
	route_start(t,&f)
	f.stream.window = true
	// Last content column of B in the native host mapping.
	route_report(t,&f,{3,0,1649*32767/1920},{3,1,505*32767/1080})
	testing.expect(t,f.cursor.shown.pixel == {1649,505})
	route_accept(t,&f,LEFT_PRESS)
	route_key(t,&f,28,1)
	testing.expect(t,route_read(t,&f,0).count == 0)
	a := route_question(t,&f)
	route_finish(t,&f,&a)
	testing.expect(t,f.stream.selection == 12 && !f.services[0].active && !reader_pending(&f.readers[1]))
}
