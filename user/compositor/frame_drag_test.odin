#+build !freestanding
package compositor

import "core:testing"
import "os:gesture"
import "os:protocol"
import "os:render"
import "os:tiling"

// Two overlapping windows in a work area at (20,30) on a 400x300 output.
// The decorated front frame covers x 100..<224 and y 80..<174. Its menu
// covers x 102..<112 and y 82..<92. The peer covers x 180..<334, y 60..<174.
DRAG_START :: protocol.Rect{102,92,120,80}

Drag_Bench :: struct {
	ws: Mode_Workspace,
	scene: Frame_Scene,
	g: Window_Geometry,
	d: Frame_Drag,
	button: gesture.Recognizer,
	target: Adjust_Target,
	now: u64,
}

drag_scene :: proc(t: ^testing.T, b: ^Drag_Bench, front: Frame_Position, image: protocol.Extent, mapping: u64) {
	live := []Frame_Binding{{9,1,{150,100},0,false,{}},{10,mapping,image,1,false,{}}}
	order := []Frame_Position{{9,{180,60}},front}
	metrics := b.scene.metrics
	testing.expect(t,arrange_frames(&b.scene,3,b.scene.layout.revision,{400,300},{20,30,360,250},metrics,live,order))
}

drag_members :: proc(t: ^testing.T, b: ^Drag_Bench, front: Mode_Member) {
	testing.expect(t,remember_layout(&b.ws,&b.scene,[]Mode_Member{front,{window=9}}))
}

drag_bench :: proc(t: ^testing.T, low := protocol.Extent{60,40}, high := protocol.Extent{190,110},
                   image := protocol.Extent{120,80}, percent: u16 = 100) -> Drag_Bench {
	b := Drag_Bench{target={3,1,7,1,10}}
	b.ws = {id=1,scene=3,output=7,applied=.Floating,visibility=.Visible}
	b.scene = {layout={generation=3},metrics={2,10,10,20,percent}}
	drag_scene(t,&b,{10,{100,80}},image,2)
	drag_members(t,&b,{window=10,minimum=low,maximum=high})
	ok: bool
	b.g, ok = start_geometry(10,7,b.scene.extent,b.scene.views[1].content.area)
	testing.expect(t,ok && gesture.reconcile(&b.button,b.target.input,TRACK_SETTINGS) == .None)
	return b
}

drag_press :: proc(b: ^Drag_Bench, x, y: u32, feedback: ^Preview_Output = nil) -> bool {
	b.now += 1
	e := gesture.Event{kind=.Press,generation=b.target.input,time_ns=b.now,point={i64(x),i64(y)},button=1,item=1}
	hit := confirmed_frame_hit(&b.scene,nil,{x,y},feedback)
	return gesture.consume(&b.button,e) == .Press && press_frame(&b.d,b.target,hit,{x,y},&b.ws,&b.scene)
}

drag_point :: proc(b: ^Drag_Bench, x, y: i64, release := false) -> bool {
	b.now += 1
	e := gesture.Event{kind=.Release if release else .Move,generation=b.target.input,time_ns=b.now,
	                   point={x,y},button=1,item=1}
	return drag_frame(&b.d,gesture.consume(&b.button,e),e.point,b.target,&b.ws,&b.scene,&b.g)
}

drag_submit :: proc(t: ^testing.T, b: ^Drag_Bench, sequence: u64) -> (Geometry_Change, render.Output_Ticket) {
	change, sent := next_geometry(&b.g,{sequence,true,true})
	ticket := render.Output_Ticket{7,sequence,{1,2,sequence}}
	testing.expect(t,sent && stage_geometry(&b.g,change,{change.area.width,change.area.height},ticket))
	return change, ticket
}

