#+build !freestanding
package compositor

import "core:testing"
import "os:render"
import "os:tiling"

@(test)
tile_order_survives_restacking_and_appends_new_lifetimes :: proc(t: ^testing.T) {
	ws, scene := setup_mode(t,2)
	normal := ws.floating
	testing.expect(t, promote_tile(&ws,9) && ws.floating[0] == normal[1])
	testing.expect(t, !swap_tiles(&ws,9,111))
	// A new client at the back of the stack must not steal the master.
	frames := []Frame_Binding{{11,1,{20,20},2,false,{}},{10,2,{40,30},1,false,{}},{9,1,{60,25},0,false,{}}}
	order := []Frame_Position{{11,{1,1}},{10,{16,12}},{9,{9,6}}}
	testing.expect(t, arrange_frames(&scene,3,scene.layout.revision,scene.extent,scene.work,scene.metrics,frames,order,2))
	testing.expect(t, remember_layout(&ws,&scene,[]Mode_Member{{window=11},{window=10},{window=9}}))
	req, ok := mode_request(&ws,&scene,{})
	testing.expect(t, ok && req.windows[0].id == 9 && req.windows[1].id == 10 && req.windows[2].id == 11)
	testing.expect(t, ws.floating[0] == normal[1] && ws.floating[1] == normal[0])
	testing.expect(t, swap_tiles(&ws,9,10) && ws.floating[0] == normal[0] && ws.floating[1] == normal[1])
}

@(test)
independent_policy_uses_controller_limits_and_replacement_rejects_old_replies :: proc(t: ^testing.T) {
	ws, scene := setup_mode(t,2)
	live := []Mode_Member{{window=10,minimum={30,20}},{window=9,maximum={50,40}}}
	testing.expect(t, remember_layout(&ws,&scene,live))
	// This layout identifier has no built-in implementation.
	testing.expect(t, choose_tiles(&ws,{layout=77,gap=3}))
	req, ok := mode_request(&ws,&scene,{})
	input := tile_input(&req)
	testing.expect(t, ok && input.windows[0].minimum == {32,24} && input.windows[1].maximum == {52,44})
	tiles := []tiling.Rect{{0,0,41,40},{48,8,50,40}}
	testing.expect(t, tiling.builtin(input,req.preference,tiles) == .Unknown_Layout)
	ready := []Frame_Binding{{10,3,{39,36},1,false,{}},{9,4,{48,36},0,false,{}}}
	ticket := render.Output_Ticket{7,1,{1,2,3}}
	testing.expect(t, invalidate_tile_plan(&ws))
	testing.expect(t, !stage_mode(&ws,&scene,{},&req,tiles,ready,ticket))
	req, ok = mode_request(&ws,&scene,{})
	before := scene
	for bad in ([]tiling.Rect{{0,0,30,40},{5,0,41,40},{0,0,55,40},{0,0,41,61}}) {
		tiles[0] = bad
		testing.expect(t, !stage_mode(&ws,&scene,{},&req,tiles,ready,ticket))
	}
	testing.expect(t, ok && ws.ticket == {} && scene == before)
	tiles[0] = {0,0,41,40}
	testing.expect(t, stage_mode(&ws,&scene,{},&req,tiles,ready,ticket) && finish_mode(&ws,&scene,ticket,true))
	testing.expect(t, scene.layout.windows[1].area == {0,0,41,40} && scene.layout.windows[0].area == {48,8,50,40})
}

@(test)
builtin_respects_scaled_controls_and_small_client_maximum :: proc(t: ^testing.T) {
	ws, scene := setup_mode(t,1)
	scene.metrics.percent = 200
	live := []Mode_Member{{window=10,maximum={4,34}},{window=9}}
	testing.expect(t, remember_layout(&ws,&scene,live))
	req, ok := mode_request(&ws,&scene,{})
	tiles: [2]tiling.Rect
	testing.expect(t, ok && tiling.builtin(tile_input(&req),req.preference,tiles[:]) == .Ok)
	testing.expect(t, tiles[0] == {0,0,22,42} && tiles[1] == {22,0,78,60})
	ready := []Frame_Binding{{10,3,{4,34},1,false,{}},{9,4,{74,52},0,false,{}}}
	ticket := render.Output_Ticket{7,1,{1,2,3}}
	testing.expect(t, stage_mode(&ws,&scene,{},&req,tiles[:],ready,ticket))
	testing.expect(t, ws.candidate.views[1].image == {4,34} && ws.candidate.layout.windows[1].area.width == 22)
}

@(test)
recursive_policy_uses_normal_admission_and_preserves_a_floating_arrival :: proc(t: ^testing.T) {
	ws, scene := setup_mode(t,1)
	testing.expect(t, choose_tiles(&ws,{layout=tiling.RECURSIVE}))
	live := []Mode_Member{{window=10},{window=9,floating_exception=true}}
	testing.expect(t, remember_layout(&ws,&scene,live) && !promote_tile(&ws,9))
	req, ok := mode_request(&ws,&scene,{})
	testing.expect(t, ok && req.count == 1 && req.windows[0].id == 10)
	draft: tiling.Split_State
	tiles: [2]tiling.Rect
	testing.expect(t, tiling.plan_split(&draft,tile_input(&req),{action=.Begin,window=10},tiles[:1]) == .Ok)
	ticket := render.Output_Ticket{7,1,{1,2,3}}
	saved := scene.views[0]
	bindings := []Frame_Binding{{10,3,{98,56},1,false,{}}}
	testing.expect(t, stage_mode(&ws,&scene,{},&req,tiles[:1],bindings,ticket) && finish_mode(&ws,&scene,ticket,true))
	testing.expect(t, scene.views[0] == saved)
	confirmed := draft
	live[1].floating_exception = false
	testing.expect(t, remember_layout(&ws,&scene,live))
	req, ok = mode_request(&ws,&scene,{})
	testing.expect(t, ok && req.count == 2)
	edit := tiling.Split_Edit{action=.Insert,target=10,window=9,share=500}
	testing.expect(t, tiling.plan_split(&draft,tile_input(&req),edit,tiles[:]) == .Ok)
	ticket.sequence += 1
	bindings = []Frame_Binding{{10,4,{48,56},1,false,{}},{9,5,{48,56},0,false,{}}}
	before := scene
	testing.expect(t, !stage_mode(&ws,&scene,{},&req,tiles[:],bindings[:1],ticket))
	testing.expect(t, invalidate_tile_plan(&ws) && !stage_mode(&ws,&scene,{},&req,tiles[:],bindings,ticket))
	req, ok = mode_request(&ws,&scene,{})
	testing.expect(t, ok && stage_mode(&ws,&scene,{},&req,tiles[:],bindings,ticket))
	testing.expect(t, finish_mode(&ws,&scene,ticket,false) && scene == before && !tiling.split_member(&confirmed,9))
	testing.expect(t, tiling.split_member(&draft,9) && ws.floating[1].image == saved.image)
}
