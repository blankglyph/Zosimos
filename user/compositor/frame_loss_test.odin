#+build !freestanding
package compositor

import "core:testing"
import "os:protocol"

// The scene can tell a loss only by the next question. An Escape before the
// first sample there must be for the hold it still has, and nothing newer.
loss_hold :: proc(t: ^testing.T, x: ^Frame_Trial) {
	frame_trial(t,x)
	route_accept(t,&x.r,LEFT_PRESS,route_axis(0,243))
	stream_turn(t,x)
	_, ticket := drag_submit(t,&x.b,1)
	testing.expect(t,finish_geometry(&x.b.g,ticket,true) && x.b.g.dragging)
}

// The question leaves the service and never arrives. It expires there.
loss_question :: proc(t: ^testing.T, x: ^Frame_Trial) -> Point_Question {
	q: Point_Question
	testing.expect(t,ask_scene(&x.r.stream,&x.r.group,x.r.clock,&q))
	withdraw_points(&x.r.stream)
	return q
}

loss_end :: proc(t: ^testing.T, x: ^Frame_Trial, width: u32, loc := #caller_location) {
	for stream_more(t,x) { stream_turn(t,x) }
	testing.expect_value(t,x.b.g.desired.width,width,loc=loc)
	testing.expect(t,!x.b.g.dragging && x.s.input.drag == {},loc=loc)
}

// Escape for a press made after the loss must not undo the older resize.
@(test)
a_second_loss_never_moves_a_fresh_escape_to_the_old_hold :: proc(t: ^testing.T) {
	for release in ([2]bool{false,true}) {
		for asked in ([2]bool{false,true}) {
			x: Frame_Trial
			loss_hold(t,&x)
			withdraw_points(&x.r.stream)
			if release { route_accept(t,&x.r,LEFT_RELEASE) }
			route_accept(t,&x.r,LEFT_PRESS)
			escape_press(t,&x.r)
			if asked { loss_question(t,&x) } else { withdraw_points(&x.r.stream) }
			loss_end(t,&x,140)
		}
	}
}

// Escape for the old hold arrives, however many questions are lost first.
@(test)
an_escape_in_a_lost_question_is_told_again :: proc(t: ^testing.T) {
	for before in 0..=2 {
		for lost in 1..=3 {
			for samples in 0..=7 {
				for escape in 0..=samples {
					x: Frame_Trial
					loss_hold(t,&x)
					for i in 0..=samples {
						if i == escape { escape_press(t,&x.r) }
						if i < samples { route_accept(t,&x.r,route_axis(0,230+i)) }
					}
					for _ in 0..<before { withdraw_points(&x.r.stream) }
					for _ in 0..<lost { loss_question(t,&x) }
					loss_end(t,&x,120)
					testing.expect(t,route_read(t,&x.r,1).count == 0)
					if testing.failed(t) { testing.expectf(t,false,"%d %d %d %d",before,lost,samples,escape); return }
				}
			}
		}
	}
}

// Without an Escape for that hold, a lost question changes nothing. Once
// answered, a question's Escapes are never told again.
@(test)
a_lost_question_invents_no_escape :: proc(t: ^testing.T) {
	for kind in 0..<6 {
		x: Frame_Trial
		loss_hold(t,&x)
		want := u32(140)
		switch kind {
		case 0: route_accept(t,&x.r,route_axis(0,230))
		case 1: // Typed after the release.
			route_accept(t,&x.r,LEFT_RELEASE)
			escape_press(t,&x.r)
		case 2: // For the next press.
			route_accept(t,&x.r,LEFT_RELEASE,LEFT_PRESS)
			escape_press(t,&x.r)
		case 3: // The scene knew nothing of a press that was never answered.
			for i in 0..<2 { route_accept(t,&x.r,LEFT_RELEASE if i == 0 else LEFT_PRESS) }
			loss_question(t,&x)
			route_accept(t,&x.r,LEFT_PRESS)
			escape_press(t,&x.r)
		case 4: // Answered with the end of one resize and the start of another.
			frame_trial(t,&x)
			route_accept(t,&x.r,LEFT_PRESS,route_axis(0,243))
			escape_press(t,&x.r)
			route_accept(t,&x.r,LEFT_RELEASE,route_axis(0,223),LEFT_PRESS,route_axis(0,228))
			q := stream_turn(t,&x)
			_, ticket := drag_submit(t,&x.b,1)
			testing.expect(t,q.escapes == 1<<2 && finish_geometry(&x.b.g,ticket,true) && x.b.g.confirmed.width == 125)
			want = 125
			fallthrough
		case 5: // Lost, but for a press newer than the hold.
			if kind == 5 {
				route_accept(t,&x.r,LEFT_RELEASE,LEFT_PRESS)
				escape_press(t,&x.r)
				testing.expect(t,loss_question(t,&x).escapes == 1<<2)
			}
			route_accept(t,&x.r,route_axis(0,230),route_axis(0,231))
			withdraw_points(&x.r.stream)
			loss_end(t,&x,want)
			continue
		}
		loss_question(t,&x)
		loss_end(t,&x,want)
		if testing.failed(t) { return }
	}
}