@(test)
frame_drag_keeps_the_grab_on_the_title_edges_and_corners :: proc(t: ^testing.T) {
	Grip :: struct { press: Point, during, final: protocol.Rect }
	// Hand calculated from DRAG_START. Motion reaches (-30,+25), then the
	// button comes up at (+17,-9) without an intervening motion report.
	for c in ([]Grip{
		{{170, 87},{ 72,117,120, 80},{119, 83,120, 80}}, // title grip, 70 pixels in
		{{101,130},{ 72, 92,150, 80},{119, 92,103, 80}}, // left
		{{223,130},{102, 92, 90, 80},{102, 92,137, 80}}, // right
		{{150, 81},{102,117,120, 55},{102, 83,120, 89}}, // top
		{{150,173},{102, 92,120,105},{102, 92,120, 71}}, // bottom
		{{100, 80},{ 72,117,150, 55},{119, 83,103, 89}}, // top left
		{{223, 81},{102,117, 90, 55},{102, 83,137, 89}}, // top right
		{{101,172},{ 72, 92,150,105},{119, 92,103, 71}}, // bottom left
		{{222,173},{102, 92, 90,105},{102, 92,137, 71}}, // bottom right
	}) {
		b := drag_bench(t)
		x, y := i64(c.press[0]), i64(c.press[1])
		testing.expect(t,b.g.confirmed == DRAG_START && drag_press(&b,c.press[0],c.press[1]))
		testing.expect(t,drag_point(&b,x-30,y+25) && b.g.dragging)
		testing.expect_value(t,b.g.desired,c.during)
		testing.expect(t,drag_point(&b,x+17,y-9,true) && b.d == {} && b.g.final && !b.g.dragging)
		testing.expect_value(t,b.g.desired,c.final)
		testing.expect(t,b.g.confirmed == DRAG_START && b.g.serial == 0)
	}
}

@(test)
frame_drag_respects_reserved_space_decorations_and_client_limits :: proc(t: ^testing.T) {
	Limit :: struct { press: Point, before, after: protocol.Rect }
	near, far :: min(i64), max(i64)
	// Dragged as far as coordinates allow, toward the origin and away.
	bounded := []Limit{
		{{170, 87},{ 22, 42,120, 80},{258,198,120, 80}},
		{{101,130},{ 32, 92,190, 80},{162, 92, 60, 80}},
		{{223,130},{102, 92, 60, 80},{102, 92,190, 80}},
		{{150, 81},{102, 62,120,110},{102,132,120, 40}},
		{{150,173},{102, 92,120, 40},{102, 92,120,110}},
		{{100, 80},{ 32, 62,190,110},{162,132, 60, 40}},
		{{223, 81},{102, 62, 60,110},{102,132,190, 40}},
		{{101,172},{ 32, 92,190, 40},{162, 92, 60,110}},
		{{222,173},{102, 92, 60, 40},{102, 92,190,110}},
	}
	// Without client limits only the work area and system controls remain.
	open := []Limit{
		{{101,130},{ 22, 92,200, 80},{192, 92, 30, 80}},
		{{223,130},{102, 92, 30, 80},{102, 92,276, 80}},
		{{150, 81},{102, 42,120,130},{102,171,120,  1}},
		{{150,173},{102, 92,120,  1},{102, 92,120,186}},
		{{100, 80},{ 22, 42,200,130},{192,171, 30,  1}},
		{{222,173},{102, 92, 30,  1},{102, 92,276,186}},
	}
	// Decorations scale to 3, 15, 15 and 30 pixels. Content starts lower.
	scaled := []Limit{{{160,90},{23,48,120,80},{257,197,120,80}}}
	for set, i in ([][]Limit{bounded,open,scaled}) {
		for c in set {
			b := drag_bench(t) if i == 0 else drag_bench(t,{},{}) if i == 1 else drag_bench(t,percent=150)
			testing.expect(t,drag_press(&b,c.press[0],c.press[1]))
			for want, side in ([2]protocol.Rect{c.before,c.after}) {
				point := near if side == 0 else far
				testing.expect(t,drag_point(&b,point,point,side == 1))
				testing.expect_value(t,b.g.desired,want)
				edge, title, _, _ := frame_dimensions(b.scene.metrics)
				r := b.g.desired
				frame, view, ok := project_frame(b.scene.work,b.scene.metrics,{window=10,mapping=1,image={r.width,r.height}},
				                                 {i32(i64(r.x)-edge),i32(i64(r.y)-edge-title)})
				testing.expect(t,ok && view.content.area == r && frame.x >= 20 && frame.y >= 30 &&
				               frame.x+frame.width <= 380 && frame.y+frame.height <= 280)
			}
		}
	}
	// One blocked axis leaves the other following the pointer.
	b := drag_bench(t)
	testing.expect(t,drag_press(&b,170,87) && drag_point(&b,-330,97) && b.g.desired == {22,102,120,80})
}

