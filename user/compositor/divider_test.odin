#+build !freestanding
package compositor

import "core:testing"
import "os:render"
import "os:tiling"

@(test)
explicit_pair_only_and_stalled_peer_can_cancel :: proc(t: ^testing.T) {
	testing.expect(t,probe_divider(9,10))
}

@(private)
linked_scene :: proc(t: ^testing.T) -> (Mode_Workspace, Frame_Scene) {
	ws, scene := setup_mode(t,1)
	normal := ws.floating
	plan, ok := plan_divider(&ws,&scene,{10,9},.Right,60,true)
	ready := []Frame_Binding{{10,3,{58,56},1,false,{}},{9,4,{38,56},0,false,{}}}
	ticket := render.Output_Ticket{7,1,{1,2,3}}
	testing.expect(t, ok && stage_divider(&ws,&scene,plan,ready,ticket) && finish_mode(&ws,&scene,ticket,true))
	testing.expect(t, remember_layout(&ws,&scene,ws.members[:2]) && ws.floating == normal)
	testing.expect(t, pair_slot(&ws.pairs,10) == 0 && scene.layout.windows[0].key == 9)
	return ws,scene
}

@(test)
divider_reversal_and_discard_preserve_both_sides :: proc(t: ^testing.T) {
	ws, scene := linked_scene(t)
	original, pairs := scene,ws.pairs
	ids := [2]Window_Id{10,9}
	_, duplicate := plan_divider(&ws,&scene,ids,.Right,50,true)
	first, ok := plan_divider(&ws,&scene,ids,.Right,75,false)
	last, valid := plan_divider(&ws,&scene,ids,.Right,40,false)
	testing.expect(t, !duplicate && ok && valid && first.serial < last.serial)
	ready := []Frame_Binding{{9,5,{58,56},0,false,{}},{10,6,{38,56},1,false,{}}}
	ticket := render.Output_Ticket{7,2,{1,2,4}}
	testing.expect(t, !stage_divider(&ws,&scene,first,ready,ticket))
	ready[0].mapping = 4
	testing.expect(t, !stage_divider(&ws,&scene,last,ready,ticket))
	ready[0].mapping = 5
	testing.expect(t, stage_divider(&ws,&scene,last,ready,ticket) && !cancel_divider(&ws))
	testing.expect(t, finish_mode(&ws,&scene,ticket,false) && scene == original && ws.pairs == pairs)
	testing.expect(t, !stage_divider(&ws,&scene,last,ready,ticket))
}

@(test)
unlink_during_presentation_never_relinks :: proc(t: ^testing.T) {
	ws, scene := linked_scene(t)
	plan, ok := plan_divider(&ws,&scene,{10,9},.Right,40,false)
	ready := []Frame_Binding{{9,5,{58,56},0,false,{}},{10,6,{38,56},1,false,{}}}
	ticket := render.Output_Ticket{7,2,{1,2,4}}
	testing.expect(t, ok && stage_divider(&ws,&scene,plan,ready,ticket))
	testing.expect(t, unlink_pair(&ws,10) && !unlink_pair(&ws,9))
	testing.expect(t, finish_mode(&ws,&scene,ticket,true) && ws.pairs == {} && scene.layout.windows[0].area.x == 40)
	_, still_linked := plan_divider(&ws,&scene,{10,9},.Right,50,false)
	testing.expect(t, !still_linked && ws.floating[0].image == {40,30})
}

@(test)
restore_requires_unchanged_partner_and_work_area :: proc(t: ^testing.T) {
	ws, scene := linked_scene(t)
	normal := ws.floating
	live := []Mode_Member{{window=10,maximized=true},{window=9}}
	frames := []Frame_Binding{{9,4,{38,56},0,false,{}},{10,5,{98,56},1,false,{}}}
	order := []Frame_Position{{9,{60,0}},{10,{0,0}}}
	testing.expect(t, arrange_frames(&scene,3,ws.base,scene.extent,scene.work,scene.metrics,frames,order))
	testing.expect(t, remember_layout(&ws,&scene,live))
	_, ok := plan_divider(&ws,&scene,{10,9},.Right,40,false)
	target, linked := floating_target(&ws,0)
	testing.expect(t, !ok && linked && target.image == {58,56} && ws.floating == normal)
	saved, old := ws,scene
	frames[1].image, frames[1].mapping = target.image,6
	live[0].maximized = false
	testing.expect(t, arrange_frames(&scene,3,ws.base,scene.extent,scene.work,scene.metrics,frames,order))
	testing.expect(t, remember_layout(&ws,&scene,live) && ws.pairs == saved.pairs)
	ws, scene = saved,old
	live[0].maximized = true
	frames[1].image, frames[1].mapping = {98,56},5
	order[0].origin = {30,0}
	testing.expect(t, arrange_frames(&scene,3,ws.base,scene.extent,scene.work,scene.metrics,frames,order))
	testing.expect(t, remember_layout(&ws,&scene,live) && ws.pairs == {})
	target, linked = floating_target(&ws,0)
	testing.expect(t, !linked && target == normal[0] && scene.views[0].origin == {30,0} && ws.floating[1].origin == {30,0})
	ws, scene = saved,old
	order[0].origin = {60,0}
	testing.expect(t, arrange_frames(&scene,3,ws.base,scene.extent,{0,1,100,59},scene.metrics,frames,order))
	testing.expect(t, remember_layout(&ws,&scene,live) && ws.pairs == {})
}

