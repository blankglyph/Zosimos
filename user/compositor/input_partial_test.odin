#+build !freestanding
package compositor

import "core:testing"
import "os:abi"
import "os:protocol"
import term "os:terminal"

PARTIAL_WHEEL_DOWN :: protocol.Pointer_Change{2,protocol.POINTER_WHEEL,max(u32)}

// All entries in these terminal histories are mandatory. Compare each copy
// to the next uncombined prefix, including ties and gaps in group order.
partial_copy :: proc(t: ^testing.T, f: ^Route_Trial, slot: int, limit: u32, want: []Input_Event) -> Reader_Packet {
	p := route_read(t,f,slot,limit)
	n := min(int(limit),len(want))
	if !testing.expectf(t,int(p.count) == n,"slot=%d limit=%d last=%d count=%d want=%d",
	                    slot,limit,f.last[slot],p.count,n) { return {} }
	for r,i in p.events[:p.count] {
		e := route_sample(r)
		if !testing.expectf(t,e == want[i],"slot=%d limit=%d index=%d got=%v want=%v",slot,limit,i,e,want[i]) { return {} }
	}
	return p
}

@(test)
history_chord_between_opposite_wheels :: proc(t: ^testing.T) {
	for limit in u32(1)..=6 {
		f: Route_Trial
		route_start(t,&f)
		route_aim(t,&f,906,468) // scroll up one row
		route_report(t,&f,PARTIAL_WHEEL_DOWN,WHEEL_UP,LEFT_PRESS,{1,protocol.POINTER_LEFT+1,1},LEFT_PRESS,PARTIAL_WHEEL_DOWN)
		start := u64(f.clock)
		route_key(t,&f,42,1)
		route_key(t,&f,30,1)
		upper := u64(f.clock)
		route_key(t,&f,30,0)
		// Right yields to middle. Only the primary release commits. Even
		// after that release the remaining button still excludes the wheel.
		route_report(t,&f,{1,protocol.POINTER_LEFT+2,1},{1,protocol.POINTER_LEFT+1,0},WHEEL_UP,
		             LEFT_RELEASE,PARTIAL_WHEEL_DOWN,{1,protocol.POINTER_LEFT+2,0})
		up := u64(f.clock)
		route_report(t,&f,LEFT_RELEASE,PARTIAL_WHEEL_DOWN,WHEEL_UP)
		end := u64(f.clock)
		route_key(t,&f,42,0)
		route_key(t,&f,30,1)
		lower := u64(f.clock)
		route_key(t,&f,30,0)

		raw := [?]Input_Event{
			{kind=.Wheel,code=8,point={0,-1},generation=1,mapping=11,sequence=1,time_ns=start},
			{kind=.Wheel,code=8,point={0,1},generation=1,mapping=11,sequence=2,time_ns=start},
			{kind=.Button_Down,code=protocol.POINTER_LEFT,point={636,100},generation=1,mapping=11,sequence=3,time_ns=start},
			{kind=.Key_Down,code='A',generation=3,sequence=4,time_ns=upper},
			{kind=.Button_Up,code=protocol.POINTER_LEFT,point={636,100},generation=1,mapping=11,sequence=5,time_ns=up},
			{kind=.Wheel,code=8,point={0,-1},generation=1,mapping=11,sequence=6,time_ns=end},
			{kind=.Wheel,code=8,point={0,1},generation=1,mapping=11,sequence=7,time_ns=end},
			{kind=.Key_Down,code='a',generation=3,sequence=8,time_ns=lower},
		}
		// At the live edge -1,+1 cannot be replaced by their sum.
		back := [len(raw)]int{0,1,1,1,2,1,2,2}
		doc := term.Text_Buffer{rows=8,row=7,history={enabled=true,count=40}}
		track: Track_Gesture
		for at := 0; at < len(raw); at += int(limit) {
			p := partial_copy(t,&f,0,limit,raw[at:])
			if p.count == 0 { return }
			// A trailing wheel or release cannot become a typing receipt.
			last := at+int(p.count)
			copied := u64(8 if last == 8 else (4 if last >= 4 else 0))
			testing.expectf(t,f.readers[0].copied == copied,"limit=%d through=%d want copied=%d",limit,last,copied)
			for r,i in p.events[:p.count] {
				#partial switch Event_Kind(r.kind) {
				case .Wheel:
					_ = navigate_history(&track,&doc,int(r.y))
				case .Button_Down,.Button_Up:
					_ = track_event(&track,&doc,r)
				}
				testing.expectf(t,doc.history.back == back[at+i],"limit=%d seq=%d back=%d want=%d",
				                limit,r.sequence,doc.history.back,back[at+i])
			}
		}
		testing.expect(t,track.button.held == {} && f.stream.buttons == {} && !f.readers[0].box.held)
		testing.expect(t,f.order.last == len(raw) && route_read(t,&f,0).count == 0 && route_read(t,&f,1).count == 0)
	}
}