@(test)
frame_drag_does_not_drift_after_limits_reversal_or_a_confirmed_size :: proc(t: ^testing.T) {
	b := drag_bench(t)
	testing.expect(t,drag_press(&b,223,130))
	testing.expect(t,drag_point(&b,600,130) && b.g.desired.width == 190)
	testing.expect(t,drag_point(&b,400,130) && b.g.desired.width == 190)
	testing.expect(t,drag_point(&b,233,130) && b.g.desired == {102,92,130,80})
	change, ticket := drag_submit(t,&b,1)
	testing.expect(t,finish_geometry(&b.g,ticket,true) && b.g.confirmed == change.area)
	// The controller now shows the wider image, with a new input mapping.
	drag_scene(t,&b,{10,{100,80}},{130,80},3)
	drag_members(t,&b,b.ws.members[0])
	testing.expect(t,drag_point(&b,243,130))
	testing.expect_value(t,b.g.desired,protocol.Rect{102,92,140,80})
	testing.expect(t,drag_point(&b,213,130) && b.g.desired == {102,92,110,80})
	// Back at the starting pixel the original size is a real final change.
	testing.expect(t,drag_point(&b,223,130,true) && b.g.desired == DRAG_START)
	last, sent := next_geometry(&b.g,{2,true,false})
	testing.expect(t,sent && last.resize && last.area == DRAG_START)

	b = drag_bench(t)
	testing.expect(t,drag_press(&b,100,80))
	testing.expect(t,drag_point(&b,-500,-500) && b.g.desired == {32,62,190,110})
	testing.expect(t,drag_point(&b,110,90) && b.g.desired == {112,102,110,70})
	testing.expect(t,drag_point(&b,400,400) && b.g.desired == {162,132,60,40})
	testing.expect(t,drag_point(&b,96,76,true) && b.g.desired == {98,88,124,84})
}

@(test)
frame_drag_ignores_clicks_and_never_invents_a_drag :: proc(t: ^testing.T) {
	b := drag_bench(t)
	before := b.g
	testing.expect(t,drag_press(&b,170,87) && !drag_point(&b,170,87,true) && b.d == {})
	// Movement inside the supplied tolerance is still a click.
	testing.expect(t,drag_press(&b,223,130) && !drag_point(&b,227,126) && b.d.press == {223,130})
	testing.expect(t,!drag_point(&b,223,130,true) && b.d == {})
	// A release first seen far away has no established drag to finish.
	testing.expect(t,drag_press(&b,223,130) && !drag_point(&b,300,130,true))
	testing.expect(t,b.d == {} && b.g == before)
	// Crossing the threshold keeps the original press, then coming back to
	// it leaves nothing to propose.
	testing.expect(t,drag_press(&b,170,87) && !drag_point(&b,174,87) && b.g == before)
	testing.expect(t,drag_point(&b,175,87) && b.g.desired == {107,92,120,80})
	testing.expect(t,drag_point(&b,170,87) && drag_point(&b,170,87,true))
	_, sent := next_geometry(&b.g,{1,true,true})
	testing.expect(t,!sent && b.g.desired == before.confirmed && b.g.serial == 0)
}

