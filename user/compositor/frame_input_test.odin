#+build !freestanding
package compositor

import "core:testing"
import "os:gesture"
import "os:protocol"

// One controller record serves every hold in a test. Only the helper under
// test may clear it. The fields b.d and b.button of the older bench, which
// recognize and deliver separately, stay unused.
Frame_Bench :: struct {
	using b: Drag_Bench,
	f: Frame_Input,
	pending: ^Frame_Scene,
	feedback: ^Preview_Output,
}

frame_bench :: proc(t: ^testing.T) -> Frame_Bench { return {b=drag_bench(t)} }

frame_send :: proc(b: ^Frame_Bench, sample: gesture.Event) -> bool {
	e := sample
	b.now += 1
	e.time_ns = b.now
	if e.generation == 0 { e.generation = b.target.input }
	if e.button == 0 { e.button = protocol.POINTER_LEFT }
	return frame_event(&b.f,e,b.target,&b.ws,&b.scene,b.pending,b.feedback,&b.g)
}
frame_down :: proc(b: ^Frame_Bench, x, y: i64) -> bool { return frame_send(b,{kind=.Press,point={x,y}}) }
frame_move :: proc(b: ^Frame_Bench, x, y: i64) -> bool { return frame_send(b,{kind=.Move,point={x,y}}) }
frame_up   :: proc(b: ^Frame_Bench, x, y: i64) -> bool { return frame_send(b,{kind=.Release,point={x,y}}) }

// Show the confirmed bounds again, with a new content mapping.
frame_show :: proc(t: ^testing.T, b: ^Frame_Bench) {
	r := b.g.confirmed
	drag_scene(t,&b.b,{10,{i32(r.x)-2,i32(r.y)-12}},{r.width,r.height},b.scene.views[1].mapping+1)
	drag_members(t,&b.b,b.ws.members[0])
	testing.expect(t,b.scene.views[1].content.area == r)
}

// Present the one final proposal of the last hold.
frame_land :: proc(t: ^testing.T, b: ^Frame_Bench, x, y, w, h: u32, resize: bool, loc := #caller_location) {
	serial := b.g.serial
	finish_adjustment(t,&b.b,x,y,w,h,resize,loc)
	_, more := next_geometry(&b.g,{b.g.last_offer+1,true,true})
	testing.expect(t,!more && b.g.serial == serial+1 && b.f.drag == {},loc=loc)
	frame_show(t,b)
}

// A fresh right edge resize from the starting bounds. It must need no
// extra press and end where its own button comes up.
frame_fresh :: proc(t: ^testing.T, b: ^Frame_Bench, loc := #caller_location) {
	testing.expect(t,!frame_down(b,223,130) && frame_move(b,233,130),loc=loc)
	testing.expect_value(t,b.g.desired.width,u32(130),loc=loc)
	testing.expect(t,frame_up(b,228,130) && b.g.final && !b.g.dragging,loc=loc)
	testing.expect_value(t,b.g.desired.width,u32(125),loc=loc)
	frame_land(t,b,102,92,125,80,true,loc)
}

@(test)
each_resize_ends_at_its_own_release :: proc(t: ^testing.T) {
	Step :: struct { e: gesture.Event, escape: bool, width: u32 }
	steps := []Step{
		{{kind=.Press,  point={223,130}},false,120},
		{{kind=.Move,   point={243,130}},false,140},
		{{},true,120},
		{{kind=.Release,point={263,130}},false,120}, // The cancelled hold.
		{{kind=.Press,  point={223,130}},false,120},
		{{kind=.Move,   point={233,130}},false,130},
		{{kind=.Release,point={228,130}},false,125},
	}
	// First as one batch. Then stop before each step for a controller turn
	// that offers a proposal and confirms a repaint.
	for cut in -1..<len(steps) {
		b := frame_bench(t)
		for step, i in steps {
			if i == cut {
				before := b.g.desired
				_, sent := next_geometry(&b.g,{1,true,false})
				testing.expect(t,!sent)
				frame_show(t,&b)
				testing.expect(t,b.g.desired == before)
			}
			if step.escape { testing.expect(t,escape_frame_drag(&b.f.drag,b.target,&b.g)) }
			else { testing.expect(t,frame_send(&b,step.e) == (i == 1 || i >= 5)) }
			testing.expect_value(t,b.g.desired.width,step.width)
		}
		testing.expect(t,b.g.serial == 0)
		frame_land(t,&b,102,92,125,80,true)
	}
}

