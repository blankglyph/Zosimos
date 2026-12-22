#+build !freestanding
package compositor

import "core:testing"
import "os:render"
import "os:tiling"

@(test)
minimize_withdraws_input_before_reflow_and_waits_to_restore :: proc(t: ^testing.T) {
	testing.expect(t,probe_minimize(41,12))
}

@(private)
next_tile_ticket :: proc(ws: ^Mode_Workspace) -> render.Output_Ticket {
	return {ws.output,ws.last+1,{1,2,ws.last+1}}
}

@(private)
hide_tile :: proc(t: ^testing.T, ws: ^Mode_Workspace, scene: ^Frame_Scene, id: Window_Id) -> Window_Lifetime {
	w := start_lifetime({ws.scene,2,id},.Document)
	b := Window_Bindings{key=w.key}
	ticket := next_tile_ticket(ws)
	testing.expect(t,minimize_tile(ws,scene,&w,&b,ticket) && finish_mode(ws,scene,ticket,true,&w))
	return w
}

@(private)
restore_builtin :: proc(t: ^testing.T, ws: ^Mode_Workspace, scene: ^Frame_Scene, w: ^Window_Lifetime,
                        ready: []Frame_Binding, presented := true) {
	req, ok := mode_request(ws,scene,{},w)
	out: [tiling.LIMIT]tiling.Rect
	tiles := out[:req.count]
	ticket := next_tile_ticket(ws)
	testing.expect(t,ok && tiling.builtin(tile_input(&req),req.preference,tiles) == .Ok)
	testing.expect(t,stage_mode(ws,scene,{},&req,tiles,ready,ticket,w))
	testing.expect(t,w.phase == .Hidden && finish_mode(ws,scene,ticket,presented,w))
}

@(test)
explicit_promotion_overrides_hidden_master_after_arrival_and_close :: proc(t: ^testing.T) {
	ws, scene := start_tiled(t)
	saved := ws.floating[0]
	w := hide_tile(t,&ws,&scene,10)
	frames := []Frame_Binding{{9,4,{48,56},0,false,{}},{11,5,{48,56},2,false,{}}}
	order := []Frame_Position{{9,{0,0}},{11,{50,0}}}
	live := []Mode_Member{{window=11},{window=9},{window=10,minimized=true}}
	testing.expect(t,arrange_frames(&scene,3,ws.base,scene.extent,scene.work,scene.metrics,frames,order))
	testing.expect(t,remember_layout(&ws,&scene,live))
	before, valid := mode_request(&ws,&scene,{},&w)
	testing.expect(t,valid && before.windows[0].id == 10 && before.windows[2].id == 11)
	testing.expect(t,!promote_tile(&ws,10) && promote_tile(&ws,11))
	testing.expect(t,ws.members[0].window == 11 && ws.floating[2] == saved)
	// Closing the old sibling cannot bring it back in the restore.
	testing.expect(t,arrange_frames(&scene,3,ws.base,scene.extent,scene.work,scene.metrics,frames[1:],order[1:]))
	live[1] = live[2]
	testing.expect(t,remember_layout(&ws,&scene,live[:2]))
	tiles: [3]tiling.Rect
	testing.expect(t,tiling.builtin(tile_input(&before),before.preference,tiles[:]) == .Ok)
	testing.expect(t,!stage_mode(&ws,&scene,{},&before,tiles[:],nil,next_tile_ticket(&ws),&w))
	restore_builtin(t,&ws,&scene,&w,[]Frame_Binding{{10,6,{48,56},1,false,{}}})
	testing.expect(t,ws.count == 2 && ws.floating[1] == saved && frame_hit(&scene,{10,20}).hit.window == 11 &&
	               frame_hit(&scene,{60,20}).hit.window == 10)
}

@(test)
restore_requires_same_owner_fresh_binding_and_confirmation :: proc(t: ^testing.T) {
	ws, scene := start_tiled(t)
	w := hide_tile(t,&ws,&scene,10)
	before := scene
	other := w
	other.key.owner += 1
	_, wrong := mode_request(&ws,&scene,{},&other)
	req, ok := mode_request(&ws,&scene,{},&w)
	tiles: [2]tiling.Rect
	testing.expect(t,!wrong && ok && tiling.builtin(tile_input(&req),req.preference,tiles[:]) == .Ok)
	ticket := next_tile_ticket(&ws)
	testing.expect(t,!stage_mode(&ws,&scene,{},&req,tiles[:],nil,ticket,&w))
	ready := []Frame_Binding{{10,5,{48,56},1,false,{}}}
	testing.expect(t,!stage_mode(&ws,&scene,{},&req,tiles[:],ready,ticket,&other))
	testing.expect(t,stage_mode(&ws,&scene,{},&req,tiles[:],ready,ticket,&w))
	testing.expect(t,!finish_mode(&ws,&scene,ticket,true,&other) && scene == before)
	testing.expect(t,finish_mode(&ws,&scene,ticket,false,&w) && w.phase == .Hidden && scene == before)
	testing.expect(t,!finish_mode(&ws,&scene,ticket,true,&w) && ws.members[0].minimized)
	restore_builtin(t,&ws,&scene,&w,ready)
	testing.expect(t,w.phase == .Visible && !ws.members[0].minimized)
}

