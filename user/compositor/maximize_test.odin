#+build !freestanding
package compositor

import "core:testing"
import "os:render"
import "os:tiling"

@(private)
submit_builtin :: proc(t: ^testing.T, ws: ^Mode_Workspace, scene: ^Frame_Scene,
                       ready: []Frame_Binding, present := true, intent := Mode_Intent{}) {
	req, ok := mode_request(ws,scene,intent)
	testing.expect(t,ok)
	scratch: [tiling.LIMIT]tiling.Rect
	tiles := scratch[:0]
	if intent.mode == .Tiling {
		tiles = scratch[:req.count]
		testing.expect(t,tiling.builtin(tile_input(&req),req.preference,tiles) == .Ok)
	}
	ticket := render.Output_Ticket{ws.output,ws.last+1,{1,2,ws.last+1}}
	testing.expect(t,stage_mode(ws,scene,intent,&req,tiles,ready,ticket))
	testing.expect(t,finish_mode(ws,scene,ticket,present))
}

@(private)
start_tiled :: proc(t: ^testing.T) -> (Mode_Workspace,Frame_Scene) {
	ws, scene := setup_mode(t,1)
	submit_builtin(t,&ws,&scene,[]Frame_Binding{{10,3,{48,56},1,false,{}},{9,4,{48,56},0,false,{}}})
	return ws,scene
}

@(test)
maximizing_waits_for_visible_restore_before_focus :: proc(t: ^testing.T) {
	testing.expect(t,probe_maximize(41,12))
}

@(test)
monocle_keeps_the_chosen_layout_until_explicit_exit :: proc(t: ^testing.T) {
	ws, scene := start_tiled(t)
	normal, split, saved := ws.floating,scene.layout.windows,ws.preference
	testing.expect(t,choose_monocle(&ws,10))
	submit_builtin(t,&ws,&scene,[]Frame_Binding{{10,5,{98,56},1,false,{}}})
	testing.expect(t,ws.only == 10 && !ws.members[0].maximized && !restore_tiles(&ws))
	testing.expect(t,!select_tile(&ws,2,9) && !maximize_tile(&ws,9))
	testing.expect(t,select_tile(&ws,1,9))
	submit_builtin(t,&ws,&scene,[]Frame_Binding{{9,6,{98,56},0,false,{}}})
	testing.expect(t,scene.views[1].covered && !scene.views[0].covered && frame_hit(&scene,{75,32}).hit.window == 9)
	testing.expect(t,select_tile(&ws,1,10))
	// Both enlarged images are retained. No fresh binding is necessary.
	submit_builtin(t,&ws,&scene,nil)
	testing.expect(t,ws.preference.layout == tiling.MONOCLE && frame_hit(&scene,{75,32}).hit.window == 10)
	testing.expect(t,leave_monocle(&ws) && ws.preference == saved)
	submit_builtin(t,&ws,&scene,[]Frame_Binding{{10,7,{48,56},1,false,{}},{9,8,{48,56},0,false,{}}})
	testing.expect(t,scene.layout.windows == split && ws.floating == normal && ws.only == 0)
}

@(test)
maximized_tile_refuses_bad_bindings_and_reconciles_reversal :: proc(t: ^testing.T) {
	ws, scene := start_tiled(t)
	original := scene
	testing.expect(t,maximize_tile(&ws,10))
	req, ok := mode_request(&ws,&scene,{})
	ticket := render.Output_Ticket{7,2,{1,2,2}}
	tiles := []tiling.Rect{{0,0,99,60}}
	ready := []Frame_Binding{{10,5,{98,56},1,false,{}}}
	testing.expect(t,ok && !stage_mode(&ws,&scene,{},&req,tiles,ready,ticket))
	tiles[0].width = 100
	testing.expect(t,!stage_mode(&ws,&scene,{},&req,tiles,nil,ticket))
	testing.expect(t,!stage_mode(&ws,&scene,{},&req,tiles,[]Frame_Binding{{9,5,{98,56},0,false,{}}},ticket))
	testing.expect(t,stage_mode(&ws,&scene,{},&req,tiles,ready,ticket))
	testing.expect(t,scene == original && !ws.members[0].maximized && restore_tiles(&ws))
	testing.expect(t,finish_mode(&ws,&scene,ticket,true) && ws.members[0].maximized)
	testing.expect(t,ws.only == 0 && ws.settings != ws.tiled_settings)
	submit_builtin(t,&ws,&scene,[]Frame_Binding{{10,6,{48,56},1,false,{}}})
	testing.expect(t,scene.layout.windows == original.layout.windows && !ws.members[0].maximized)
	testing.expect(t,maximize_tile(&ws,10))
	before := scene
	submit_builtin(t,&ws,&scene,ready,false)
	testing.expect(t,scene == before && !ws.members[0].maximized)
}

