#+build !freestanding
package compositor

import "core:testing"
import "os:protocol"
import "os:render"

// Escape typed while a question is out, followed by the loss of that
// question's answer. The next question brings the Escape to a scene that
// already gave up the hold. stream_turn stands in for the scene's caller.
Late_Loss :: enum { Expiry, No_Reply }
Late_Size :: enum { Planned, Offered, Submitted, Shown }

// Hold the right edge from 120 to 140, with 140 at the given stage.
late_hold :: proc(t: ^testing.T, x: ^Frame_Trial, size: Late_Size) -> (change: Geometry_Change, ticket: render.Output_Ticket) {
	frame_trial(t,x)
	route_accept(t,&x.r,LEFT_PRESS,route_axis(0,243))
	stream_turn(t,x)
	switch size {
	case .Planned:
	case .Offered: change,_ = next_geometry(&x.b.g,{1,true,true})
	case .Submitted: change,ticket = drag_submit(t,&x.b,1)
	case .Shown:
		change,ticket = drag_submit(t,&x.b,1)
		testing.expect(t,finish_geometry(&x.b.g,ticket,true))
	}
	testing.expect(t,x.b.g.dragging && x.b.g.desired.width == 140)
	return
}

// Issue a question for these samples and lose its answer. Later samples and
// the Escape arrive in between, at the given place.
late_lose :: proc(t: ^testing.T, x: ^Frame_Trial, loss: Late_Loss, asked, after: []protocol.Pointer_Change, escape := -1) {
	route_accept(t,&x.r,..asked)
	q: Point_Question
	a: Point_Answer
	rc: Point_Receipt
	testing.expect(t,ask_scene(&x.r.stream,&x.r.group,x.r.clock,&q))
	if q.reset != 0 { frame_boundary(&x.s,&q,0,&x.b.g); withdraw_frame(&x.s,&x.b.g) }
	testing.expect(t,resolve_points(&x.r.cursor,{1920,1080},&x.r.scene,7,&q,&a))
	for i in 0..=len(after) {
		if i == escape { escape_press(t,&x.r) }
		if i < len(after) { route_accept(t,&x.r,after[i]) }
	}
	now := x.r.stream.deadline if loss == .Expiry else x.r.clock
	testing.expect(t,finish_points(&x.r.stream,&x.r.group,&a,now,&rc) == (loss == .No_Reply))
	x.r.cursor.shown = x.r.cursor.last
	lose_frame_turn(&x.s,&q,&x.b.g)
	if loss == .Expiry { withdraw_points(&x.r.stream) }
}

late_drain :: proc(t: ^testing.T, x: ^Frame_Trial) {
	for stream_more(t,x) { stream_turn(t,x) }
}

// Show the pending request, if any. Expect it once and then nothing more.
late_result :: proc(t: ^testing.T, x: ^Frame_Trial, width: u32, offered: bool, loc := #caller_location) {
	g := &x.b.g
	testing.expect(t,!g.dragging && x.s.input.drag == {} && x.s.lapsed == {},loc=loc)
	change, sent := next_geometry(g,{g.last_offer+1,true,false})
	testing.expect_value(t,sent,offered,loc=loc)
	if sent {
		ticket := render.Output_Ticket{7,change.serial+100,{1,2,change.serial+100}}
		testing.expect(t,stage_geometry(g,change,{change.area.width,change.area.height},ticket) && finish_geometry(g,ticket,true),loc=loc)
	}
	testing.expect_value(t,g.confirmed.width,width,loc=loc)
	_, more := next_geometry(g,{g.last_offer+1,true,true})
	testing.expect(t,!more && g.active == {},loc=loc)
	testing.expect(t,route_read(t,&x.r,1).count == 0,loc=loc)
}

MOVE :: 244

@(test)
repeated_down_cannot_swallow_a_late_escape :: proc(t: ^testing.T) {
	for loss in Late_Loss {
		x: Frame_Trial
		late_hold(t,&x,.Shown)
		late_lose(t,&x,loss,{route_axis(0,MOVE)},{LEFT_PRESS},1)
		late_drain(t,&x)
		late_result(t,&x,120,true)
	}
}

@(test)
late_escape_requests_the_start_once :: proc(t: ^testing.T) {
	for loss in Late_Loss {
		for escape in 0..=2 {
			// The button stays down, or goes up only after the Escape.
			for release in 0..=2 {
				x: Frame_Trial
				late_hold(t,&x,.Shown)
				after := [2]protocol.Pointer_Change{route_axis(0,245),route_axis(0,246)}
				late_lose(t,&x,loss,{route_axis(0,MOVE)},after[:],escape)
				if release == 1 { route_accept(t,&x.r,LEFT_RELEASE) }
				late_drain(t,&x)
				testing.expect(t,x.b.g.desired.width == 120)
				late_result(t,&x,120,true)
				if release == 2 { route_accept(t,&x.r,LEFT_RELEASE); late_drain(t,&x) }
				// A second Escape finds nothing left to undo.
				if release == 0 { escape_press(t,&x.r); route_read(t,&x.r,1); late_drain(t,&x) }
				late_result(t,&x,120,false)
				if testing.failed(t) { testing.expectf(t,false,"%v escape=%d release=%d",loss,escape,release); return }
			}
		}
	}
}