@(test)
minimize_preserves_link_but_close_and_replacement_drop_it :: proc(t: ^testing.T) {
	ws, scene := linked_scene(t)
	live := []Mode_Member{{window=10,minimized=true},{window=9}}
	frames := []Frame_Binding{{9,4,{38,56},0,false,{}},{11,5,{58,56},1,false,{}}}
	order := []Frame_Position{{9,{60,0}},{11,{0,0}}}
	testing.expect(t, arrange_frames(&scene,3,ws.base,scene.extent,scene.work,scene.metrics,frames[:1],order[:1]))
	testing.expect(t, remember_layout(&ws,&scene,live) && ws.pairs != {})
	_, ok := plan_divider(&ws,&scene,{10,9},.Right,40,false)
	testing.expect(t, !ok)
	testing.expect(t, arrange_frames(&scene,3,ws.base,scene.extent,scene.work,scene.metrics,frames,order))
	live[0] = {window=11}
	testing.expect(t, remember_layout(&ws,&scene,live) && ws.pairs == {} && ws.members[0].window == 9)
}

@(test)
floating_pair_survives_tiling_without_changing_independent_bounds :: proc(t: ^testing.T) {
	ws, scene := linked_scene(t)
	normal, saved := ws.floating, scene.layout.windows
	req, ok := mode_request(&ws,&scene,{})
	tiles: [2]tiling.Rect
	testing.expect(t, ok && tiling.builtin(tile_input(&req),req.preference,tiles[:]) == .Ok)
	ticket := render.Output_Ticket{7,2,{1,2,4}}
	ready := []Frame_Binding{{10,5,{48,56},1,false,{}},{9,6,{48,56},0,false,{}}}
	testing.expect(t, stage_mode(&ws,&scene,{},&req,tiles[:],ready,ticket) && finish_mode(&ws,&scene,ticket,true))
	testing.expect(t, remember_layout(&ws,&scene,ws.members[:2]) && ws.pairs != {} && ws.floating == normal)
	intent := Mode_Intent{mode=.Floating,serial=1}
	req, ok = mode_request(&ws,&scene,intent)
	ready = []Frame_Binding{{10,7,{58,56},1,false,{}},{9,8,{38,56},0,false,{}}}
	ticket.sequence += 1
	ticket.frame.sequence += 1
	testing.expect(t, ok && stage_mode(&ws,&scene,intent,&req,nil,ready,ticket) && finish_mode(&ws,&scene,ticket,true))
	testing.expect(t, scene.layout.windows == saved && ws.floating == normal && ws.pairs != {})
}

@(test)
divider_proposals_never_bind_unrelated_siblings_or_stale_lifetimes :: proc(t: ^testing.T) {
	ws, scene := linked_scene(t)
	frames := []Frame_Binding{{9,4,{38,56},0,false,{}},{10,3,{58,56},1,false,{}},{11,5,{25,20},2,false,{}}}
	order := []Frame_Position{{9,{60,0}},{10,{0,0}},{11,{12,12}}}
	testing.expect(t, arrange_frames(&scene,3,ws.base,scene.extent,scene.work,scene.metrics,frames,order))
	live := []Mode_Member{{window=9},{window=10},{window=11}}
	testing.expect(t, remember_layout(&ws,&scene,live))
	sibling, area := scene.views[2],scene.layout.windows[2]
	_, conflict := plan_divider(&ws,&scene,{9,11},.Right,50,true)
	first, ok := plan_divider(&ws,&scene,{10,9},.Right,55,false)
	testing.expect(t, !conflict && ok && invalidate_tile_plan(&ws))
	ready := []Frame_Binding{{10,6,{53,56},1,false,{}},{9,7,{43,56},0,false,{}}}
	ticket := render.Output_Ticket{7,2,{1,2,4}}
	testing.expect(t, !stage_divider(&ws,&scene,first,ready,ticket))
	last, current := plan_divider(&ws,&scene,{10,9},.Right,55,false)
	testing.expect(t, current && stage_divider(&ws,&scene,last,ready,ticket) && finish_mode(&ws,&scene,ticket,true))
	testing.expect(t, scene.views[2] == sibling && scene.layout.windows[2] == area && ws.pairs[0].areas[0].width == 55)
}