@(test)
frame_drag_excludes_other_targets_and_disputed_hits :: proc(t: ^testing.T) {
	b := drag_bench(t)
	saved := b
	Miss :: struct { pixel: Point, window: Window_Id, frame, menu: bool }
	for c in ([]Miss{
		{{105, 85},10,true,true},    // system menu
		{{150,130},10,false,false},  // client content
		{{300, 65}, 9,true,false},   // the peer's title grip
		{{333,100}, 9,true,false},   // the peer's right edge
		{{ 50, 50}, 0,false,false},  // background
	}) {
		hit := confirmed_frame_hit(&b.scene,nil,c.pixel)
		testing.expect(t,hit.hit.window == c.window && hit.hit.frame == c.frame && hit.menu == c.menu)
		testing.expect(t,!press_frame(&b.d,b.target,hit,c.pixel,&b.ws,&b.scene))
		peer := b.target
		peer.window = 9
		testing.expect(t,!press_frame(&b.d,peer,hit,c.pixel,&b.ws,&b.scene))
	}
	grip := frame_hit(&b.scene,{170,87})
	testing.expect(t,!press_frame(&b.d,b.target,grip,{171,87},&b.ws,&b.scene))
	stale := b.target
	stale.output += 1
	testing.expect(t,!press_frame(&b.d,stale,grip,{170,87},&b.ws,&b.scene))
	// A switch that may move this frame disputes the pixel first.
	pending := b
	drag_scene(t,&pending,{10,{110,80}},{120,80},2)
	hit := confirmed_frame_hit(&b.scene,&pending.scene,{170,87})
	testing.expect(t,hit == {} && !press_frame(&b.d,b.target,hit,{170,87},&b.ws,&b.scene))
	testing.expect(t,b == saved)

	// A 10 pixel client leaves padding beside it that reports no edges.
	b = drag_bench(t,{},{},{10,80})
	pad := confirmed_frame_hit(&b.scene,nil,{120,130})
	testing.expect(t,pad.hit.frame && !pad.menu && pad.edges == {} && pad.hit.window == 10)
	testing.expect(t,!press_frame(&b.d,b.target,pad,{120,130},&b.ws,&b.scene) && b.d == {})
	// Its grip is a control, but the existing width limit refuses the drag.
	before := b.g
	testing.expect(t,drag_press(&b,120,87) && !drag_point(&b,140,87) && b.d == {} && b.g == before)
}

@(test)
frame_drag_stays_with_the_pressed_window_over_its_sibling :: proc(t: ^testing.T) {
	b := drag_bench(t)
	testing.expect(t,drag_press(&b,170,87) && drag_point(&b,280,100))
	testing.expect(t,frame_hit(&b.scene,{280,100}).hit.window == 9)
	held := b.d
	// Neither a frame hit on the peer nor a second grip can take over.
	for pixel in ([]Point{{300,65},{223,130}}) {
		hit := frame_hit(&b.scene,pixel)
		target := b.target
		target.window = hit.hit.window
		testing.expect(t,!press_frame(&b.d,target,hit,pixel,&b.ws,&b.scene) && b.d == held)
	}
	testing.expect(t,b.g.window == 10 && b.g.desired == {212,105,120,80})
	testing.expect(t,drag_point(&b,300,65,true) && b.g.desired == {232,70,120,80})
}

@(test)
frame_drag_release_supersedes_slow_and_refused_sizes :: proc(t: ^testing.T) {
	b := drag_bench(t)
	testing.expect(t,drag_press(&b,223,130) && drag_point(&b,243,130))
	_, early := next_geometry(&b.g,{1,false,true})
	testing.expect(t,!early && b.g.serial == 0 && drag_point(&b,263,130) && b.g.desired.width == 160)
	first, sent := next_geometry(&b.g,{2,true,true})
	testing.expect(t,sent && first.area.width == 160 && drag_point(&b,283,130) && b.g.desired.width == 180)
	_, second := next_geometry(&b.g,{3,true,true})
	testing.expect(t,!second && b.g.active == first && !b.g.revoked)
	// The release differs from the last motion and from the open proposal.
	testing.expect(t,drag_point(&b,273,130,true) && b.g.revoked)
	testing.expect(t,!stage_geometry(&b.g,first,{160,80},{7,1,{1,2,3}}) && reject_geometry(&b.g,first))
	final, last := next_geometry(&b.g,{4,true,false})
	testing.expect(t,last && final.area == {102,92,170,80} && final.serial == 2)

	// A refusal during the drag leaves the grab alone. One after release
	// leaves the last usable size.
	b = drag_bench(t)
	testing.expect(t,drag_press(&b,223,130) && drag_point(&b,263,130))
	first, sent = next_geometry(&b.g,{1,true,true})
	testing.expect(t,sent && reject_geometry(&b.g,first) && b.g.desired == DRAG_START)
	testing.expect(t,drag_point(&b,253,130) && b.g.desired == {102,92,150,80})
	testing.expect(t,drag_point(&b,253,130,true))
	final, last = next_geometry(&b.g,{2,true,false})
	testing.expect(t,last && reject_geometry(&b.g,final) && b.g.desired == DRAG_START && b.g.confirmed == DRAG_START)

	// A submitted size can still land after a reversal and the release.
	b = drag_bench(t)
	testing.expect(t,drag_press(&b,223,130) && drag_point(&b,263,130))
	shown, ticket := drag_submit(t,&b,1)
	testing.expect(t,drag_point(&b,213,130) && drag_point(&b,208,130,true))
	testing.expect(t,finish_geometry(&b.g,ticket,true) && b.g.confirmed == shown.area)
	final, last = next_geometry(&b.g,{2,true,false})
	testing.expect(t,last && final.area == {102,92,105,80})

	// A move needs no reply from the client.
	b = drag_bench(t)
	testing.expect(t,drag_press(&b,170,87) && drag_point(&b,190,97))
	move, ready := next_geometry(&b.g,{1,false,false})
	testing.expect(t,ready && !move.resize && move.area == {122,102,120,80})
}