@(test)
history_interrupt_between_partial_copies :: proc(t: ^testing.T) {
	for stop_keys in ([2]bool{false,true}) {
		for limit in u32(1)..=6 {
			f: Route_Trial
			route_start(t,&f)
			route_aim(t,&f,1020,505)
			keys, wheel := &f.services[0], &f.services[1]
			// One keyboard owner, one independent scroll recipient. Release
			// left Shift while right Shift is still held, then release both.
			letters := [7]u16{'a','A','A','A','a','A',13}
			deltas := [7]i64{1,-1,-1,1,-1,1,-1}
			text, rows: [7]Input_Event
			for code,i in letters {
				switch i {
				case 1,5: route_key(t,&f,42,1)
				case 2: route_key(t,&f,54,1)
				case 3: route_key(t,&f,42,0)
				case 4: route_key(t,&f,54,0)
				}
				key := u16(28 if i == 6 else 30)
				route_key(t,&f,key,1)
				text[i] = {kind=.Key_Down,code=code,generation=3,sequence=u64(2*i+1),time_ns=u64(f.clock)}
				route_key(t,&f,key,0)
				route_report(t,&f,WHEEL_UP if deltas[i] > 0 else PARTIAL_WHEEL_DOWN)
				rows[i] = {kind=.Wheel,code=8,point={0,deltas[i]},generation=1,mapping=12,
				           sequence=u64(2*i+2),time_ns=u64(f.clock)}
			}

			// Both readers have a copied prefix and an unread suffix. Delay
			// the first receipt until after the interruption.
			other := 7-limit
			a := partial_copy(t,&f,0,limit,text[:])
			b := partial_copy(t,&f,1,other,rows[:])
			if a.count != limit || b.count != other { return }
			prefix := Reader_Receipt{READER_VERSION,0,3,text[limit-1].sequence}
			enter := Reader_Receipt{READER_VERSION,0,3,13}
			testing.expect(t,keys.reader.pending == 13 && keys.reader.copied == prefix.sequence)
			testing.expect(t,submit_receipt(wheel,prefix) == abi.DENIED && submit_receipt(keys,enter) == abi.DENIED)
			interrupted := keys if stop_keys else wheel
			old := route_request(interrupted,1)
			if stop_keys {
				testing.expect(t,refresh_target(keys,4))
			} else {
				cancel_reader_pointer(wheel)
			}
			for r in a.events[:a.count] { testing.expect(t,event_current(&keys.reader.box,route_sample(r)) == !stop_keys) }
			for r in b.events[:b.count] { testing.expect(t,event_current(&wheel.reader.box,route_sample(r)) == stop_keys) }

			if stop_keys {
				testing.expect(t,submit_receipt(keys,prefix) == abi.DENIED && !unsettled_typing(keys.reader))
				_ = partial_copy(t,&f,1,limit,rows[other:])
			} else {
				testing.expect(t,submit_receipt(keys,prefix) == 0)
				testing.expectf(t,keys.reader.pending == 13 && unsettled_typing(keys.reader),
				                "prefix=%d settled unread Enter",prefix.sequence)
				testing.expectf(t,submit_receipt(keys,prefix) == abi.DENIED,"accepted duplicate prefix=%d",prefix.sequence)
				_ = partial_copy(t,&f,0,other,text[limit:])
				testing.expect(t,unsettled_typing(keys.reader) && submit_receipt(keys,enter) == 0)
			}
			testing.expect(t,submit_receipt(keys,enter) == abi.DENIED && !unsettled_typing(keys.reader))
			testing.expect(t,wheel.reader.copied == 0 && !unsettled_typing(wheel.reader))

			// A stale request must not consume the first new event. Only a
			// keyboard refresh drops the still-held Shift.
			route_key(t,&f,48,1)
			fresh := Input_Event{kind=.Key_Down,code='b' if stop_keys else 'B',generation=3+u64(stop_keys),
			                     sequence=15,time_ns=u64(f.clock)}
			route_key(t,&f,48,0)
			route_key(t,&f,42,0)
			route_report(t,&f,WHEEL_UP)
			next := Input_Event{kind=.Wheel,code=8,point={0,1},generation=1+u64(!stop_keys),mapping=12,
			                    sequence=16,time_ns=u64(f.clock)}
			m: abi.Message
			testing.expect(t,interrupted.changed)
			_ = observe_input(interrupted)
			testing.expectf(t,route_reply(interrupted,old,&m) == abi.DENIED,"stale request accepted keys=%t limit=%d",stop_keys,limit)
			_ = partial_copy(t,&f,0,6,[]Input_Event{fresh})
			_ = partial_copy(t,&f,1,6,[]Input_Event{next})
			testing.expect(t,submit_receipt(keys,prefix) == abi.DENIED && submit_receipt(keys,enter) == abi.DENIED)
			receipt := Reader_Receipt{READER_VERSION,0,fresh.generation,15}
			testing.expect(t,submit_receipt(keys,receipt) == 0 && submit_receipt(keys,receipt) == abi.DENIED)
			testing.expect(t,!unsettled_typing(keys.reader) && f.order.last == 16)
			testing.expect(t,route_read(t,&f,0).count == 0 && route_read(t,&f,1).count == 0)
		}
	}
}