// Ask for nothing if 140 never reached the screen. Work in flight keeps the
// existing rule: the lost turn retires this binding until a fresh one.
@(test)
late_escape_respects_outstanding_work :: proc(t: ^testing.T) {
	for loss in Late_Loss {
		for size in Late_Size {
			x: Frame_Trial
			change, ticket := late_hold(t,&x,size)
			late_lose(t,&x,loss,{route_axis(0,MOVE)},{},0)
			late_drain(t,&x)
			g := &x.b.g
			#partial switch size {
			case .Offered: testing.expect(t,g.revoked && reject_geometry(g,change))
			case .Submitted:
				testing.expect(t,g.generation == 0 && g.pending == ticket && !finish_geometry(g,ticket,true))
				_, sent := next_geometry(g,{g.last_offer+1,true,true})
				testing.expect(t,!sent && !g.dragging && x.s.lapsed == {} && x.s.input.drag == {})
				continue
			}
			late_result(t,&x,120,size == .Shown)
			if testing.failed(t) { testing.expectf(t,false,"%v %v",loss,size); return }
		}
	}
}

// A caller may instead keep the ticket of work in flight and let exactly
// that size land. The late Escape then follows it, whichever way it ends.
@(test)
late_escape_follows_a_size_already_in_flight :: proc(t: ^testing.T) {
	for presented in ([2]bool{false,true}) {
		for landed_first in ([2]bool{false,true}) {
			x: Frame_Trial
			_, ticket := late_hold(t,&x,.Submitted)
			g := &x.b.g
			q := Point_Question{count=1}
			q.samples[0].change = route_axis(0,MOVE)
			lapsed := lose_frame_prefix(&x.s,&q,g)
			g.desired, g.dragging, g.final = g.active.area,false,false
			x.s.input = {}
			withdraw_frame(&x.s,g)
			x.s.lapsed = lapsed
			if landed_first { testing.expect(t,finish_geometry(g,ticket,presented)) }
			q = {escapes=1}
			frame_boundary(&x.s,&q,0,g)
			if !landed_first { testing.expect(t,finish_geometry(g,ticket,presented)) }
			testing.expect(t,g.desired.width == 120 && g.generation != 0)
			late_result(t,&x,120,presented)
		}
	}
}

// Every case below reaches the scene with an Escape that is not for the
// abandoned resize. Its size on screen stays.
Not_Ours :: enum { Released, Released_Then_Pressed, Pressed_Again, Completed, Withdrawn, Rebound, Other_Window, Keyboard, Keyboard_Done, Direct }

@(test)
late_escape_never_undoes_anything_else :: proc(t: ^testing.T) {
	for loss in Late_Loss {
		for other in Not_Ours {
			x: Frame_Trial
			late_hold(t,&x,.Shown)
			g := &x.b.g
			keys: Frame_Adjust
			want := u32(140)
			switch other {
			case .Released: // Unanswered, so it finished nothing. The Escape is typed after it.
				late_lose(t,&x,loss,{route_axis(0,MOVE),LEFT_RELEASE},{},0)
				testing.expect(t,route_read(t,&x.r,1).count == 1 && x.s.lapsed == {})
			case .Released_Then_Pressed:
				late_lose(t,&x,loss,{LEFT_RELEASE,LEFT_PRESS},{},0)
			case .Pressed_Again:
				late_lose(t,&x,loss,{route_axis(0,MOVE)},{LEFT_RELEASE,LEFT_PRESS},2)
			case .Completed:
				route_accept(t,&x.r,LEFT_RELEASE)
				stream_turn(t,&x)
				testing.expect(t,g.final && x.s.input.drag == {} && g.desired.width == 140)
				before := g^
				testing.expect(t,!escape_lapsed(g,g.owner) && g^ == before)
				late_lose(t,&x,loss,{LEFT_PRESS},{},0)
				testing.expect(t,x.s.lapsed == {})
			case .Withdrawn: // The scene lost the window itself.
				late_lose(t,&x,loss,{route_axis(0,MOVE)},{},0)
				withdraw_frame(&x.s,g)
			case .Rebound:
				late_lose(t,&x,loss,{route_axis(0,MOVE)},{},0)
				ok: bool
				g^, ok = start_geometry(g.window,g.generation,g.extent,g.confirmed)
				testing.expect(t,ok && !escape_lapsed(g,{}))
			case .Other_Window:
				late_lose(t,&x,loss,{route_axis(0,MOVE)},{},0)
				g.window = 9
				g.owner.target.window = 9
			case .Keyboard, .Keyboard_Done:
				late_lose(t,&x,loss,{route_axis(0,MOVE)},{},0)
				drag_scene(t,&x.b,{10,{100,80}},{140,80},3)
				drag_members(t,&x.b,x.b.ws.members[0])
				testing.expect(t,begin_frame_adjust(&keys,x.b.target,.Resize,&x.b.ws,&x.b.scene,g))
				testing.expect(t,adjust_frame(&keys,x.b.target,g,.Left))
				want = 132
				if other == .Keyboard_Done { testing.expect(t,adjust_frame(&keys,x.b.target,g,.Commit)) }
			case .Direct: // Another part of the scene chose a size.
				late_lose(t,&x,loss,{route_axis(0,MOVE)},{},0)
				area := g.confirmed
				area.width = 130
				testing.expect(t,preview_geometry(g,area,true))
				want = 130
			}
			late_drain(t,&x)
			testing.expect_value(t,g.desired.width,want)
			testing.expect(t,x.s.lapsed == {})
			if other == .Keyboard {
				testing.expect(t,adjust_owns(&keys,g) && adjust_frame(&keys,x.b.target,g,.Commit))
			}
			late_result(t,&x,want,want != 140)
			if testing.failed(t) { testing.expectf(t,false,"%v %v",loss,other); return }
		}
	}
}