@(test)
frame_drag_escape_restores_the_start_but_lost_tracking_does_not :: proc(t: ^testing.T) {
	// Both interruptions arrive while a wider frame may still land.
	b := drag_bench(t)
	testing.expect(t,drag_press(&b,223,130) && drag_point(&b,243,130))
	shown, ticket := drag_submit(t,&b,1)
	lost := b
	testing.expect(t,escape_frame_drag(&b.d,b.target,&b.g) && b.d == {} && b.g.desired == DRAG_START)
	after := b.g
	testing.expect(t,!drag_point(&b,300,130) && !drag_point(&b,300,130,true) && b.g == after)
	testing.expect(t,finish_geometry(&b.g,ticket,true) && b.g.confirmed == shown.area)
	home, sent := next_geometry(&b.g,{2,true,false})
	testing.expect(t,sent && home.resize && home.area == DRAG_START)

	testing.expect(t,gesture.reconcile(&lost.button,2,TRACK_SETTINGS) == .Cancel)
	testing.expect(t,!drag_frame(&lost.d,.Cancel,{},lost.target,&lost.ws,&lost.scene,&lost.g) && lost.d == {})
	testing.expect(t,lost.g.generation == 0 && lost.g.desired == lost.g.confirmed && !lost.g.final)
	testing.expect(t,!finish_geometry(&lost.g,ticket,true))
	after = lost.g
	testing.expect(t,!drag_frame(&lost.d,.Drag_End,{300,130},lost.target,&lost.ws,&lost.scene,&lost.g) && lost.g == after)

	// With a wider size already confirmed, Escape asks to go back. A lost
	// drag keeps what is on screen, without another proposal.
	for escape in ([2]bool{true,false}) {
		b = drag_bench(t)
		testing.expect(t,drag_press(&b,223,130) && drag_point(&b,243,130))
		shown, ticket = drag_submit(t,&b,1)
		testing.expect(t,finish_geometry(&b.g,ticket,true) && drag_point(&b,263,130))
		if escape {
			testing.expect(t,escape_frame_drag(&b.d,b.target,&b.g))
		} else {
			testing.expect(t,!drag_frame(&b.d,.Cancel,{},b.target,&b.ws,&b.scene,&b.g))
		}
		home, sent = next_geometry(&b.g,{2,true,false})
		testing.expect(t,sent == escape && b.g.confirmed == shown.area)
		testing.expect(t,b.g.desired == (DRAG_START if escape else shown.area) && b.g.generation == 7)
	}

	// Escape below the threshold ends the hold without touching geometry.
	b = drag_bench(t)
	after = b.g
	testing.expect(t,drag_press(&b,223,130) && !escape_frame_drag(&b.d,b.target,&b.g) && b.d == {})
	testing.expect(t,!drag_point(&b,300,130) && !drag_point(&b,300,130,true) && b.g == after)
}

