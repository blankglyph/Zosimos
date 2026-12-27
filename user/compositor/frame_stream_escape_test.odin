#+build !freestanding
package compositor

import "core:testing"
import "os:protocol"

// More Escape cases for the live question, receipt and Frame_Stream. The
// scene's own caller is not written yet, so stream_turn stands in for it. It
// drops the hold on a reset and on any answer that did not succeed.
Stream_Event :: enum { Nothing, Refresh, Start, Expiry, No_Reply }

stream_turn :: proc(t: ^testing.T, x: ^Frame_Trial, event := Stream_Event.Nothing, loc := #caller_location) -> Point_Question {
	f, b, s := &x.r, &x.b, &x.s
	q: Point_Question
	a: Point_Answer
	rc: Point_Receipt
	testing.expect(t,ask_scene(&f.stream,&f.group,f.clock,&q),loc=loc)
	if q.reset != 0 { frame_boundary(s,&q,0,&b.g); withdraw_frame(s,&b.g) }
	testing.expect(t,resolve_points(&f.cursor,{1920,1080},&f.scene,7,&q,&a),loc=loc)
	reader := &f.services[f.group.selected]
	now := f.clock+1
	#partial switch event {
	case .Refresh: testing.expect(t,refresh_target(reader,reader.generation+1),loc=loc)
	case .Start: testing.expect(t,start_target(reader,reader.generation+1,false),loc=loc)
	case .Expiry: now = f.stream.deadline
	}
	done := finish_points(&f.stream,&f.group,&a,now,&rc)
	testing.expect(t,done == (event != .Expiry),loc=loc)
	f.cursor.shown = f.cursor.last
	if !done || event == .No_Reply {
		lose_frame_turn(s,&q,&b.g)
		if !done { withdraw_points(&f.stream) }
		return q
	}
	for i in 0..=int(q.count) {
		frame_boundary(s,&q,i,&b.g)
		if i == int(q.count) { break }
		e, ok := frame_sample(s,&q,&a,rc,i)
		if !ok { continue }
		b.target.input = s.interval
		frame_event(&s.input,e,b.target,&b.ws,&b.scene,nil,nil,&b.g)
	}
	return q
}

stream_more :: proc(t: ^testing.T, x: ^Frame_Trial) -> bool {
	return point_ready(&x.r.stream) && x.r.stream.ticket < 100 && !testing.failed(t)
}

// Offered once or not at all.
stream_settled :: proc(t: ^testing.T, x: ^Frame_Trial, width: u32, loc := #caller_location) {
	g := &x.b.g
	testing.expect_value(t,g.desired.width,width,loc=loc)
	testing.expect(t,x.s.input.drag == {} && !g.dragging && !x.s.down && !x.r.stream.buttons[0] && !point_ready(&x.r.stream),loc=loc)
	offer, sent := next_geometry(g,{g.last_offer+1,true,false})
	testing.expect(t,sent == (width != g.confirmed.width) && (!sent || offer.area.width == width),loc=loc)
	_, more := next_geometry(g,{g.last_offer+1,true,true})
	testing.expect(t,!more,loc=loc)
}

// Two quick resizes with Escapes at any set of places, collected at any set
// of points. All times are equal. The second press counts only if the cursor
// was last shown at the edge, and only after the first resize was cancelled.
stream_schedules :: proc(t: ^testing.T, only: bit_set[0..=7]) {
	samples := [7]protocol.Pointer_Change{LEFT_PRESS,route_axis(0,243),LEFT_RELEASE,route_axis(0,223),LEFT_PRESS,route_axis(0,228),LEFT_RELEASE}
	at := [8]int{223,223,243,243,223,223,228,228} // After n samples.
	x: Frame_Trial
	frame_trial(t,&x)
	start := x // Restored in place, so its own slices stay valid.
	for before in ([2]bool{false,true}) {
		for escapes in 0..<1<<8 {
			chosen := transmute(bit_set[0..=7])u8(escapes)
			if chosen-only != {} { continue }
			for cuts in 0..<1<<6 {
				x = start
				taken, shown := 0,0
				collect :: proc(t: ^testing.T, x: ^Frame_Trial, taken, shown: ^int) {
					for stream_more(t,x) {
						if taken^ < 5 { shown^ = taken^ }
						q := stream_turn(t,x)
						taken^ += int(q.count)
					}
				}
				for i in 0..=len(samples) {
					cut := i > 0 && i < 7 && cuts&(1<<uint(i-1)) != 0
					if cut && before { collect(t,&x,&taken,&shown) }
					if i in chosen { escape_press(t,&x.r); x.r.clock = start.r.clock }
					if cut && !before { collect(t,&x,&taken,&shown) }
					if i < len(samples) { route_accept(t,&x.r,samples[i]); x.r.clock = start.r.clock }
				}
				collect(t,&x,&taken,&shown)
				want := u32(140)
				if 1 in chosen || 2 in chosen { want = 125 if at[shown] == 223 && 5 not_in chosen && 6 not_in chosen else 120 }
				testing.expect(t,taken == 7)
				stream_settled(t,&x,want)
				if testing.failed(t) {
					testing.expectf(t,false,"Escape at %v, cuts %6b, before %v",chosen,cuts,before)
					return
				}
			}
		}
	}
}

