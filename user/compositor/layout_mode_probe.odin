package compositor

import "os:protocol"
import "os:render"
import "os:tiling"

// Private scene with the two live routing identities. Generate both
// outer rectangles through the same geometry contract as a custom policy.
probe_layout_mode :: proc "contextless" (a, b: Window_Id) -> bool {
	return probe_tile_round_trip(a,b,tiling.defaults()) &&
	       probe_tile_round_trip(a,b,{layout=tiling.RECURSIVE})
}

@(private)
probe_tile_round_trip :: proc "contextless" (a, b: Window_Id, settings: tiling.Settings) -> bool {
	intent := Mode_Intent{mode=.Floating}
	ws := Mode_Workspace{id=2,scene=3,output=7,visibility=.Visible,applied=.Floating}
	scene := Frame_Scene{layout={generation=3}}
	live := []Mode_Member{{window=b},{window=a}}
	floating := []Frame_Binding{{a,1,{30,20},0,false,{}},{b,2,{34,24},1,false,{}}}
	order := []Frame_Position{{a,{8,12}},{b,{10,14}}}
	if !arrange_frames(&scene,3,0,{100,60},{0,0,100,60},{1,2,3,6,100},floating,order,ws.id) ||
	   !choose_tiles(&ws,settings) || !remember_layout(&ws,&scene,live) { return false }
	original := scene.layout.windows
	history: Frame_History
	if !remember_frame(&history,&scene,a) { return false }
	keys: Keymap
	held := false
	translate(&keys,{125,1})
	if !mode_shortcut(&intent,&held,&keys,{57,1}) ||
	   !mode_shortcut(&intent,&held,&keys,{57,2}) || intent.serial != 1 { return false }
	translate(&keys,{125,0})
	if !mode_shortcut(&intent,&held,&keys,{57,0}) || held { return false }
	req, ok := mode_request(&ws,&scene,intent)
	if !ok || req.count != 2 || req.windows[0].id != u64(b) || req.windows[1].id != u64(a) { return false }
	tiles: [2]tiling.Rect
	input := tile_input(&req)
	if req.preference.layout == tiling.RECURSIVE {
		draft: tiling.Split_State
		one := tiling.Input{input.work,input.windows[:1],input.gap}
		if tiling.plan_split(&draft,one,{action=.Begin,window=u64(b)},tiles[:1]) != .Ok ||
		   tiling.plan_split(&draft,input,{action=.Insert,target=u64(b),window=u64(a),share=500},tiles[:]) != .Ok { return false }
	} else if tiling.builtin(input,req.preference,tiles[:]) != .Ok { return false }
	ready := []Frame_Binding{{a,3,{48,56},0,false,{}},{b,4,{48,56},1,false,{}}}
	ticket := render.Output_Ticket{7,1,{1,2,3}}
	if stage_mode(&ws,&scene,intent,&req,tiles[:],ready[:1],ticket) ||
	   !stage_mode(&ws,&scene,intent,&req,tiles[:],ready,ticket) ||
	   scene.layout.windows != original || confirmed_frame_hit(&scene,&ws.candidate,{15,20}) != {} { return false }
	// The panel toggles back before presentation. The submitted tiling
	// can still land, then the next opportunity restores both windows.
	if !toggle_mode(&intent) || intent.mode != .Floating ||
	   !finish_mode(&ws,&scene,ticket,true) || ws.applied != .Tiling ||
	   scene.layout.windows[0].area != {50,0,50,60} || scene.layout.windows[1].area != {0,0,50,60} {
		return false
	}
	back, needed := mode_request(&ws,&scene,intent)
	ticket.sequence += 1
	ticket.frame.sequence += 1
	floating[0].mapping, floating[1].mapping = 5, 6
	return needed && stage_mode(&ws,&scene,intent,&back,nil,floating,ticket) &&
	       finish_mode(&ws,&scene,ticket,true) && ws.applied == .Floating &&
	       scene.layout.windows == original && remember_frame(&history,&scene,0) && history.recent[0] == a
}