@(test)
frame_drag_late_release_cannot_commit_a_replaced_target :: proc(t: ^testing.T) {
	// The old hold missed its cancellation in every case.
	origin := protocol.Rect{140,120,100,60}
	for next, i in ([]Window_Geometry{
		{window=11,generation=7,extent={400,300},confirmed=origin,desired=origin},
		{window=10,generation=8,extent={400,300},confirmed=origin,desired=origin},
		{window=10,generation=7,extent={400,300},confirmed=origin,desired=origin},
		{window=10,generation=8,extent={400,300},confirmed=origin,desired=origin},
	}) {
		fresh := next
		if i == 3 { testing.expect(t,preview_geometry(&fresh,{150,120,100,60},false)) }
		before := fresh
		for release in ([2]bool{true,false}) {
			b := drag_bench(t)
			testing.expect(t,drag_press(&b,223,130) && drag_point(&b,243,130))
			result := gesture.Result.Drag_End if release else gesture.Result.Cancel
			testing.expect(t,!drag_frame(&b.d,result,{263,130},b.target,&b.ws,&b.scene,&fresh))
			testing.expect(t,fresh == before && b.d == {})
		}
	}
	// Replaced authority or usable space on the same window cancels first.
	for i in 0..<5 {
		b := drag_bench(t)
		testing.expect(t,drag_press(&b,223,130) && drag_point(&b,243,130))
		current := b.target
		switch i {
		case 0: current.input += 1
		case 1: current.scene += 1
		case 2: current.workspace += 1
		case 3: b.scene.work.width -= 40
		case 4: b.scene.metrics.percent = 125
		}
		testing.expect(t,!drag_frame(&b.d,.Drag_End,{263,130},current,&b.ws,&b.scene,&b.g))
		testing.expect(t,b.d == {} && b.g.desired == DRAG_START && !b.g.final && !b.g.dragging)
	}
	// Escape under replaced authority is still a loss, not a new request.
	b := drag_bench(t)
	testing.expect(t,drag_press(&b,223,130) && drag_point(&b,243,130))
	_, ticket := drag_submit(t,&b,1)
	testing.expect(t,finish_geometry(&b.g,ticket,true) && b.g.confirmed.width == 140)
	current := b.target
	current.input += 1
	testing.expect(t,!escape_frame_drag(&b.d,current,&b.g) && b.g.desired.width == 140 && b.d == {})
}

@(test)
frame_drag_refuses_unsupported_or_changed_frames_without_side_effects :: proc(t: ^testing.T) {
	for i in 0..<9 {
		b := drag_bench(t)
		press := Point{170,87} if i != 4 else Point{223,130}
		testing.expect(t,drag_press(&b,press[0],press[1]))
		switch i {
		case 0: b.ws.members[0].maximized = true
		case 1: b.ws.members[0].minimized = true
		case 2: b.ws.applied = .Tiling
		case 3: b.ws.visibility = .Fullscreen
		case 4: b.ws.pairs[0] = {ids={10,9},areas={tiling.Rect(b.scene.layout.windows[1].area),tiling.Rect(b.scene.layout.windows[0].area)}}
		case 5: b.ws.ticket = {7,1,{1,2,3}}
		case 6:
			// An earlier final size is still outstanding.
			testing.expect(t,preview_geometry(&b.g,{102,92,130,80},true))
			_, sent := next_geometry(&b.g,{1,true,false})
			testing.expect(t,sent)
		case 7:
			// The frame moved under a stationary press.
			drag_scene(t,&b,{10,{105,80}},{120,80},2)
			drag_members(t,&b,b.ws.members[0])
			ok: bool
			b.g, ok = start_geometry(10,7,b.scene.extent,b.scene.views[1].content.area)
			testing.expect(t,ok && frame_hit(&b.scene,press).hit.frame)
		case 8:
			// The peer rose. This pixel still belongs to the pressed window.
			live := []Frame_Binding{{9,1,{150,100},0,false,{}},{10,2,{120,80},1,false,{}}}
			order := []Frame_Position{{10,{100,80}},{9,{180,60}}}
			testing.expect(t,arrange_frames(&b.scene,3,1,{400,300},b.scene.work,b.scene.metrics,live,order))
			drag_members(t,&b,b.ws.members[0])
			testing.expect(t,frame_hit(&b.scene,press) == b.d.hit)
		}
		ws, scene, g := b.ws, b.scene, b.g
		testing.expect(t,!drag_point(&b,i64(press[0])+20,i64(press[1])))
		testing.expect(t,b.d == {} && b.ws == ws && b.scene == scene && b.g == g)
		testing.expect(t,!drag_point(&b,i64(press[0])+40,i64(press[1]),true) && b.g == g)
	}
}