// Escape only while the button is down, for either resize or both.
@(test)
live_escapes_cancel_the_hold_they_followed :: proc(t: ^testing.T) {
	stream_schedules(t,{1,2})
}

// Escape after a release belongs to the terminal and changes no window.
@(test)
live_escape_after_a_release_keeps_the_finished_resize :: proc(t: ^testing.T) {
	stream_schedules(t,{0,3,4,7})
}

// Cancelling the second press must not take back the first, finished resize.
@(test)
live_escape_on_the_next_press_keeps_the_finished_resize :: proc(t: ^testing.T) {
	stream_schedules(t,{5,6})
}

// The window already has the keyboard. Its program may read at any moment.
@(test)
live_reader_changes_never_refuse_a_focused_frame_press :: proc(t: ^testing.T) {
	for event in ([]Stream_Event{.Refresh,.Start}) {
		for turn in 0..<3 {
			x: Frame_Trial
			frame_trial(t,&x)
			for i in 0..<3 {
				switch i {
				case 0: route_accept(t,&x.r,LEFT_PRESS)
				case 1: route_accept(t,&x.r,route_axis(0,233))
				case 2: route_accept(t,&x.r,route_axis(0,228),LEFT_RELEASE)
				}
				stream_turn(t,&x,event if i == turn else .Nothing)
			}
			stream_settled(t,&x,125)
		}
	}
}

// Escape takes no slot, so a full queue cannot refuse it.
@(test)
live_full_queue_still_takes_escape :: proc(t: ^testing.T) {
	for place in 0..=64 {
		x: Frame_Trial
		frame_trial(t,&x)
		route_accept(t,&x.r,LEFT_PRESS,route_axis(0,243))
		stream_turn(t,&x)
		for i in 0..=64 {
			if i == place { escape_press(t,&x.r) }
			if i < 64 { route_accept(t,&x.r,route_axis(0,230+i%7)) }
		}
		testing.expect(t,x.r.stream.count == 64)
		for stream_more(t,&x) { stream_turn(t,&x) }
		route_accept(t,&x.r,LEFT_RELEASE)
		stream_turn(t,&x)
		stream_settled(t,&x,120)
		testing.expect(t,route_read(t,&x.r,1).count == 0)
	}
}

// 140 is on screen when Escape and the loss
// of its question coincide. Restore the origin without replaying the press.
@(test)
live_loss_preserves_a_waiting_escape :: proc(t: ^testing.T) {
	Loss :: enum { Uncollected, Expiry, No_Reply }
	for loss in Loss {
		x: Frame_Trial
		frame_trial(t,&x)
		route_accept(t,&x.r,LEFT_PRESS,route_axis(0,243))
		stream_turn(t,&x)
		_, ticket := drag_submit(t,&x.b,1)
		testing.expect(t,finish_geometry(&x.b.g,ticket,true))
		escape_press(t,&x.r)
		switch loss {
		case .Uncollected: withdraw_points(&x.r.stream)
		case .Expiry: stream_turn(t,&x,.Expiry)
		case .No_Reply: stream_turn(t,&x,.No_Reply)
		}
		for stream_more(t,&x) { stream_turn(t,&x) }
		testing.expect(t,x.b.g.desired.width == 120 && !x.b.g.dragging && x.s.input.drag == {})
	}
}