@(test)
one_record_serves_a_move_and_two_corners_over_the_peer :: proc(t: ^testing.T) {
	b := frame_bench(t)
	// Each release differs from the last motion. Bounds are hand calculated.
	testing.expect(t,!frame_down(&b,170,87) && frame_move(&b,280,100))
	testing.expect(t,frame_hit(&b.scene,{280,100}).hit.window == 9 && b.g.desired == {212,105,120,80})
	testing.expect(t,frame_up(&b,160,97))
	frame_land(t,&b,92,102,120,80,false)

	testing.expect(t,!frame_down(&b,213,183) && b.f.drag.hit.edges == {.Right,.Bottom})
	testing.expect(t,frame_move(&b,300,150) && frame_hit(&b.scene,{300,150}).hit.window == 9)
	testing.expect(t,b.g.desired == {92,102,190,47} && frame_up(&b,203,193))
	frame_land(t,&b,92,102,110,90,true)

	testing.expect(t,!frame_down(&b,90,90) && b.f.drag.hit.edges == {.Left,.Top})
	testing.expect(t,frame_move(&b,60,60) && b.g.desired == {62,82,140,110} && frame_up(&b,85,95))
	frame_land(t,&b,87,107,115,85,true)
}

@(test)
only_a_press_on_an_undisputed_grip_can_start_a_drag :: proc(t: ^testing.T) {
	b := frame_bench(t)
	before := b.g
	WRAP :: i64(max(u32))+1
	// Afterwards the pointer crosses the title and the right edge.
	miss :: proc(t: ^testing.T, b: ^Frame_Bench, press: gesture.Event, loc := #caller_location) {
		before, up := b.g, press
		up.kind, up.point = .Release,{223,130}
		testing.expect(t,!frame_send(b,press) && b.f.drag == {},loc=loc)
		testing.expect(t,!frame_move(b,170,87) && !frame_move(b,190,87) && !frame_move(b,223,130),loc=loc)
		testing.expect(t,!frame_send(b,up) && b.f.drag == {} && b.g == before,loc=loc)
	}
	for p in ([]gesture.Point{
		{105,85},{150,130},   // menu, client content
		{300,65},{333,100},   // the peer's title and edge
		{50,50},{-1,87},      // background, outside
		{170+WRAP,87},{170,87-WRAP}, // would be the title in 32 bits
	}) { miss(t,&b,{kind=.Press,point=p}) }
	miss(t,&b,{kind=.Press,point={170,87},button=protocol.POINTER_LEFT+1})

	// A switch that could move the frame disputes its title.
	pending := b.b
	drag_scene(t,&pending,{10,{110,80}},{120,80},2)
	b.pending = &pending.scene
	miss(t,&b,{kind=.Press,point={170,87}})
	b.pending = nil
	// An outline still on screen covers only the outermost pixel.
	out: Preview_Output
	out.visible.mark.frame = {100,80,124,94}
	b.feedback = &out
	miss(t,&b,{kind=.Press,point={223,130}})
	testing.expect(t,!frame_down(&b,222,130) && b.f.drag.hit.edges == {.Right} && !frame_up(&b,222,130))
	b.feedback = nil

	// A click, a small movement and a release first seen far away.
	testing.expect(t,!frame_down(&b,170,87) && !frame_up(&b,170,87))
	testing.expect(t,!frame_down(&b,223,130) && !frame_move(&b,227,126) && !frame_up(&b,227,126))
	testing.expect(t,!frame_down(&b,223,130) && !frame_up(&b,300,130))
	testing.expect(t,b.f.drag == {} && b.g == before)

	// Another button neither ends nor joins a hold.
	testing.expect(t,!frame_down(&b,170,87) && frame_move(&b,190,87))
	for kind in ([]type_of(gesture.Event{}.kind){.Press,.Move,.Release}) {
		testing.expect(t,!frame_send(&b,{kind=kind,point={300,150},button=protocol.POINTER_LEFT+1}))
	}
	testing.expect(t,b.g.dragging && frame_up(&b,175,90))
	frame_land(t,&b,107,95,120,80,false)
}