@(test)
failed_fit_offers_reachable_floating_restore_without_peer_resize :: proc(t: ^testing.T) {
	ws, scene := start_tiled(t)
	w := hide_tile(t,&ws,&scene,10)
	frames := []Frame_Binding{{9,4,{48,56},0,false,{}}}
	live := []Mode_Member{{window=10,minimized=true,minimum={70,28}},{window=9}}
	testing.expect(t,arrange_frames(&scene,3,ws.base,scene.extent,{4,5,60,45},scene.metrics,frames,[]Frame_Position{{9,{0,0}}}))
	testing.expect(t,remember_layout(&ws,&scene,live))
	submit_builtin(t,&ws,&scene,[]Frame_Binding{{9,6,{58,41},0,false,{}}})
	peer := scene.views[0]
	req, ok := mode_request(&ws,&scene,{},&w)
	tiles: [2]tiling.Rect
	testing.expect(t,ok && tiling.builtin(tile_input(&req),req.preference,tiles[:]) == .No_Fit)
	ticket := next_tile_ticket(&ws)
	ready := Frame_Binding{10,7,{69,28},1,false,{}}
	testing.expect(t,!restore_floating_tile(&ws,&scene,&w,ready,ticket))
	ready.image[0] = 70
	testing.expect(t,restore_floating_tile(&ws,&scene,&w,ready,ticket) && w.phase == .Hidden)
	testing.expect(t,finish_mode(&ws,&scene,ticket,true,&w) && ws.members[0].floating_exception)
	testing.expect(t,scene.views[0] == peer && scene.layout.windows[1].area.x == 4 &&
	               scene.layout.windows[1].area.width == 60 && frame_hit(&scene,{6,14}).hit.window == 10)
}

@(test)
monocle_minimize_shows_peer_and_restore_selects_returning_tile :: proc(t: ^testing.T) {
	ws, scene := start_tiled(t)
	testing.expect(t,choose_monocle(&ws,10))
	submit_builtin(t,&ws,&scene,[]Frame_Binding{{10,5,{98,56},1,false,{}}})
	w := hide_tile(t,&ws,&scene,10)
	testing.expect(t,ws.only == 9 && ws.preference.layout == tiling.MONOCLE)
	submit_builtin(t,&ws,&scene,[]Frame_Binding{{9,6,{98,56},0,false,{}}})
	testing.expect(t,frame_hit(&scene,{10,20}).hit.window == 9)
	ready := []Frame_Binding{{10,7,{98,56},1,false,{}}}
	restore_builtin(t,&ws,&scene,&w,ready,false)
	testing.expect(t,ws.only == 9 && w.phase == .Hidden)
	restore_builtin(t,&ws,&scene,&w,ready)
	testing.expect(t,ws.only == 10 && scene.views[0].covered && frame_hit(&scene,{10,20}).hit.window == 10)
}

@(test)
discarded_hide_keeps_the_old_scene_but_never_revives_input :: proc(t: ^testing.T) {
	ws, scene := start_tiled(t)
	before := scene
	w := start_lifetime({ws.scene,1,10},.Document)
	b := Window_Bindings{key=w.key}
	ticket := next_tile_ticket(&ws)
	testing.expect(t,bind_events(&b.inbox,.Keys,1) && minimize_tile(&ws,&scene,&w,&b,ticket))
	testing.expect(t,!finish_mode(&ws,&scene,ticket,false) && w.phase == .Hidden)
	testing.expect(t,finish_mode(&ws,&scene,ticket,false,&w) && w.phase == .Visible && scene == before)
	testing.expect(t,!ws.members[0].minimized && !b.inbox.queues[.Keys].active && !bind_events(&b.inbox,.Keys,1))
}

