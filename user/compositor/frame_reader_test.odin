#+build !freestanding
package compositor

import "core:testing"
import "os:protocol"

// Escape while a press still waits for the scene's answer. The reader may
// change in between. Only the answer tells if the frame took the press.
Press_Spot :: enum { Frame, Content, Peer_Frame, Peer_Content, Nothing }
SPOTS :: [Press_Spot][2]int{.Frame={223,87},.Content={150,160},.Peer_Frame={300,70},.Peer_Content={300,130},.Nothing={20,20}}
Reader_Change :: enum { None, Refresh, Start, Escaped }

escape_trial :: proc(t: ^testing.T, x: ^Frame_Trial, spot: Press_Spot) {
	frame_trial(t,x)
	spots := SPOTS
	route_aim(t,&x.r,spots[spot].x,spots[spot].y)
}

reader_changes :: proc(t: ^testing.T, x: ^Frame_Trial, change: Reader_Change) {
	s := &x.r.services[x.r.group.selected]
	switch change {
	case .None:
	case .Refresh: testing.expect(t,refresh_target(s,s.generation+1))
	case .Start: testing.expect(t,start_target(s,s.generation+1,false))
	case .Escaped: escape_press(t,&x.r) // The first one cancels the click itself.
	}
}

type_key :: proc(t: ^testing.T, x: ^Frame_Trial, code: u16) {
	route_key(t,&x.r,code,1)
	route_key(t,&x.r,code,0)
}

// Everything the terminal can read now, in order.
typed_now :: proc(t: ^testing.T, x: ^Frame_Trial, want: ..u16, loc := #caller_location) {
	got := route_read(t,&x.r,1)
	testing.expect_value(t,int(got.count),len(want),loc=loc)
	for code,i in want { if i < int(got.count) { testing.expect_value(t,got.events[i].code,code,loc=loc) } }
	testing.expect(t,route_read(t,&x.r,0).count == 0,loc=loc)
}

ESC :: u16(protocol.KEY_ESCAPE)

// The frame keeps its Escape. Any other press gives it back to the terminal
// ahead of the keys typed after it, including Enter.
@(test)
escape_waits_for_an_undecided_press :: proc(t: ^testing.T) {
	for spot in Press_Spot {
		for change in Reader_Change {
			for asked in ([2]bool{false,true}) {
				x: Frame_Trial
				escape_trial(t,&x,spot)
				spots := SPOTS
				route_accept(t,&x.r,LEFT_PRESS,route_axis(0,spots[spot].x+20))
				q: Point_Question
				a: Point_Answer
				rc: Point_Receipt
				typing :: proc(t: ^testing.T, x: ^Frame_Trial, change: Reader_Change) {
					reader_changes(t,x,change)
					escape_press(t,&x.r)
					type_key(t,x,30)
					type_key(t,x,28)
					if change == .None { typed_now(t,x,'a',13) } else { typed_now(t,x) }
				}
				if !asked { typing(t,&x,change) }
				testing.expect(t,ask_scene(&x.r.stream,&x.r.group,x.r.clock,&q))
				testing.expect(t,resolve_points(&x.r.cursor,{1920,1080},&x.r.scene,7,&q,&a))
				if asked { typing(t,&x,change) }
				testing.expect(t,finish_points(&x.r.stream,&x.r.group,&a,x.r.clock+1,&rc))
				testing.expect(t,(rc.frames == 1) == (spot == .Frame) && x.r.stream.frame_down == (spot == .Frame))
				if change == .None { typed_now(t,&x) }
				else if spot == .Frame { typed_now(t,&x,'a',13) }
				else { typed_now(t,&x,ESC,'a',13) }
				s := &x.r.services[1]
				testing.expect(t,s.active && !s.lost && s.action == .None && s.reader.wait == {} && x.r.stream.selection == 0)
				// The button is still down. From here on the answer is known.
				escape_press(t,&x.r)
				if spot == .Frame { typed_now(t,&x) } else { typed_now(t,&x,ESC) }
				route_accept(t,&x.r,LEFT_RELEASE)
				escape_press(t,&x.r)
				typed_now(t,&x,ESC)
				if testing.failed(t) {
					testing.expectf(t,false,"%v %v asked=%v",spot,change,asked)
					return
				}
			}
		}
	}
}

