package compositor

import "os:render"
import "os:tiling"

// Use two routing identities and private images. Only the enlarged
// window responds. The peer keeps its confirmed image during restore.
probe_maximize :: proc "contextless" (a, b: Window_Id) -> bool {
	ws := Mode_Workspace{id=1,scene=3,output=7,applied=.Tiling,visibility=.Visible}
	scene := Frame_Scene{layout={generation=3}}
	frames := []Frame_Binding{{a,1,{48,56},0,false,{}},{b,2,{48,56},1,false,{}}}
	order := []Frame_Position{{a,{0,0}},{b,{50,0}}}
	if !arrange_frames(&scene,3,0,{100,60},{0,0,100,60},{1,2,3,6,100},frames,order) ||
	   !choose_tiles(&ws,tiling.defaults()) ||
	   !remember_layout(&ws,&scene,[]Mode_Member{{window=a},{window=b}}) { return false }
	original, peer := scene.layout.windows,scene.views[1]
	if !maximize_tile(&ws,a) { return false }
	req, ok := mode_request(&ws,&scene,{})
	tiles: [2]tiling.Rect
	ticket := render.Output_Ticket{7,1,{1,2,3}}
	ready := []Frame_Binding{{a,3,{98,56},0,false,{}}}
	if !ok || !req.maximizing || req.count != 1 ||
	   tiling.builtin(tile_input(&req),req.preference,tiles[:1]) != .Ok ||
	   !stage_mode(&ws,&scene,{},&req,tiles[:1],ready,ticket) ||
	   confirmed_frame_hit(&scene,&ws.candidate,{75,20}) != {} ||
	   !finish_mode(&ws,&scene,ticket,true) || frame_hit(&scene,{75,20}).hit.window != a ||
	   !scene.views[1].covered || !ws.members[0].maximized { return false }

	layers: [len(Layout{}.windows)]render.Layer
	if frame_layers(&scene,&layers) != 1 || layers[0] != scene.views[0].content { return false }

	// A highlight alone does nothing. Commit asks for the underlying
	// layout before allowing the ordinary focus-confirmation path.
	gesture: Window_Switch
	history: Frame_History
	buffer: Switch_Buffer
	spaces := [1]Switch_Workspace{switch_workspace(&ws)}
	view, valid := switch_view(&buffer,{ws.scene,1,a,ws.id,spaces[:]})
	if !valid || !step_switch(&gesture,view,&history,.Forward) ||
	   switch_highlight(&gesture,view).id != b || ws.only != a { return false }
	choice := finish_switch(&gesture,view,.Commit)
	if _, early := switch_selection(&gesture,choice,view,&ws); early { return false }
	req, ok = mode_request(&ws,&scene,{})
	ticket.sequence += 1
	ticket.frame.sequence += 1
	ready[0] = {a,4,{48,56},0,false,{}}
	if !ok || req.count != 2 || tiling.builtin(tile_input(&req),req.preference,tiles[:]) != .Ok ||
	   !stage_mode(&ws,&scene,{},&req,tiles[:],ready,ticket) || !finish_mode(&ws,&scene,ticket,true) ||
	   scene.layout.windows != original || scene.views[1] != peer || ws.members[0].maximized { return false }
	request, eligible := switch_selection(&gesture,choice,view,&ws)
	return eligible && request.window == b
}
