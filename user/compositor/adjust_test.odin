#+build !freestanding
package compositor

import "core:testing"
import "os:render"
import "os:tiling"

@(test)
keyboard_adjust_cancels_while_client_stalls :: proc(t: ^testing.T) {
	testing.expect(t,probe_keyboard_adjust(41,12))
}

@(test)
adjust_keys_reserve_fresh_shortcuts_and_drain_their_releases :: proc(t: ^testing.T) {
	keys: Adjust_Keys
	state: Keymap
	testing.expect(t,adjust_key(&keys,&state,{35,1},false) == .Pass)
	translate(&state,{125,1})
	testing.expect(t,adjust_key(&keys,&state,{35,1},false) == .Shrink_Master)
	translate(&state,{125,0})
	testing.expect(t,adjust_key(&keys,&state,{35,2},false) == .Consume)
	testing.expect(t,adjust_key(&keys,&state,{35,0},false) == .Consume)
	translate(&state,{105,1})
	testing.expect(t,adjust_key(&keys,&state,{105,0},true) == .Pass)
	testing.expect(t,adjust_key(&keys,&state,{28,1},true) == .Commit)
	testing.expect(t,adjust_key(&keys,&state,{28,0},false) == .Consume)
	translate(&state,{125,1})
	translate(&state,{42,1})
	testing.expect(t,adjust_key(&keys,&state,{36,1},false) == .Next)
	testing.expect(t,adjust_key(&keys,&state,{35,1},false) == .More_Masters)
	translate(&state,{42,0})
	translate(&state,{29,1})
	testing.expect(t,adjust_key(&keys,&state,{28,1},false) == .Promote)
	testing.expect(t,adjust_key(&keys,&state,{38,1},false) == .Pass)
}

@(test)
keyboard_resize_clamps_the_chosen_edge_and_commits_only_the_latest_size :: proc(t: ^testing.T) {
	ws, scene := setup_mode(t,1)
	ws.members[0].minimum, ws.members[0].maximum = {32,20},{44,32}
	target := Adjust_Target{3,1,7,1,10}
	g, ok := start_geometry(10,7,scene.extent,scene.views[1].content.area)
	a: Frame_Adjust
	testing.expect(t,ok && begin_frame_adjust(&a,target,.Resize,&ws,&scene,&g,{.Left,.Top}))
	testing.expect(t,adjust_frame(&a,target,&g,.Left) && adjust_frame(&a,target,&g,.Up))
	testing.expect(t,g.desired == {13,13,44,32})
	testing.expect(t,adjust_frame(&a,target,&g,.Right,true) && adjust_frame(&a,target,&g,.Down,true))
	_, early := next_geometry(&g,{1,true,false})
	testing.expect(t,!early && adjust_frame(&a,target,&g,.Commit))
	change, sent := next_geometry(&g,{2,true,false})
	testing.expect(t,sent && change.resize && change.area == {14,14,43,31} && a == {})
}

@(test)
reset_cancels_adjustment_even_with_a_late_output :: proc(t: ^testing.T) {
	ws, scene := setup_mode(t,1)
	target := Adjust_Target{3,1,7,1,10}
	g, ok := start_geometry(10,7,scene.extent,scene.views[1].content.area)
	original := g.confirmed
	a: Frame_Adjust
	testing.expect(t,ok && begin_frame_adjust(&a,target,.Move,&ws,&scene,&g))
	testing.expect(t,adjust_frame(&a,target,&g,.Right))
	change, sent := next_geometry(&g,{1,false,false})
	ticket := render.Output_Ticket{7,1,{1,2,3}}
	testing.expect(t,sent && stage_geometry(&g,change,{40,30},ticket))
	target.input += 1
	testing.expect(t,adjust_frame(&a,target,&g,.Commit) && a == {} && g.desired == original)
	testing.expect(t,finish_geometry(&g,ticket,true) && g.confirmed != original)
	back, restore := next_geometry(&g,{2,false,false})
	testing.expect(t,restore && !back.resize && back.area == original)
}

@(test)
keyboard_master_preview_and_direct_shortcuts_use_the_same_policy :: proc(t: ^testing.T) {
	ws, scene := start_tiled(t)
	target := Adjust_Target{3,1,7,1,10}
	a: Layout_Adjust
	out: Layout_Feedback
	testing.expect(t,begin_layout_adjust(&a,target,.Resize,&ws,&scene))
	testing.expect(t,adjust_layout(&a,target,&ws,&scene,.Right,&out))
	testing.expect(t,project_adjustment(&a,target,&ws,&scene,&out,false) && out.tiles[0].width == 55)
	testing.expect(t,ws.preference.split == 500 && adjust_layout(&a,target,&ws,&scene,.Cancel,&out))
	testing.expect(t,a == {} && out == {} && ws.preference.split == 500)
	testing.expect(t,direct_tile_action(target,.Grow_Master,&ws,&scene,&out))
	testing.expect(t,out.tiles[0].width == 55 && ws.preference.split == 550 && scene.layout.windows[1].area.width == 50)
	submit_builtin(t,&ws,&scene,[]Frame_Binding{{10,5,{53,56},1,false,{}},{9,6,{43,56},0,false,{}}})
	testing.expect(t,scene.layout.windows[1].area.width == 55)
	testing.expect(t,begin_layout_adjust(&a,target,.Move,&ws,&scene))
	testing.expect(t,adjust_layout(&a,target,&ws,&scene,.Right,&out))
	testing.expect(t,adjust_layout(&a,target,&ws,&scene,.Commit,&out) && ws.members[0].window == 9 && out.windows[1] == 10)
}