// Each hold cancels, whichever reader is current, and no Escape typed with
// the button on the frame ever reaches a terminal. All times are equal.
@(test)
a_new_reader_never_takes_a_frame_escape :: proc(t: ^testing.T) {
	samples := [7]protocol.Pointer_Change{LEFT_PRESS,route_axis(0,243),LEFT_RELEASE,route_axis(0,223),LEFT_PRESS,route_axis(0,228),LEFT_RELEASE}
	at := [8]int{223,223,243,243,223,223,228,228}
	x: Frame_Trial
	frame_trial(t,&x)
	start := x
	for change in ([2]Reader_Change{.Refresh,.Start}) {
		for change_at in 0..=7 {
			for first in 0..=7 {
				for second in first..=7 {
					for cuts in 0..<1<<6 {
						x = start
						taken, shown, typed := 0,0,0
						for i in 0..=7 {
							if i > 0 && i < 7 && cuts&(1<<uint(i-1)) != 0 {
								for stream_more(t,&x) {
									if taken < 5 { shown = taken }
									q := stream_turn(t,&x)
									taken += int(q.count)
								}
							}
							if i == change_at { reader_changes(t,&x,change) }
							if i == first { escape_press(t,&x.r) }
							if i == second { escape_press(t,&x.r) }
							x.r.clock = start.r.clock
							typed += int(route_read(t,&x.r,1).count)
							if i < 7 { route_accept(t,&x.r,samples[i]); x.r.clock = start.r.clock }
						}
						for stream_more(t,&x) {
							if taken < 5 { shown = taken }
							q := stream_turn(t,&x)
							taken += int(q.count)
						}
						typed += int(route_read(t,&x.r,1).count)
						chosen := bit_set[0..=7]{first,second}
						want := u32(140)
						if 1 in chosen || 2 in chosen { want = 125 if at[shown] == 223 && 5 not_in chosen && 6 not_in chosen else 120 }
						// The scene refuses a press where the cursor was not yet
						// shown. The terminal may have the Escape after that one.
						up := bit_set[0..=7]{0,3,4,7} if at[shown] == 223 else {0,3,4,5,6,7}
						most := int(first in up)+int(second in up)
						testing.expect(t,taken == 7 && typed <= most)
						stream_settled(t,&x,want)
						if testing.failed(t) {
							testing.expectf(t,false,"%v at %d, Escape at %d and %d, cuts %6b, typed %d of %d",change,change_at,first,second,cuts,typed,most)
							return
						}
					}
				}
			}
		}
	}
}

// Once a press has its answer, only the frame keeps Escape.
@(test)
escape_after_the_answer_depends_on_what_was_pressed :: proc(t: ^testing.T) {
	for spot in Press_Spot {
		for change in ([3]Reader_Change{.None,.Refresh,.Start}) {
			x: Frame_Trial
			escape_trial(t,&x,spot)
			route_accept(t,&x.r,LEFT_PRESS)
			if spot != .Frame && spot != .Nothing && change != .None {
				// Refused, because the reader changed before the answer.
				reader_changes(t,&x,change)
				stream_turn(t,&x)
			} else {
				stream_turn(t,&x)
				if x.r.services[1].action == .Point_Window { continue } // A peer was selected.
				reader_changes(t,&x,change)
			}
			escape_press(t,&x.r)
			if spot == .Frame { typed_now(t,&x) } else { typed_now(t,&x,ESC) }
			testing.expect(t,x.r.stream.escape_tail == (spot == .Frame))
			if testing.failed(t) { testing.expectf(t,false,"%v %v",spot,change); return }
		}
	}
	// A held scrollbar still loses its hold to Escape. A new reader already did that.
	for change in ([2]Reader_Change{.None,.Refresh}) {
		f: Route_Trial
		route_start(t,&f)
		route_aim(t,&f,270+636,368+200)
		route_report(t,&f,LEFT_PRESS)
		testing.expect(t,f.readers[0].box.held && f.stream.primary && !f.stream.frame_down)
		if change == .Refresh { testing.expect(t,refresh_target(&f.services[0],4)) }
		escape_press(t,&f)
		got := route_read(t,&f,0)
		testing.expect(t,!f.readers[0].box.held && !f.stream.escape_tail && got.count == u32(change == .Refresh))
	}
}