@(test)
frame_drag_preview_masks_disputed_pixels_and_spares_the_peer :: proc(t: ^testing.T) {
	b := Drag_Bench{target={3,1,7,1,10}}
	b.ws = {id=1,scene=3,output=7,applied=.Floating,visibility=.Visible}
	b.scene, b.g = preview_fixture(t)
	drag_members(t,&b,{window=10})
	gesture.reconcile(&b.button,1,TRACK_SETTINGS)
	first, second, pixels: [32*24]protocol.RGB
	pair, ok := render.start_output(7,b.g.extent,first[:],second[:])
	out := Preview_Output{pair=pair}
	policy := Preview_Policy{can_recompose=true}
	covered, clear := Point{22,8}, Point{28,8}
	testing.expect(t,ok && frame_hit(&b.scene,covered).hit.window == 9)
	// Widen by 6 pixels over the peer, then release at 4 pixels.
	testing.expect(t,drag_press(&b,19,10,&out) && drag_point(&b,25,10) && b.g.desired == {7,7,18,8})
	ticket := render.Output_Ticket{7,1,{1,2,3}}
	p, valid := resize_preview(&b.scene,&b.g,policy)
	testing.expect(t,valid && stage_preview(&out,ticket,pixels[:],&b.scene,&b.g,policy,p))
	testing.expect(t,confirmed_frame_hit(&b.scene,nil,covered,&out) == {})
	testing.expect(t,confirmed_frame_hit(&b.scene,nil,clear,&out).hit.window == 9 && finish_preview(&out,ticket,true))
	testing.expect(t,drag_point(&b,23,10,true) && b.g.desired == {7,7,16,8})
	last, sent := next_geometry(&b.g,{1,true,false})
	testing.expect(t,sent && reject_geometry(&b.g,last) && b.g.desired == b.g.confirmed)
	// Refusal alone cannot reopen the control under the old preview.
	testing.expect(t,!drag_press(&b,19,10,&out) && b.d == {} && !drag_point(&b,19,10,true))
	testing.expect(t,confirmed_frame_hit(&b.scene,nil,covered,&out) == {})
	testing.expect(t,confirmed_frame_hit(&b.scene,nil,clear,&out).hit.window == 9)
	ticket.sequence += 1
	testing.expect(t,stage_preview(&out,ticket,pixels[:],&b.scene,&b.g,policy,{}) && finish_preview(&out,ticket,true))
	testing.expect(t,confirmed_frame_hit(&b.scene,nil,covered,&out).hit.window == 9)
	testing.expect(t,drag_press(&b,19,10,&out))
}

// Both paths share limits but calculate separately. Keep them in step.
@(test)
frame_drag_and_keyboard_adjustment_reach_the_same_bounds :: proc(t: ^testing.T) {
	Grip :: struct { press: Point, edges: bit_set[Frame_Edge] }
	for c in ([]Grip{
		{{170, 87},{}}, {{101,130},{.Left}}, {{223,130},{.Right}}, {{150,81},{.Top}}, {{150,173},{.Bottom}},
		{{100, 80},{.Left,.Top}}, {{223,81},{.Right,.Top}}, {{101,172},{.Left,.Bottom}}, {{222,173},{.Right,.Bottom}},
	}) {
		for key in ([]Adjust_Action{.Left,.Right,.Up,.Down}) {
			for steps in ([]int{5,40,400}) {
				b := drag_bench(t)
				g, a := b.g, Frame_Adjust{}
				operation := Adjust_Action.Resize if c.edges != {} else Adjust_Action.Move
				testing.expect(t,begin_frame_adjust(&a,b.target,operation,&b.ws,&b.scene,&g,c.edges))
				for _ in 0..<steps { adjust_frame(&a,b.target,&g,key,true) }
				axis, sign := adjust_delta(key)
				point := gesture.Point{i64(c.press[0]),i64(c.press[1])}
				point[axis] += sign*i64(steps)
				testing.expect(t,drag_press(&b,c.press[0],c.press[1]) && b.d.hit.edges == c.edges)
				testing.expect(t,drag_point(&b,point[0],point[1]))
				testing.expect_value(t,b.g.desired,g.desired)
			}
		}
	}
}