// Losing several turns in a row changes nothing, and motion from a lost
// question never moves the window.
@(test)
late_escape_survives_repeated_losses :: proc(t: ^testing.T) {
	for losses in 1..=4 {
		for kinds in 0..<1<<uint(losses) {
			for escape in 0..<losses {
				x: Frame_Trial
				late_hold(t,&x,.Shown)
				held := true
				cancelled := false
				for i in 0..<losses {
					loss := Late_Loss.No_Reply if kinds&(1<<uint(i)) != 0 else .Expiry
					late_lose(t,&x,loss,{route_axis(0,250+i)},{},0 if i == escape && held else -1)
					if i == escape && held { cancelled = true }
					// After an expiry the service no longer knows the button.
					if loss == .Expiry { held = false }
					testing.expect(t,!x.b.g.dragging && x.s.input.drag == {})
				}
				late_drain(t,&x)
				if x.s.lapsed != {} { route_accept(t,&x.r,LEFT_RELEASE); late_drain(t,&x) }
				late_result(t,&x,120 if cancelled else 140,cancelled)
				if testing.failed(t) { testing.expectf(t,false,"losses=%d kinds=%4b escape=%d",losses,kinds,escape); return }
			}
		}
	}
}

// A fresh press needs no answer about the old Escape. Its own Escape
// returns to its own start.
@(test)
a_fresh_hold_never_waits_for_the_old_one :: proc(t: ^testing.T) {
	for loss in Late_Loss {
		for cancel in ([2]bool{false,true}) {
			x: Frame_Trial
			late_hold(t,&x,.Shown)
			late_lose(t,&x,loss,{route_axis(0,MOVE)},{LEFT_RELEASE})
			late_drain(t,&x)
			drag_scene(t,&x.b,{10,{100,80}},{140,80},3)
			drag_members(t,&x.b,x.b.ws.members[0])
			for w,i in x.b.scene.layout.windows[:2] { x.r.areas[i].area = w.area }
			route_aim(t,&x.r,243,87)
			route_accept(t,&x.r,LEFT_PRESS,route_axis(0,250))
			stream_turn(t,&x)
			testing.expect(t,x.b.g.dragging && x.b.g.desired.width == 147 && x.b.g.origin.width == 140)
			if cancel { escape_press(t,&x.r) }
			route_accept(t,&x.r,LEFT_RELEASE)
			late_drain(t,&x)
			late_result(t,&x,140 if cancel else 147,!cancel)
		}
	}
}

// Moving a window by its title returns the same way, without a resize.
@(test)
late_escape_returns_a_moved_window :: proc(t: ^testing.T) {
	x: Frame_Trial
	frame_trial(t,&x)
	route_aim(t,&x.r,150,87)
	route_accept(t,&x.r,LEFT_PRESS,route_axis(0,170))
	stream_turn(t,&x)
	_, ticket := drag_submit(t,&x.b,1)
	testing.expect(t,finish_geometry(&x.b.g,ticket,true) && x.b.g.confirmed.x == DRAG_START.x+20)
	late_lose(t,&x,.No_Reply,{route_axis(0,175)},{},0)
	late_drain(t,&x)
	change, sent := next_geometry(&x.b.g,{2,false,false})
	testing.expect(t,sent && change.area == DRAG_START && !change.resize)
}