// Enter already waits for the wheel behind the press. Escape and the next
// key keep their places behind it, whoever gets the Escape.
@(test)
escape_keeps_its_place_among_waiting_keys :: proc(t: ^testing.T) {
	for spot in ([2]Press_Spot{.Frame,.Content}) {
		for turns in 1..=2 {
			x: Frame_Trial
			escape_trial(t,&x,spot)
			route_accept(t,&x.r,LEFT_PRESS)
			reader_changes(t,&x,.Refresh)
			if turns == 2 { for i in 0..<5 { route_accept(t,&x.r,route_axis(1,88+i)) } }
			route_accept(t,&x.r,WHEEL_UP)
			type_key(t,&x,30)
			typed_now(t,&x,'a')
			type_key(t,&x,28)
			type_key(t,&x,48)
			escape_press(t,&x.r)
			type_key(t,&x,46)
			escape_press(t,&x.r)
			typed_now(t,&x)
			stream_turn(t,&x)
			if turns == 2 { typed_now(t,&x); stream_turn(t,&x) }
			if spot == .Frame { typed_now(t,&x,13,'b','c') } else { typed_now(t,&x,13,'b',ESC,'c',ESC) }
			testing.expect(t,x.r.readers[1].wait == {})
		}
	}
}

// Without an answer Escape is used up, as it is with an unchanged reader.
// Later typing and a fresh resize need no recovery of their own.
@(test)
a_lost_press_never_leaves_escape_behind :: proc(t: ^testing.T) {
	for spot in ([2]Press_Spot{.Frame,.Content}) {
		for change in Reader_Change {
			x: Frame_Trial
			escape_trial(t,&x,spot)
			route_accept(t,&x.r,LEFT_PRESS)
			reader_changes(t,&x,change)
			escape_press(t,&x.r)
			type_key(t,&x,30)
			// What the input service does when a question expires.
			for &s in x.r.services { cancel_reader_pointer(&s) }
			withdraw_points(&x.r.stream)
			typed_now(t,&x,'a')
			s := &x.r.services[1]
			testing.expect(t,s.active && !s.lost && s.reader.wait == {} && s.reader.box.queues[.Keys].count == 0)
			escape_press(t,&x.r)
			typed_now(t,&x,ESC)
			for stream_more(t,&x) { stream_turn(t,&x) }
			route_aim(t,&x.r,223,87)
			for sample in ([]protocol.Pointer_Change{LEFT_PRESS,route_axis(0,228),LEFT_RELEASE}) {
				route_accept(t,&x.r,sample)
				stream_turn(t,&x)
			}
			stream_settled(t,&x,125)
		}
	}
}

// A stopped reader takes no key, but the frame still hears the Escape.
@(test)
escape_reaches_the_frame_while_the_reader_is_paused :: proc(t: ^testing.T) {
	for resume in ([2]bool{false,true}) {
		x: Frame_Trial
		frame_trial(t,&x)
		s := &x.r.services[1]
		route_accept(t,&x.r,LEFT_PRESS,route_axis(0,243))
		pause_target(s)
		escape_press(t,&x.r)
		if resume { testing.expect(t,start_target(s,s.generation+1,false)) }
		stream_turn(t,&x)
		route_accept(t,&x.r,LEFT_RELEASE)
		stream_turn(t,&x)
		testing.expect(t,x.r.readers[1].wait == {} && x.r.readers[1].box.queues[.Keys].count == 0)
		stream_settled(t,&x,120)
	}
}

// Compare the queue with a plain list after dropping waiting keys anywhere.
@(test)
dropping_waiting_keys_preserves_the_rest :: proc(t: ^testing.T) {
	for ready in 0..=2 {
		for mask in 0..<1<<5 {
			order: Event_Order
			box: Event_Inbox
			testing.expect(t,bind_events(&box,.Keys,3))
			want: [8]u16
			n := 0
			put :: proc(t: ^testing.T, order: ^Event_Order, box: ^Event_Inbox, code: u16, point: u8) {
				testing.expect(t,admit_event(order,box,{kind=.Key_Down,code=code,generation=3,time_ns=1,after_point=point}) == .Queued)
			}
			for i in 0..<ready { put(t,&order,&box,ESC,0); want[n] = ESC; n += 1 }
			for i in 0..<5 {
				code := ESC if mask&(1<<uint(i)) != 0 else u16('a'+i)
				put(t,&order,&box,code,1)
				if code != ESC { want[n] = code; n += 1 }
			}
			drop_waiting(&box,ESC)
			r := Reader{order=&order,box=box}
			testing.expect(t,r.box.queues[.Keys].count == n && release_keys(&r,1))
			put(t,&order,&r.box,'z',0)
			want[n] = 'z'
			got: [8]Input_Event
			testing.expect(t,read_events(&r.box,got[:]) == n+1)
			for code,i in want[:n+1] { testing.expect(t,got[i].code == code && got[i].sequence == u64(i+1)) }
			free := 0
			for slot := r.box.free; slot != 0; slot = r.box.next[slot-1] { free += 1 }
			testing.expect(t,free == int(r.box.used) && r.box.queues[.Keys].tail == 0)
		}
	}
}