// Raw modifiers exist on diagnostic routes. The terminal sees translated
// keys instead. Another reader's wheel is a group order boundary even
// between two otherwise compatible relative movements.
@(test)
history_modifier_cancel_keeps_peer_turn :: proc(t: ^testing.T) {
	raw := [?]Input_Event{
		trace_sample(.Key_Down,42,{},1),
		trace_sample(.Relative,1,{2,0},2),
		trace_sample(.Relative,1,{3,0},3),
		trace_sample(.Wheel,8,{0,1},3),
		trace_sample(.Relative,1,{1,0},3),
		trace_sample(.Key_Up,42,{},4),
		trace_sample(.Relative,1,{1,0},5),
		trace_sample(.Wheel,8,{0,-1},6),
		trace_sample(.Relative,1,{-2,0},7),
		trace_sample(.Relative,1,{1,0},8),
	}
	model: [2]History_Model
	steps: [2][len(raw)]History_Step
	count: [2]int
	for &e,i in raw {
		slot := int(e.kind == .Wheel)
		e.modifiers = u16(i < 5 && slot == 0)
		want := e
		want.sequence = u64(i+1)
		s := history_step(&model[slot],slot,want)
		if i == 2 { s.required = true } // last contribution before the peer's first wheel
		steps[slot][count[slot]] = s
		count[slot] += 1
	}

	for limit in 1..=6 {
		for cancel in ([2]bool{false,true}) {
			box := [2]Event_Inbox{test_inbox(t),test_inbox(t,false)}
			order: Event_Order
			for e in raw {
				rc := admit_event(&order,&box[int(e.kind == .Wheel)],e)
				testing.expect(t,rc == .Queued || rc == .Combined)
			}
			a := History_Check{steps=steps[0][:count[0]]}
			b := History_Check{steps=steps[1][:count[1]]}
			batch: [6]Input_Event
			peer: [1]Input_Event
			testing.expect(t,read_events(&box[1],peer[:]) == 1 && history_check(&b,1,peer[0]) == .OK)
			n := read_events(&box[0],batch[:limit])
			testing.expect(t,n == limit)
			for e in batch[:n] {
				err := history_check(&a,0,e)
				if !testing.expectf(t,err == .OK,"limit=%d prefix=%d mismatch=%v got=%v",limit,a.at,err,e) { return }
			}
			if cancel {
				cancel_events(&box[0],.Keys)
				testing.expect(t,pointer_status(&box[0]) == {})
			}
			for e in batch[:n] {
				testing.expectf(t,event_current(&box[0],e) == !cancel,"limit=%d cancel=%t stale seq=%d",limit,cancel,e.sequence)
			}
			testing.expect(t,event_current(&box[1],peer[0]))
			testing.expect(t,read_events(&box[1],peer[:]) == 1 && history_check(&b,1,peer[0]) == .OK)
			testing.expect(t,history_done(b) == .OK && read_events(&box[1],peer[:]) == 0)
			for {
				m := read_events(&box[0],batch[:limit])
				if m == 0 { break }
				if !testing.expectf(t,!cancel,"limit=%d replayed cancelled suffix %v",limit,batch[0]) { return }
				for e in batch[:m] {
					if !testing.expect_value(t,history_check(&a,0,e),.OK) { return }
				}
			}
			if !cancel { testing.expect_value(t,history_done(a),.OK) }
		}
	}
}