@(test)
keyboard_pair_preview_leaves_no_pending_offer_on_escape_or_unlink :: proc(t: ^testing.T) {
	ws, scene := linked_scene(t)
	target := Adjust_Target{3,1,7,1,10}
	a: Layout_Adjust
	out: Layout_Feedback
	testing.expect(t,begin_layout_adjust(&a,target,.Resize,&ws,&scene))
	testing.expect(t,adjust_layout(&a,target,&ws,&scene,.Left,&out,true))
	testing.expect(t,project_adjustment(&a,target,&ws,&scene,&out,false) && out.tiles[0].width == 59)
	testing.expect(t,ws.divider == {} && adjust_layout(&a,target,&ws,&scene,.Cancel,&out))
	testing.expect(t,ws.pairs[0].areas[0].width == 60)
	testing.expect(t,begin_layout_adjust(&a,target,.Resize,&ws,&scene))
	testing.expect(t,adjust_layout(&a,target,&ws,&scene,.Right,&out) && unlink_pair(&ws,10))
	testing.expect(t,!adjust_layout(&a,target,&ws,&scene,.Commit,&out) && ws.divider == {} && a == {})
}

@(test)
keyboard_recursive_edit_is_a_draft_and_does_not_detach_a_tile :: proc(t: ^testing.T) {
	ws, scene := start_tiled(t)
	target := Adjust_Target{3,1,7,1,10}
	tree: tiling.Split_State
	windows := []tiling.Window{{id=10},{id=9}}
	input := tiling.Input{windows=windows[:1],work=tiling.Rect(scene.work)}
	tiles: [2]tiling.Rect
	testing.expect(t,tiling.plan_split(&tree,input,{action=.Begin,window=10},tiles[:1]) == .Ok)
	input.windows = windows
	testing.expect(t,tiling.plan_split(&tree,input,{action=.Insert,target=10,window=9,share=500},tiles[:]) == .Ok)
	ws.preference = {layout=tiling.RECURSIVE}
	a: Layout_Adjust
	out: Layout_Feedback
	original := tree
	testing.expect(t,begin_layout_adjust(&a,target,.Resize,&ws,&scene,&tree))
	testing.expect(t,adjust_layout(&a,target,&ws,&scene,.Left,&out))
	testing.expect(t,adjust_layout(&a,target,&ws,&scene,.Commit,&out,tree=&tree))
	testing.expect(t,out.tiles[0].width == 45 && out.draft != original && tree == original && ws.applied == .Tiling)
}

@(test)
keyboard_adjust_rejects_stale_and_ineligible_targets :: proc(t: ^testing.T) {
	ws, scene := start_tiled(t)
	target := Adjust_Target{3,1,7,1,10}
	g, ok := start_geometry(10,7,scene.extent,scene.views[1].content.area)
	a: Layout_Adjust
	f: Frame_Adjust
	out: Layout_Feedback
	testing.expect(t,ok && !begin_frame_adjust(&f,target,.Move,&ws,&scene,&g))
	testing.expect(t,begin_layout_adjust(&a,target,.Resize,&ws,&scene))
	testing.expect(t,adjust_layout(&a,target,&ws,&scene,.Right,&out))
	testing.expect(t,swap_tiles(&ws,10,9) && !adjust_layout(&a,target,&ws,&scene,.Commit,&out))
	testing.expect(t,a == {} && ws.preference.split == 500)
	ws.visibility = .Fullscreen
	testing.expect(t,!begin_layout_adjust(&a,target,.Resize,&ws,&scene))
}

@(test)
direct_layout_commands_validate_visible_results_and_preserve_the_master_side :: proc(t: ^testing.T) {
	ws, scene := setup_mode(t,2)
	submit_builtin(t,&ws,&scene,[]Frame_Binding{{10,3,{48,56},1,false,{}},{9,4,{48,56},0,false,{}}})
	target := Adjust_Target{3,1,7,2,9}
	out: Layout_Feedback
	a: Layout_Adjust
	testing.expect(t,begin_layout_adjust(&a,target,.Resize,&ws,&scene))
	testing.expect(t,adjust_layout(&a,target,&ws,&scene,.Right,&out) && a.preference.split == 450)
	testing.expect(t,adjust_layout(&a,target,&ws,&scene,.Cancel,&out))
	testing.expect(t,direct_tile_action(target,.Promote,&ws,&scene,&out) && out.windows[0] == 9)
	submit_builtin(t,&ws,&scene,nil)
	testing.expect(t,direct_tile_action(target,.More_Masters,&ws,&scene,&out) && ws.preference.masters == 2)
	testing.expect(t,!direct_tile_action(target,.Previous,&ws,&scene,&out))
}
