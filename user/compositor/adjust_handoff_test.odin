#+build !freestanding
package compositor

import "core:testing"
import "os:gesture"
import "os:render"

// Work left over from an adjustment that was already revoked.
Late :: enum { Motion, Release, Cancel, Escape, Commit, Step }

late_drag :: proc(b: ^Drag_Bench, d: ^Frame_Drag, late: Late) -> bool {
	#partial switch late {
	case .Motion:  return drag_frame(d,.Drag,{283,130},b.target,&b.ws,&b.scene,&b.g)
	case .Release: return drag_frame(d,.Drag_End,{263,130},b.target,&b.ws,&b.scene,&b.g)
	case .Cancel:  return drag_frame(d,.Cancel,{},b.target,&b.ws,&b.scene,&b.g)
	}
	return escape_frame_drag(d,b.target,&b.g)
}

late_key :: proc(b: ^Drag_Bench, a: ^Frame_Adjust, late: Late) -> bool {
	action := Adjust_Action.Cancel
	#partial switch late {
	case .Commit: action = .Commit
	case .Step:   action = .Down
	}
	return adjust_frame(a,b.target,&b.g,action)
}

// The controller revokes geometry without waiting for either input path.
// Losing only the pointer can leave the input generation as it was.
revoke :: proc(b: ^Drag_Bench, fresh: bool) {
	cancel_geometry(&b.g)
	if fresh { b.target.input += 1 }
	b.button = {}
	gesture.reconcile(&b.button,b.target.input,TRACK_SETTINGS)
}

// Present the final bounds of the adjustment that should have survived.
finish_adjustment :: proc(t: ^testing.T, b: ^Drag_Bench, x, y, w, h: u32, resize: bool, loc := #caller_location) {
	change, sent := next_geometry(&b.g,{b.g.last_offer+1,true,false})
	testing.expect(t,sent && change.resize == resize && change.area == {x,y,w,h},loc=loc)
	n := b.g.last_output+1
	ticket := render.Output_Ticket{7,n,{1,2,n}}
	testing.expect(t,stage_geometry(&b.g,change,{w,h},ticket) && finish_geometry(&b.g,ticket,true),loc=loc)
	testing.expect(t,b.g.confirmed == {x,y,w,h} && b.g.active == {} && !b.g.dragging,loc=loc)
}

@(test)
late_pointer_work_spares_the_next_adjustment :: proc(t: ^testing.T) {
	for late in ([]Late{.Motion,.Release,.Cancel,.Escape}) {
		for fresh in ([2]bool{true,false}) {
			for keyboard in ([2]bool{true,false}) {
				b := drag_bench(t)
				testing.expect(t,drag_press(&b,223,130) && drag_point(&b,243,130))
				old := b.d
				b.d = {}
				revoke(&b,fresh)
				keys: Frame_Adjust
				if keyboard {
					testing.expect(t,begin_frame_adjust(&keys,b.target,.Move,&b.ws,&b.scene,&b.g))
					testing.expect(t,adjust_frame(&keys,b.target,&b.g,.Right) && b.g.desired == {110,92,120,80})
				} else {
					testing.expect(t,drag_press(&b,223,130) && drag_point(&b,233,130) && b.g.desired == {102,92,130,80})
				}
				before := b.g
				testing.expect(t,!late_drag(&b,&old,late) && old == {} && b.g == before)
				if keyboard {
					testing.expect(t,adjust_frame(&keys,b.target,&b.g,.Commit))
					finish_adjustment(t,&b,110,92,120,80,false)
				} else {
					testing.expect(t,drag_point(&b,228,130,true))
					finish_adjustment(t,&b,102,92,125,80,true)
				}
			}
		}
	}
}