@(test)
escape_waits_for_the_real_release_and_spares_the_keyboard :: proc(t: ^testing.T) {
	b := frame_bench(t)
	before := b.g
	// Before the hold became a drag there is nothing to restore.
	testing.expect(t,!frame_down(&b,223,130) && !escape_frame_drag(&b.f.drag,b.target,&b.g))
	testing.expect(t,!frame_move(&b,300,130) && !frame_up(&b,300,130) && b.g == before)

	// The button is still down while the keyboard moves the same window.
	keys: Frame_Adjust
	testing.expect(t,!frame_down(&b,223,130) && frame_move(&b,243,130))
	testing.expect(t,escape_frame_drag(&b.f.drag,b.target,&b.g) && !frame_move(&b,300,130))
	testing.expect(t,b.g.desired == DRAG_START && !b.g.dragging)
	testing.expect(t,begin_frame_adjust(&keys,b.target,.Move,&b.ws,&b.scene,&b.g))
	testing.expect(t,adjust_frame(&keys,b.target,&b.g,.Right))
	held := b.g
	testing.expect(t,!frame_move(&b,310,130) && !frame_up(&b,320,130) && b.g == held)
	// Neither a new drag nor losing the pointer interrupts the keyboard.
	testing.expect(t,!frame_down(&b,223,130) && !frame_move(&b,243,130) && b.g == held && b.f.drag == {})
	drop_frame_input(&b.f,&b.g)
	testing.expect(t,b.g == held && adjust_frame(&keys,b.target,&b.g,.Commit))
	frame_land(t,&b,110,92,120,80,false)

	testing.expect(t,!frame_down(&b,231,130) && frame_move(&b,241,130) && frame_up(&b,236,130))
	frame_land(t,&b,110,92,125,80,true)
}

@(test)
a_lost_or_replaced_hold_needs_no_release :: proc(t: ^testing.T) {
	Loss :: enum { Pointer, Input, Scene, Workspace }
	for loss in Loss {
		for moved in ([2]bool{false,true}) {
			for returns in ([2]bool{false,true}) {
				b := frame_bench(t)
				testing.expect(t,!frame_down(&b,223,130) && frame_move(&b,243 if moved else 225,130) == moved)
				old := b.target
				switch loss {
				case .Pointer: drop_frame_input(&b.f,&b.g)
				case .Input: b.target.input = 2
				case .Scene: b.ws.scene, b.scene.layout.generation, b.target.scene = 4,4,4
				case .Workspace: b.ws.id, b.scene.workspace, b.target.workspace = 2,2,2
				}
				if returns {
					// The button comes back still down, then is let go.
					testing.expect(t,!frame_move(&b,263,130) && b.f.drag == {} && !b.g.dragging)
					testing.expect(t,!frame_up(&b,263,130) && b.g.desired == DRAG_START && !b.g.final)
				}
				testing.expect(t,!frame_down(&b,223,130) && frame_move(&b,233,130))
				if loss == .Input {
					// Buffered from the old generation, behind the new press.
					late := gesture.Event{kind=.Release,generation=old.input,point={263,130}}
					testing.expect(t,!frame_send(&b,late) && b.g.dragging)
				}
				testing.expect(t,frame_up(&b,228,130))
				testing.expect_value(t,b.g.desired.width,u32(125))
				testing.expect(t,b.g.final && b.f.drag == {})
			}
		}
	}
}

@(test)
hiding_or_replacing_the_window_ends_even_an_unmoved_press :: proc(t: ^testing.T) {
	key := Window_Key{3,2,10}
	for moved in ([2]bool{false,true}) {
		for told in ([2]bool{false,true}) {
			b := frame_bench(t)
			w := start_lifetime(key,.Document)
			testing.expect(t,!frame_down(&b,223,130) && frame_move(&b,243 if moved else 225,130) == moved)
			bound := Window_Bindings{key=key,geometry=b.g}
			testing.expect(t,suspend_window(&w,&bound) && !bound.geometry.dragging)
			b.g = bound.geometry
			if told { drop_frame_input(&b.f,&b.g) }
			else {
				// Or motion arrives while the peer is in front.
				peer, ok := start_geometry(9,7,b.scene.extent,b.scene.views[0].content.area)
				before, front := peer, b.target
				front.window = 9
				e := gesture.Event{kind=.Move,generation=1,time_ns=b.now,point={226,130},button=protocol.POINTER_LEFT}
				testing.expect(t,ok && !frame_event(&b.f,e,front,&b.ws,&b.scene,nil,nil,&peer) && peer == before)
			}
			testing.expect(t,b.f.drag == {} && restore_window(&w,key))
			testing.expect(t,!frame_move(&b,263,130) && !frame_up(&b,263,130))
			testing.expect(t,b.g.desired == DRAG_START && !b.g.final && !b.g.dragging)
			frame_fresh(t,&b)
		}

		// A new window in the same place gets nothing from the old hold.
		b := frame_bench(t)
		testing.expect(t,!frame_down(&b,223,130) && frame_move(&b,243 if moved else 225,130) == moved)
		live := []Frame_Binding{{9,1,{150,100},0,false,{}},{11,1,{120,80},1,false,{}}}
		order := []Frame_Position{{9,{180,60}},{11,{100,80}}}
		testing.expect(t,arrange_frames(&b.scene,3,b.scene.layout.revision,{400,300},b.scene.work,b.scene.metrics,live,order))
		drag_members(t,&b.b,{window=11})
		ok: bool
		b.g, ok = start_geometry(11,7,b.scene.extent,DRAG_START)
		b.target.window = 11
		before := b.g
		testing.expect(t,ok && !frame_move(&b,263,130) && !frame_up(&b,263,130) && b.f.drag == {} && b.g == before)
		testing.expect(t,!frame_down(&b,223,130) && frame_move(&b,233,130) && frame_up(&b,228,130))
		finish_adjustment(t,&b.b,102,92,125,80,true)
	}
}

