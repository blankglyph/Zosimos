#+build !freestanding
package compositor

import "core:testing"
import "os:render"
import "os:tiling"

@(test)
layout_switch_round_trip_reconciles_late_presentation :: proc(t: ^testing.T) {
	testing.expect(t, probe_layout_mode(41,12))
}

setup_mode :: proc(t: ^testing.T, id: u32) -> (Mode_Workspace, Frame_Scene) {
	ws := Mode_Workspace{id=id,scene=3,output=7,applied=.Floating,visibility=.Visible}
	scene := Frame_Scene{layout={generation=3}}
	frames := []Frame_Binding{{9,1,{60,25},0,false,{}},{10,2,{40,30},1,false,{}}}
	order := []Frame_Position{{9,{9,6}},{10,{16,12}}}
	testing.expect(t, arrange_frames(&scene,3,0,{100,60},{0,0,100,60},{1,2,3,6,100},frames,order,id))
	testing.expect(t, choose_tiles(&ws,{id,500,1,0}) &&
	               remember_layout(&ws,&scene,[]Mode_Member{{window=10},{window=9}}))
	return ws, scene
}

@(test)
one_toggle_preserves_independent_workspace_preferences :: proc(t: ^testing.T) {
	a, first := setup_mode(t,1)
	b, second := setup_mode(t,2)
	intent := Mode_Intent{mode=.Floating}
	testing.expect(t, choose_tiles(&b,{4,625,1,0}))
	_, redraw := mode_request(&b,&second,intent)
	testing.expect(t, !redraw && toggle_mode(&intent))
	b.visibility = .Hidden
	saved := b
	req, visible := mode_request(&a,&first,intent)
	_, hidden := mode_request(&b,&second,intent)
	testing.expect(t, visible && !hidden && b == saved && req.preference == {1,500,1,0})
	b.visibility = .Fullscreen
	_, game := mode_request(&b,&second,intent)
	testing.expect(t, !game && b.ticket == {})
	b.visibility = .Visible
	revealed, show := mode_request(&b,&second,intent)
	testing.expect(t, show && revealed.intent == req.intent && revealed.preference == {4,625,1,0})
	testing.expect(t, revealed.workspace == 2 && req.workspace == 1)
	testing.expect(t, toggle_mode(&intent))
	_, redundant := mode_request(&b,&second,intent)
	testing.expect(t, !redundant)
}

@(test)
invalid_tiles_and_stale_replies_cannot_partially_switch :: proc(t: ^testing.T) {
	ws, scene := setup_mode(t,2)
	intent := Mode_Intent{}
	req, ok := mode_request(&ws,&scene,intent)
	testing.expect(t, ok)
	tiles := []tiling.Rect{{0,0,50,60},{50,0,50,60}}
	ready := []Frame_Binding{{9,3,{48,56},0,false,{}},{10,4,{48,56},1,false,{}}}
	ticket := render.Output_Ticket{7,1,{1,2,3}}
	original, before := scene, ws
	for x in ([]u32{0,49,51,max(u32)}) {
		tiles[1].x = x
		testing.expect(t, !stage_mode(&ws,&scene,intent,&req,tiles,ready,ticket))
	}
	tiles[1].x = 50
	for invalid in ([]Frame_Binding{
		{11,4,{48,56},1,false,{}}, {9,4,{48,56},1,false,{}},
		{10,2,{48,56},1,false,{}}, {10,4,{47,56},1,false,{}},
	}) {
		testing.expect(t, !stage_mode(&ws,&scene,intent,&req,tiles,[]Frame_Binding{ready[0],invalid},ticket))
	}
	testing.expect(t, scene == original && ws == before)
	testing.expect(t, toggle_mode(&intent) && toggle_mode(&intent))
	testing.expect(t, !stage_mode(&ws,&scene,intent,&req,tiles,ready,ticket))
	req, ok = mode_request(&ws,&scene,intent)
	testing.expect(t, ok && choose_tiles(&ws,{6,500,1,0}))
	testing.expect(t, !stage_mode(&ws,&scene,intent,&req,tiles,ready,ticket))
	req, ok = mode_request(&ws,&scene,intent)
	testing.expect(t, ok && stage_mode(&ws,&scene,intent,&req,tiles,ready,ticket))
	stale := ticket
	stale.frame.sequence += 1
	testing.expect(t, !finish_mode(&ws,&scene,stale,true) && ws.ticket == ticket)
	testing.expect(t, finish_mode(&ws,&scene,ticket,false) && ws.applied == .Floating && scene == original)
	testing.expect(t, !stage_mode(&ws,&scene,intent,&req,tiles,ready,ticket))
}