@(test)
maximized_size_cap_excludes_covered_pixels_and_preserves_dialogs :: proc(t: ^testing.T) {
	ws, scene := start_tiled(t)
	frames := []Frame_Binding{{10,3,{48,56},1,false,{}},{9,4,{48,56},0,false,{}},{11,7,{20,10},2,false,{}}}
	order := []Frame_Position{{10,{0,0}},{9,{50,0}},{11,{38,26}}}
	live := []Mode_Member{{window=10,maximum={58,36}},{window=9},{window=11,role=.Dialog}}
	testing.expect(t,arrange_frames(&scene,3,ws.base,scene.extent,scene.work,scene.metrics,frames,order))
	testing.expect(t,remember_layout(&ws,&scene,live) && maximize_tile(&ws,10))
	submit_builtin(t,&ws,&scene,[]Frame_Binding{{10,8,{58,36},1,false,{}}})
	testing.expect(t,scene.layout.windows[0].area == {20,10,60,40} && frame_hit(&scene,{95,28}) == {})
	_, dirty := frame_damage(scene.views[1],{0,0,8,8})
	history: Frame_History
	testing.expect(t,!dirty && !remember_frame(&history,&scene,9))
	testing.expect(t,frame_hit(&scene,{46,31}).hit.window == 11 && !select_tile(&ws,1,11))
	testing.expect(t,!select_tile(&ws,2,9) && ws.only == 10)
	ws.visibility = .Fullscreen
	_, redraw := mode_request(&ws,&scene,{})
	testing.expect(t,!redraw && !select_tile(&ws,1,9) && ws.only == 10)
}

@(test)
restore_recalculates_after_close_and_work_area_change :: proc(t: ^testing.T) {
	ws, scene := start_tiled(t)
	normal := ws.floating[0]
	testing.expect(t,maximize_tile(&ws,10))
	submit_builtin(t,&ws,&scene,[]Frame_Binding{{10,5,{98,56},1,false,{}}})
	frames := []Frame_Binding{{10,5,{98,56},1,false,{}}}
	testing.expect(t,arrange_frames(&scene,3,ws.base,scene.extent,{4,5,80,48},scene.metrics,frames,[]Frame_Position{{10,{0,0}}}))
	testing.expect(t,remember_layout(&ws,&scene,[]Mode_Member{{window=10,maximized=true}}) && restore_tiles(&ws))
	submit_builtin(t,&ws,&scene,[]Frame_Binding{{10,6,{78,44},1,false,{}}})
	testing.expect(t,scene.layout.count == 1 && scene.layout.windows[0].area == scene.work && ws.floating[0] == normal)
}

@(test)
closed_ordinary_maximize_never_transfers_to_a_replacement :: proc(t: ^testing.T) {
	ws, scene := start_tiled(t)
	testing.expect(t,maximize_tile(&ws,10))
	submit_builtin(t,&ws,&scene,[]Frame_Binding{{10,5,{98,56},1,false,{}}})
	frames := []Frame_Binding{{15,6,{48,56},1,false,{}},{9,4,{48,56},0,false,{}}}
	order := []Frame_Position{{15,{0,0}},{9,{50,0}}}
	testing.expect(t,arrange_frames(&scene,3,ws.base,scene.extent,scene.work,scene.metrics,frames,order))
	testing.expect(t,remember_layout(&ws,&scene,[]Mode_Member{{window=15},{window=9}}))
	testing.expect(t,ws.only == 0 && !maximize_tile(&ws,10))
	submit_builtin(t,&ws,&scene,nil)
	testing.expect(t,!scene.views[1].covered && !ws.members[0].maximized && !ws.members[1].maximized)
}

@(test)
monocle_preserves_floating_bounds_and_recursive_policy_preference :: proc(t: ^testing.T) {
	ws, scene := setup_mode(t,1)
	normal := ws.floating
	preference := Tile_Preference{layout=tiling.RECURSIVE,gap=3}
	testing.expect(t,choose_tiles(&ws,preference) && choose_monocle(&ws,9))
	submit_builtin(t,&ws,&scene,[]Frame_Binding{{9,3,{98,56},0,false,{}}})
	submit_builtin(t,&ws,&scene,[]Frame_Binding{{9,4,{60,25},0,false,{}}},true,{mode=.Floating})
	testing.expect(t,ws.floating == normal && ws.only == 9 && !scene.views[1].covered)
	testing.expect(t,leave_monocle(&ws) && ws.preference == preference && ws.only == 0)
}