@(test)
late_keyboard_work_spares_the_next_adjustment :: proc(t: ^testing.T) {
	for late in ([]Late{.Commit,.Cancel,.Step}) {
		for fresh in ([2]bool{true,false}) {
			for keyboard in ([2]bool{true,false}) {
				b := drag_bench(t)
				old, keys: Frame_Adjust
				testing.expect(t,begin_frame_adjust(&old,b.target,.Move,&b.ws,&b.scene,&b.g))
				testing.expect(t,adjust_frame(&old,b.target,&b.g,.Right))
				revoke(&b,fresh)
				if keyboard {
					testing.expect(t,begin_frame_adjust(&keys,b.target,.Resize,&b.ws,&b.scene,&b.g))
					testing.expect(t,adjust_frame(&keys,b.target,&b.g,.Right))
				} else {
					testing.expect(t,drag_press(&b,170,87) && drag_point(&b,190,87))
				}
				before := b.g
				testing.expect(t,!late_key(&b,&old,late) && old == {} && b.g == before)
				if keyboard {
					testing.expect(t,adjust_frame(&keys,b.target,&b.g,.Commit))
					finish_adjustment(t,&b,102,92,128,80,true)
				} else {
					testing.expect(t,drag_point(&b,200,97,true))
					finish_adjustment(t,&b,132,102,120,80,false)
				}
			}
		}
	}
}

@(test)
a_hold_drained_late_neither_moves_the_window_nor_blocks_later_drags :: proc(t: ^testing.T) {
	b := drag_bench(t)
	// One controller record serves every pointer hold here.
	testing.expect(t,drag_press(&b,223,130) && drag_point(&b,243,130))
	held := b.d
	revoke(&b,true)
	keys: Frame_Adjust
	testing.expect(t,begin_frame_adjust(&keys,b.target,.Move,&b.ws,&b.scene,&b.g))
	// A press before the old hold is drained is refused, never confused.
	testing.expect(t,!drag_press(&b,170,87) && b.d == held)
	b.button = {}
	gesture.reconcile(&b.button,b.target.input,TRACK_SETTINGS)
	before := b.g
	testing.expect(t,!late_drag(&b,&b.d,.Release) && b.d == {} && b.g == before)
	testing.expect(t,adjust_frame(&keys,b.target,&b.g,.Down) && adjust_frame(&keys,b.target,&b.g,.Commit))
	finish_adjustment(t,&b,102,100,120,80,false)
	drag_scene(t,&b,{10,{100,88}},{120,80},2)
	drag_members(t,&b,b.ws.members[0])
	testing.expect(t,drag_press(&b,170,95) && drag_point(&b,160,95) && drag_point(&b,150,90,true))
	finish_adjustment(t,&b,82,95,120,80,false)

	// A press that never became a drag is just as harmless when it drains.
	b = drag_bench(t)
	testing.expect(t,drag_press(&b,223,130))
	testing.expect(t,begin_frame_adjust(&keys,b.target,.Move,&b.ws,&b.scene,&b.g))
	before = b.g
	testing.expect(t,!drag_frame(&b.d,.Drag_Start,{243,130},b.target,&b.ws,&b.scene,&b.g))
	testing.expect(t,b.d == {} && b.g == before)
}

@(test)
the_owner_can_still_cancel_exactly_once :: proc(t: ^testing.T) {
	// The pointer path, without a replacement. Start from a confirmed wider
	// size so going back differs from keeping what is on screen.
	for i in 0..<4 {
		b := drag_bench(t)
		testing.expect(t,drag_press(&b,223,130) && drag_point(&b,243,130))
		shown, ticket := drag_submit(t,&b,1)
		testing.expect(t,finish_geometry(&b.g,ticket,true) && drag_point(&b,263,130) && b.g.dragging)
		current := b.target
		if i != 0 && i != 3 { current.input += 1 }
		copy := b.d
		switch i {
		case 0: testing.expect(t,!drag_frame(&b.d,.Cancel,{},current,&b.ws,&b.scene,&b.g))
		case 1: testing.expect(t,!drag_frame(&b.d,.Drag_End,{263,130},current,&b.ws,&b.scene,&b.g))
		case 2: testing.expect(t,!escape_frame_drag(&b.d,current,&b.g))
		case 3: testing.expect(t,escape_frame_drag(&b.d,current,&b.g))
		}
		testing.expect(t,b.d == {} && !b.g.dragging && b.g.final == (i == 3))
		testing.expect(t,b.g.desired == (DRAG_START if i == 3 else shown.area) && b.g.confirmed == shown.area)
		// The same notice delivered again finds nothing to cancel.
		after := b.g
		testing.expect(t,!drag_frame(&copy,.Cancel,{},current,&b.ws,&b.scene,&b.g) && copy == {} && b.g == after)
	}
	// The keyboard asks for the starting bounds in both cases, as before.
	for changed in ([2]bool{false,true}) {
		b := drag_bench(t)
		keys: Frame_Adjust
		testing.expect(t,begin_frame_adjust(&keys,b.target,.Move,&b.ws,&b.scene,&b.g))
		testing.expect(t,adjust_frame(&keys,b.target,&b.g,.Right))
		again, current := keys, b.target
		if changed { current.input += 1 }
		testing.expect(t,adjust_frame(&keys,current,&b.g,.Commit if changed else .Cancel) && keys == {})
		testing.expect(t,b.g.desired == DRAG_START && b.g.final && !b.g.dragging)
		after := b.g
		testing.expect(t,!adjust_frame(&again,current,&b.g,.Cancel) && b.g == after)
	}
}