@(test)
contradictory_edges_cancel_and_then_recover :: proc(t: ^testing.T) {
	for i in 0..<3 {
		b := frame_bench(t)
		if i == 2 {
			// The first press was refused. Its release never arrived.
			testing.expect(t,!frame_down(&b,150,130) && !frame_down(&b,223,130))
		} else {
			testing.expect(t,!frame_down(&b,223,130) && frame_move(&b,243,130))
			if i == 0 { testing.expect(t,!frame_down(&b,170,87)) }
			else {
				b.now -= 2
				testing.expect(t,!frame_up(&b,263,130))
			}
		}
		testing.expect(t,b.f.drag == {} && b.g.desired == DRAG_START && !b.g.final && !b.g.dragging)
		testing.expect(t,!frame_move(&b,263,130) && !frame_up(&b,263,130) && !b.g.final)
		frame_fresh(t,&b)
	}
}

@(test)
unfinished_sizes_outlive_the_hold_that_asked_for_them :: proc(t: ^testing.T) {
	// The client still owes a reply for the cancelled width.
	b := frame_bench(t)
	testing.expect(t,!frame_down(&b,223,130) && frame_move(&b,243,130))
	open, sent := next_geometry(&b.g,{1,true,true})
	testing.expect(t,sent && open.area.width == 140 && escape_frame_drag(&b.f.drag,b.target,&b.g))
	testing.expect(t,!frame_up(&b,263,130))
	waiting := b.g
	testing.expect(t,!frame_down(&b,223,130) && !frame_move(&b,233,130) && !frame_up(&b,228,130))
	testing.expect(t,b.g == waiting && b.g.active == open && b.g.revoked && reject_geometry(&b.g,open))
	frame_fresh(t,&b)

	// A submitted width lands after Escape. The way back is not lost to a
	// press that arrives first.
	b = frame_bench(t)
	testing.expect(t,!frame_down(&b,223,130) && frame_move(&b,243,130))
	shown, ticket := drag_submit(t,&b.b,1)
	testing.expect(t,escape_frame_drag(&b.f.drag,b.target,&b.g) && !frame_up(&b,263,130))
	testing.expect(t,finish_geometry(&b.g,ticket,true) && b.g.confirmed == shown.area)
	frame_show(t,&b)
	testing.expect(t,!frame_down(&b,243,130) && !frame_move(&b,253,130) && !frame_up(&b,253,130))
	frame_land(t,&b,102,92,120,80,true)
	frame_fresh(t,&b)

	// Losing the pointer instead quarantines it. The same input record then
	// serves the replacement geometry.
	b = frame_bench(t)
	testing.expect(t,!frame_down(&b,223,130) && frame_move(&b,243,130))
	shown, ticket = drag_submit(t,&b.b,1)
	drop_frame_input(&b.f,&b.g)
	testing.expect(t,b.g.generation == 0 && b.g.active == shown && b.g.pending == ticket)
	stopped := b.g
	testing.expect(t,!frame_up(&b,263,130) && !frame_down(&b,223,130) && !frame_move(&b,233,130) && !frame_up(&b,228,130))
	testing.expect(t,b.g == stopped && !finish_geometry(&b.g,ticket,true))
	ok: bool
	b.g, ok = start_geometry(10,7,b.scene.extent,DRAG_START)
	testing.expect(t,ok)
	frame_fresh(t,&b)
}