@(test)
mode_membership_keeps_normal_bounds_and_excludes_hidden_and_auxiliary_windows :: proc(t: ^testing.T) {
	ws, scene := setup_mode(t,2)
	live := []Mode_Member{{window=10,maximized=true},{window=9,role=.Dialog},{window=11,minimized=true}}
	frames := []Frame_Binding{{9,1,{60,25},0,false,{}},{10,3,{98,56},1,false,{}}}
	order := []Frame_Position{{9,{9,6}},{10,{0,0}}}
	testing.expect(t, arrange_frames(&scene,3,1,scene.extent,scene.work,scene.metrics,frames,order,2))
	testing.expect(t, remember_layout(&ws,&scene,live))
	intent := Mode_Intent{}
	req, ok := mode_request(&ws,&scene,intent)
	testing.expect(t, ok && req.count == 1 && req.windows[0].id == 10)
	tiles := []tiling.Rect{{0,0,100,60}}
	ticket := render.Output_Ticket{7,1,{1,2,3}}
	testing.expect(t, stage_mode(&ws,&scene,intent,&req,tiles,frames[1:],ticket))
	testing.expect(t, ws.members[0].maximized && finish_mode(&ws,&scene,ticket,true))
	testing.expect(t, !ws.members[0].maximized && ws.members[2].minimized)
	testing.expect(t, remember_layout(&ws,&scene,ws.members[:ws.count]))
	_, again := mode_request(&ws,&scene,intent)
	testing.expect(t, !again && toggle_mode(&intent))
	req, ok = mode_request(&ws,&scene,intent)
	ticket.sequence += 1
	frames[1] = {10,4,{40,30},1,false,{}}
	testing.expect(t, ok && stage_mode(&ws,&scene,intent,&req,nil,frames[1:],ticket) &&
	               finish_mode(&ws,&scene,ticket,true))
	testing.expect(t, scene.views[1].origin == {16,12} && scene.views[1].image == {40,30})
	testing.expect(t, scene.views[0].origin == {9,6} && scene.views[0].mapping == 1)
}

@(test)
floating_moves_and_replacements_follow_exact_lifetimes :: proc(t: ^testing.T) {
	ws, scene := setup_mode(t,2)
	live := []Mode_Member{{window=9},{window=15}}
	frames := []Frame_Binding{{9,1,{60,25},0,false,{}},{15,1,{20,20},1,false,{}}}
	order := []Frame_Position{{15,{0,1}},{9,{27,28}}}
	testing.expect(t, arrange_frames(&scene,3,1,scene.extent,scene.work,scene.metrics,frames,order,2))
	_, stale := mode_request(&ws,&scene,{})
	testing.expect(t, !stale && !remember_layout(&ws,&scene,ws.members[:ws.count]))
	testing.expect(t, remember_layout(&ws,&scene,live))
	testing.expect(t, ws.floating[0].origin == {27,28} && ws.floating[1].origin == {0,1})
	req, ok := mode_request(&ws,&scene,{})
	testing.expect(t, ok && req.windows[0].id == 9 && req.windows[1].id == 15)
	ws.applied, ws.tiled_settings = .Tiling, ws.settings
	testing.expect(t, arrange_frames(&scene,3,2,scene.extent,scene.work,scene.metrics,frames[:1],order[1:],2))
	testing.expect(t, remember_layout(&ws,&scene,live[:1]))
	next, reflow := mode_request(&ws,&scene,{})
	testing.expect(t, reflow && next.count == 1 && next.windows[0].id == 9 && ws.floating[1] == {})
}

@(test)
mode_shortcut_requires_a_fresh_unmodified_super_space :: proc(t: ^testing.T) {
	intent: Mode_Intent
	keys: Keymap
	held: bool
	testing.expect(t, !mode_shortcut(&intent,&held,&keys,{57,1}))
	translate(&keys,{126,1})
	translate(&keys,{29,1})
	testing.expect(t, !mode_shortcut(&intent,&held,&keys,{57,1}))
	translate(&keys,{29,0})
	testing.expect(t, !mode_shortcut(&intent,&held,&keys,{57,2}))
	testing.expect(t, mode_shortcut(&intent,&held,&keys,{57,1}) && intent.mode == .Floating)
	testing.expect(t, mode_shortcut(&intent,&held,&keys,{57,1}) && intent.serial == 1)
	testing.expect(t, mode_shortcut(&intent,&held,&keys,{57,0}) && !held)
	intent.serial = max(u64)
	testing.expect(t, !toggle_mode(&intent) && intent.mode == .Floating)
}

@(test)
switches_remain_bound_to_their_workspace_and_output :: proc(t: ^testing.T) {
	ws, scene := setup_mode(t,1)
	_, other := setup_mode(t,2)
	intent := Mode_Intent{}
	req, ok := mode_request(&ws,&scene,intent)
	tiles := []tiling.Rect{{0,0,50,60},{50,0,50,60}}
	ready := []Frame_Binding{{9,3,{48,56},0,false,{}},{10,4,{48,56},1,false,{}}}
	ws.output += 1
	ticket := render.Output_Ticket{ws.output,1,{1,2,3}}
	testing.expect(t, ok && !stage_mode(&ws,&scene,intent,&req,tiles,ready,ticket))
	req, ok = mode_request(&ws,&scene,intent)
	testing.expect(t, ok && stage_mode(&ws,&scene,intent,&req,tiles,ready,ticket))
	testing.expect(t, !finish_mode(&ws,&other,ticket,true) && other.workspace == 2)
	testing.expect(t, choose_tiles(&ws,{3,700,1,0}) && finish_mode(&ws,&scene,ticket,true))
	next, retry := mode_request(&ws,&scene,intent)
	testing.expect(t, retry && next.preference == {3,700,1,0} && next.base == scene.layout.revision)
}