@(test)
unfinished_work_stays_accounted_for_across_a_handoff :: proc(t: ^testing.T) {
	// An open proposal holds the record until its reply is discarded.
	b := drag_bench(t)
	testing.expect(t,drag_press(&b,223,130) && drag_point(&b,243,130))
	open, sent := next_geometry(&b.g,{1,true,true})
	old := b.d
	b.d = {}
	revoke(&b,true)
	keys: Frame_Adjust
	issued := b.ws.adjust_serial
	testing.expect(t,sent && !begin_frame_adjust(&keys,b.target,.Move,&b.ws,&b.scene,&b.g))
	testing.expect(t,keys == {} && b.ws.adjust_serial == issued && b.g.active == open && b.g.revoked)
	spare := old
	testing.expect(t,!late_drag(&b,&spare,.Cancel) && b.g.active == open && b.g.revoked)
	testing.expect(t,reject_geometry(&b.g,open) && begin_frame_adjust(&keys,b.target,.Move,&b.ws,&b.scene,&b.g))
	testing.expect(t,adjust_frame(&keys,b.target,&b.g,.Right) && !late_drag(&b,&old,.Release))
	testing.expect(t,!reject_geometry(&b.g,open) && adjust_frame(&keys,b.target,&b.g,.Commit))
	finish_adjustment(t,&b,110,92,120,80,false)

	// A submitted frame quarantines the old record. The controller starts a
	// new one on the same window, output and input. Both have their first
	// adjustment, but the old hold still belongs only to the old record.
	b = drag_bench(t)
	testing.expect(t,drag_press(&b,223,130) && drag_point(&b,243,130))
	shown, ticket := drag_submit(t,&b,1)
	old = b.d
	b.d = {}
	revoke(&b,false)
	quarantined := b.g
	testing.expect(t,quarantined.generation == 0 && quarantined.active == shown && quarantined.pending == ticket)
	keys = {}
	testing.expect(t,!begin_frame_adjust(&keys,b.target,.Move,&b.ws,&b.scene,&b.g))
	ok: bool
	b.g, ok = start_geometry(10,7,b.scene.extent,b.scene.views[1].content.area)
	testing.expect(t,ok && begin_frame_adjust(&keys,b.target,.Move,&b.ws,&b.scene,&b.g))
	testing.expect(t,adjust_frame(&keys,b.target,&b.g,.Right))
	before := b.g
	spare = old
	testing.expect(t,!late_drag(&b,&spare,.Cancel) && !late_drag(&b,&old,.Release) && b.g == before)
	testing.expect(t,!finish_geometry(&b.g,ticket,true) && !reject_geometry(&b.g,shown) && b.g == before)
	saved := quarantined
	testing.expect(t,!finish_geometry(&quarantined,ticket,true) && !reject_geometry(&quarantined,shown) && quarantined == saved)
	testing.expect(t,adjust_frame(&keys,b.target,&b.g,.Commit))
	finish_adjustment(t,&b,110,92,120,80,false)
}

