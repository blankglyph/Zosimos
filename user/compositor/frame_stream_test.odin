#+build !freestanding
package compositor

import "core:testing"
import "os:protocol"

// Reproduce two cancelled holds on one edge with either one or two
// collections. A single marker used to leak the first or second resize.
Frame_Trial :: struct {
	r: Route_Trial,
	b: Drag_Bench,
	s: Frame_Stream,
}

frame_trial :: proc(t: ^testing.T, x: ^Frame_Trial) {
	route_start(t,&x.r,1)
	x.b = drag_bench(t)
	x.r.scene.windows.ids = {9,10,{}}
	x.r.scene.layouts = {9,10,{}}
	for w,i in x.b.scene.layout.windows[:2] { x.r.areas[i].area = w.area }
	route_aim(t,&x.r,223,87)
}

escape_press :: proc(t: ^testing.T, f: ^Route_Trial) {
	route_key(t,f,1,1)
	route_key(t,f,1,0)
}

frame_turn :: proc(t: ^testing.T, x: ^Frame_Trial, interrupt := false) -> Point_Question {
	f,b,s := &x.r,&x.b,&x.s
	q: Point_Question
	a: Point_Answer
	rc: Point_Receipt
	testing.expect(t,ask_scene(&f.stream,&f.group,f.clock,&q))
	if q.reset != 0 { withdraw_frame(s,&b.g) }
	testing.expect(t,resolve_points(&f.cursor,{1920,1080},&f.scene,7,&q,&a))
	if interrupt { escape_press(t,f) }
	testing.expect(t,finish_points(&f.stream,&f.group,&a,f.clock+1,&rc))
	for i in 0..=int(q.count) {
		frame_boundary(s,&q,i,&b.g)
		if i == int(q.count) { break }
		e,ok := frame_sample(s,&q,&a,rc,i)
		if !ok { continue }
		b.target.input = s.interval
		frame_event(&s.input,e,b.target,&b.ws,&b.scene,nil,nil,&b.g)
	}
	f.cursor.shown = f.cursor.last
	return q
}

@(test)
two_frame_cancellations_survive_all_prefixes :: proc(t: ^testing.T) {
	for split in ([2]bool{false,true}) {
		x: Frame_Trial
		frame_trial(t,&x)
		f := &x.r
		route_accept(t,f,LEFT_PRESS,route_axis(0,243))
		escape_press(t,f)
		route_accept(t,f,LEFT_RELEASE,route_axis(0,223))
		if split { frame_turn(t,&x) }
		route_accept(t,f,LEFT_PRESS)
		escape_press(t,f)
		route_accept(t,f,route_axis(0,233),LEFT_RELEASE)
		q := frame_turn(t,&x)
		if !split {
			testing.expect(t,q.count == 6 && q.escapes == (1<<2 | 1<<5))
			frame_turn(t,&x)
		}
		testing.expect(t,route_read(t,f,1).count == 0 && !x.s.down && !point_ready(&f.stream))
		_,offered := next_geometry(&x.b.g,{1,true,true})
		testing.expect(t,!offered && !x.b.g.dragging && x.b.g.desired == DRAG_START)
	}
}

@(test)
stationary_escape_and_escape_after_issue :: proc(t: ^testing.T) {
	for during in ([2]bool{false,true}) {
		x: Frame_Trial
		frame_trial(t,&x)
		f := &x.r
		route_accept(t,f,LEFT_PRESS,route_axis(0,243))
		frame_turn(t,&x)
		testing.expect(t,x.b.g.dragging && x.b.g.desired.width == 140)
		if during {
			route_accept(t,f,route_axis(0,244))
			q := frame_turn(t,&x,true)
			testing.expect(t,q.escapes == 0 && x.b.g.desired.width == 141)
		} else { escape_press(t,f) }
		testing.expect(t,point_ready(&f.stream))
		q := frame_turn(t,&x)
		testing.expect(t,q.count == 0 && q.escapes == 1 && !x.b.g.dragging && x.b.g.desired == DRAG_START)
		testing.expect(t,route_read(t,f,1).count == 0)
		route_accept(t,f,LEFT_RELEASE)
		frame_turn(t,&x)
		escape_press(t,f)
		packet := route_read(t,f,1)
		testing.expect(t,packet.count == 1 && packet.events[0].code == protocol.KEY_ESCAPE)
	}
}

@(test)
inactive_frame_press_requires_individual_acceptance :: proc(t: ^testing.T) {
	for stale in ([2]bool{false,true}) {
		f: Route_Trial
		route_start(t,&f)
		route_aim(t,&f,1120,388)
		route_accept(t,&f,LEFT_PRESS,LEFT_PRESS)
		a := route_question(t,&f)
		if stale { testing.expect(t,refresh_target(&f.services[0],4)) }
		receipt: Point_Receipt
		testing.expect(t,finish_points(&f.stream,&f.group,&a,f.clock+1,&receipt))
		testing.expect(t,receipt.ticket == a.ticket && receipt.frames == (0 if stale else 1))
		testing.expect(t,(f.services[0].action == .Point_Window) == !stale)
	}
}
