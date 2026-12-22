package compositor

import "os:render"
import "os:tiling"

// Use the routing identities with private bindings and output replies.
// The peer supplies no resize until after the target is off the display.
probe_minimize :: proc "contextless" (a, b: Window_Id) -> bool {
	ws := Mode_Workspace{id=1,scene=3,output=7,applied=.Tiling,visibility=.Visible}
	scene := Frame_Scene{layout={generation=3}}
	frames := []Frame_Binding{{a,1,{48,56},0,false,{}},{b,2,{48,56},1,false,{}}}
	order := []Frame_Position{{a,{0,0}},{b,{50,0}}}
	if !arrange_frames(&scene,3,0,{100,60},{0,0,100,60},{1,2,3,6,100},frames,order) ||
	   !choose_tiles(&ws,tiling.defaults()) ||
	   !remember_layout(&ws,&scene,[]Mode_Member{{window=a},{window=b}}) { return false }
	w := start_lifetime({ws.scene,1,a},.Document)
	bindings := Window_Bindings{key=w.key}
	ticket := render.Output_Ticket{7,1,{1,2,1}}
	if !bind_events(&bindings.inbox,.Keys,1) || !minimize_tile(&ws,&scene,&w,&bindings,ticket) ||
	   bindings.inbox.queues[.Keys].active || can_submit(&w,w.key) ||
	   confirmed_frame_hit(&scene,&ws.candidate,{10,20}) != {} ||
	   !finish_mode(&ws,&scene,ticket,true,&w) || !ws.members[0].minimized ||
	   scene.layout.count != 1 || frame_hit(&scene,{10,20}) != {} { return false }
	tiles: [2]tiling.Rect
	req, ok := mode_request(&ws,&scene,{})
	ticket.sequence, ticket.frame.sequence = 2,2
	peer := []Frame_Binding{{b,3,{98,56},1,false,{}}}
	if !ok || req.count != 1 || req.windows[0].id != u64(b) ||
	   tiling.builtin(tile_input(&req),req.preference,tiles[:1]) != .Ok ||
	   !stage_mode(&ws,&scene,{},&req,tiles[:1],peer,ticket) || !finish_mode(&ws,&scene,ticket,true) ||
	   frame_hit(&scene,{10,20}).hit.window != b { return false }

	gesture: Window_Switch
	history: Frame_History
	buffer: Switch_Buffer
	spaces := [1]Switch_Workspace{switch_workspace(&ws)}
	view, valid := switch_view(&buffer,{ws.scene,2,b,ws.id,spaces[:]})
	if !valid || !step_switch(&gesture,view,&history,.Forward) ||
	   !switch_highlight(&gesture,view).minimized || w.phase != .Hidden { return false }
	choice := finish_switch(&gesture,view,.Commit)
	if !switch_restores_tile(&gesture,choice,view,&ws,&w) { return false }
	req, ok = mode_request(&ws,&scene,{},&w)
	ticket.sequence, ticket.frame.sequence = 3,3
	frames[0].mapping, frames[1].mapping = 4,5
	if !ok || req.count != 2 || req.windows[0].id != u64(a) ||
	   tiling.builtin(tile_input(&req),req.preference,tiles[:]) != .Ok ||
	   !switch_restores_tile(&gesture,choice,view,&ws,&w) ||
	   !stage_mode(&ws,&scene,{},&req,tiles[:],frames,ticket,&w) { return false }
	if _, early := switch_selection(&gesture,choice,view,&ws); early { return false }
	if !finish_mode(&ws,&scene,ticket,true,&w) || !can_submit(&w,w.key) ||
	   bindings.inbox.queues[.Keys].active || frame_hit(&scene,{10,20}).hit.window != a { return false }
	view, valid = switch_view(&buffer,{ws.scene,2,b,ws.id,spaces[:]})
	selection, eligible := switch_selection(&gesture,choice,view,&ws)
	return valid && eligible && selection.window == a
}