@(test)
hiding_a_window_retires_its_adjustment_without_the_input_paths :: proc(t: ^testing.T) {
	// Hiding cancels geometry directly and knows nothing of either handle.
	b := drag_bench(t)
	key := Window_Key{3,2,10}
	w := start_lifetime(key,.Document)
	testing.expect(t,drag_press(&b,223,130) && drag_point(&b,243,130))
	old := b.d
	b.d = {}
	bound := Window_Bindings{key=key,geometry=b.g}
	testing.expect(t,suspend_window(&w,&bound) && restore_window(&w,key))
	b.g = bound.geometry
	b.target.input += 1
	keys: Frame_Adjust
	testing.expect(t,begin_frame_adjust(&keys,b.target,.Move,&b.ws,&b.scene,&b.g))
	testing.expect(t,adjust_frame(&keys,b.target,&b.g,.Right))
	before := b.g
	testing.expect(t,!late_drag(&b,&old,.Release) && old == {} && b.g == before)
	testing.expect(t,adjust_frame(&keys,b.target,&b.g,.Commit))
	finish_adjustment(t,&b,110,92,120,80,false)
}

@(test)
an_adjustment_never_matches_another_window_output_or_workspace :: proc(t: ^testing.T) {
	// Each bench issues its own first serial.
	for i in 0..<4 {
		a, b := drag_bench(t), drag_bench(t)
		testing.expect(t,drag_press(&a,223,130) && drag_point(&a,243,130))
		switch i {
		case 0: // The peer, after it was raised.
			live := []Frame_Binding{{9,1,{150,100},0,false,{}},{10,2,{120,80},1,false,{}}}
			order := []Frame_Position{{10,{100,80}},{9,{180,60}}}
			testing.expect(t,arrange_frames(&b.scene,3,1,{400,300},b.scene.work,b.scene.metrics,live,order))
			drag_members(t,&b,b.ws.members[0])
			b.target.window = 9
		case 1: b.ws.output, b.target.output = 8,8
		case 2: b.ws.id, b.scene.workspace, b.target.workspace = 2,2,2
		case 3: b.ws.scene, b.scene.layout.generation, b.target.scene = 4,4,4
		}
		ok: bool
		b.g, ok = start_geometry(b.target.window,b.target.output,b.scene.extent,b.scene.views[1].content.area)
		keys: Frame_Adjust
		testing.expect(t,ok && begin_frame_adjust(&keys,b.target,.Move,&b.ws,&b.scene,&b.g))
		testing.expect(t,adjust_frame(&keys,b.target,&b.g,.Right) && keys.serial == a.d.adjust.serial)
		before, held := b.g, a.d.adjust
		testing.expect(t,!late_drag(&b,&a.d,.Release) && a.d == {} && b.g == before)
		testing.expect(t,!adjust_frame(&held,b.target,&b.g,.Commit) && b.g == before)
		testing.expect(t,adjust_frame(&keys,b.target,&b.g,.Commit) && b.g.final)
	}
}

@(test)
direct_previews_and_exhausted_serials_leave_no_owner_behind :: proc(t: ^testing.T) {
	b := drag_bench(t)
	testing.expect(t,drag_press(&b,223,130) && drag_point(&b,243,130) && b.g.owner.serial == 1)
	old := b.d
	cancel_geometry(&b.g)
	// A preview that did not come from an adjustment cannot inherit one.
	testing.expect(t,preview_geometry(&b.g,{110,92,120,80},false) && b.g.owner == {})
	before := b.g
	testing.expect(t,!late_drag(&b,&old,.Cancel) && b.g == before)
	empty: Frame_Adjust
	testing.expect(t,!adjust_owns(&empty,&b.g) && !adjust_frame(&empty,b.target,&b.g,.Cancel) && b.g == before)

	b = drag_bench(t)
	b.ws.adjust_serial = max(u64)-1
	testing.expect(t,direct_frame_step(b.target,.Move,.Right,&b.ws,&b.scene,&b.g))
	finish_adjustment(t,&b,110,92,120,80,false)
	drag_scene(t,&b,{10,{108,80}},{120,80},2)
	drag_members(t,&b,b.ws.members[0])
	ws := b.ws
	before = b.g
	testing.expect(t,!begin_frame_adjust(&empty,b.target,.Move,&b.ws,&b.scene,&b.g))
	testing.expect(t,empty == {} && b.g == before && b.ws == ws)
}
