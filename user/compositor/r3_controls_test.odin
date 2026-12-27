#+build !freestanding
package compositor

import "core:testing"
import "os:abi"
import "os:protocol"

// Exercise the actual paired service above the queue. Control inputs in
// the allocation sweep are explicit invalidations, not a keyboard model.
@(test)
r3_protected_controls_at_full_mixed_capacity :: proc(t: ^testing.T) {
	for escape in ([2]bool{true,false}) {
		order: Event_Order
		r := Reader{order=&order,scroll=true}
		s := Input_Service{reader=&r,active=true,focused=true,generation=1}
		route_pointer(&s,{kind=.Button_Down,code=protocol.POINTER_LEFT,time_ns=1,mapping=11})
		for i in 1..<EVENT_FLOOR+EVENT_BURST-EDGE_RESERVE {
			route_pointer(&s,{kind=.Absolute,code=protocol.POINTER_LEFT,time_ns=u64(i+1),
			                  mapping=11,point={i64(i),0}})
		}
		for i in 0..<EVENT_FLOOR { reader_key(&s,'a',false,100+i) }
		testing.expect(t,r.box.edges == EDGE_RESERVE)
		for i in 0..<EDGE_RESERVE {
			kind := Event_Kind.Button_Up if i%2 == 0 else Event_Kind.Button_Down
			route_pointer(&s,{kind=kind,code=protocol.POINTER_LEFT,time_ns=u64(200+i),mapping=11})
		}
		testing.expect(t,r.box.held && r.box.edges == 0 && r.box.queues[.Pointer].count == 64 &&
		                 r.box.queues[.Keys].count == 32 && !s.lost)
		observe_input(&s)
		before := order.last
		if escape {
			input_key(&s,{1,{1,1}},300)
			testing.expect(t,s.changed && s.active && !s.lost && !r.box.held && pointer_status(&r.box) == {})
			testing.expect(t,r.box.queues[.Keys].count == 32 && r.box.queues[.Pointer].count == 0)
			testing.expect(t,order.last == before && s.due == 0)
		} else {
			input_key(&s,{1,{29,1}},300)
			input_key(&s,{1,{46,1}},301)
			testing.expect(t,s.changed && observe_input(&s).cancel == 1 && observe_input(&s).cancel == 0)
			testing.expect(t,r.box.queues[.Keys].count+r.box.queues[.Pointer].count == EVENT_CAPACITY)
			input_key(&s,{1,{27,1}},302)
			testing.expect(t,next_shortcut(&s) == .Toggle_Focus && s.changed && !reader_pending(&r))
			testing.expect(t,!s.active && !s.lost && order.last == before)
		}
	}
}

@(test)
r3_paired_loss_discards_pending_enter_and_requires_fresh_input :: proc(t: ^testing.T) {
	order: Event_Order
	r := Reader{order=&order,scroll=true}
	s := Input_Service{reader=&r,active=true,focused=true,generation=1}
	reader_wheel(&s,11,1,1)
	reader_key(&s,13,false,2)
	for i in 1..<EVENT_FLOOR+EVENT_BURST { reader_key(&s,'x',false,2+i) }
	testing.expect(t,!s.lost && r.box.queues[.Pointer].count == 1)
	reader_key(&s,'y',false,99)
	testing.expect(t,s.lost && !s.active && s.changed && !reader_pending(&r))
	testing.expect(t,next_shortcut(&s) == .Input_Lost && observe_input(&s).lost == 1)
	testing.expect(t,bind_input(&s,2,true) && !s.active && s.lost)
	input_key(&s,{2,{29,1}},100)
	input_key(&s,{2,{27,1}},101)
	testing.expect(t,next_shortcut(&s) == .Toggle_Focus && bind_input(&s,3,true))
	testing.expect(t,observe_input(&s).active == 1 && !s.lost)
	input_key(&s,{1,{28,1}},102)
	testing.expect(t,!reader_pending(&r))
	input_key(&s,{3,{30,1}},103)
	m: abi.Message
	for generation in ([2]u64{1,3}) {
		req := Reader_Request{READER_VERSION,6,generation,0,0}
		bytes := transmute([size_of(req)]u8)req
		copy(m.bytes[:],bytes[:])
		rc := reader_reply(&s,&m,size_of(req))
		if generation == 1 { testing.expect(t,rc == abi.DENIED && reader_pending(&r)); continue }
		packet: Reader_Packet
		testing.expect(t,rc == 0 && decode_reader(req,0,&m,&packet) && packet.count == 1 &&
		                 packet.events[0].code == 'a' && !reader_pending(&r))
	}
}