@(test)
closing_during_withdrawal_drops_the_saved_place :: proc(t: ^testing.T) {
	ws, scene := start_tiled(t)
	saved := ws.floating[1]
	w := start_lifetime({ws.scene,1,10},.Document)
	b := Window_Bindings{key=w.key}
	ticket := next_tile_ticket(&ws)
	testing.expect(t,minimize_tile(&ws,&scene,&w,&b,ticket) && retire_window(&w,&b))
	testing.expect(t,finish_mode(&ws,&scene,ticket,true,&w))
	testing.expect(t,ws.count == 1 && ws.members[0].window == 9 && ws.floating[0] == saved)
	_, valid := mode_request(&ws,&scene,{},&w)
	testing.expect(t,!valid && w.phase == .Retired)
}

@(test)
last_tile_can_be_restored_after_switch_cancellation :: proc(t: ^testing.T) {
	ws, scene := start_tiled(t)
	w := hide_tile(t,&ws,&scene,10)
	hide_tile(t,&ws,&scene,9)
	submit_builtin(t,&ws,&scene,nil)
	testing.expect(t,scene.layout.count == 0 && ws.count == 2)
	gesture: Window_Switch
	history: Frame_History
	buffer: Switch_Buffer
	spaces := [1]Switch_Workspace{switch_workspace(&ws)}
	view, valid := switch_view(&buffer,{ws.scene,2,0,ws.id,spaces[:]})
	testing.expect(t,valid && step_switch(&gesture,view,&history,.Forward))
	choice := finish_switch(&gesture,view,.Commit)
	testing.expect(t,switch_restores_tile(&gesture,choice,view,&ws,&w))
	testing.expect(t,step_switch(&gesture,view,&history,.Forward))
	finish_switch(&gesture,view,.Cancel)
	testing.expect(t,!switch_restores_tile(&gesture,choice,view,&ws,&w) && w.phase == .Hidden)
	restore_builtin(t,&ws,&scene,&w,[]Frame_Binding{{10,5,{98,56},1,false,{}}})
	testing.expect(t,scene.layout.count == 1 && scene.layout.windows[0].area == scene.work)
}

@(test)
recursive_restore_preserves_branch_and_unchanged_editor :: proc(t: ^testing.T) {
	ws, scene := start_tiled(t)
	frames := []Frame_Binding{{10,3,{48,56},1,false,{}},{9,5,{48,26},0,false,{}},{11,6,{48,26},2,false,{}}}
	order := []Frame_Position{{10,{0,0}},{9,{50,0}},{11,{50,30}}}
	testing.expect(t,arrange_frames(&scene,3,ws.base,scene.extent,scene.work,scene.metrics,frames,order))
	testing.expect(t,remember_layout(&ws,&scene,[]Mode_Member{{window=10},{window=9},{window=11}}))
	testing.expect(t,choose_tiles(&ws,{layout=tiling.RECURSIVE}))
	req, ok := mode_request(&ws,&scene,{})
	testing.expect(t,ok)
	tree: tiling.Split_State
	out: [3]tiling.Rect
	for edit, i in ([]tiling.Split_Edit{
		{action=.Begin,window=10},{action=.Insert,target=10,window=9,share=500},
		{action=.Insert,target=9,window=11,axis=.Below,share=500},
	}) {
		input := tile_input(&req)
		input.windows = input.windows[:i+1]
		testing.expect(t,tiling.plan_split(&tree,input,edit,out[:i+1]) == .Ok)
	}
	original, editor := tree,scene.views[0]
	w := hide_tile(t,&ws,&scene,9)
	req, ok = mode_request(&ws,&scene,{})
	testing.expect(t,ok && req.count == 2 && tiling.plan_split(&tree,tile_input(&req),{},out[:2]) == .Ok)
	ticket := next_tile_ticket(&ws)
	testing.expect(t,stage_mode(&ws,&scene,{},&req,out[:2],[]Frame_Binding{{11,7,{48,56},2,false,{}}},ticket))
	testing.expect(t,finish_mode(&ws,&scene,ticket,true) && scene.layout.windows[1].area == {50,0,50,60})
	req, ok = mode_request(&ws,&scene,{},&w)
	testing.expect(t,ok && tiling.plan_split(&tree,tile_input(&req),{},out[:]) == .Ok)
	ticket = next_tile_ticket(&ws)
	frames[1].mapping, frames[2].mapping = 8,9
	testing.expect(t,stage_mode(&ws,&scene,{},&req,out[:],frames[1:],ticket,&w))
	testing.expect(t,finish_mode(&ws,&scene,ticket,true,&w) && tree == original && scene.views[0] == editor)
	testing.expect(t,frame_hit(&scene,{60,15}).hit.window == 9 && frame_hit(&scene,{60,45}).hit.window == 11)
}
