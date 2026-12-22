package compositor

import "os:tiling"

// Private scene and keys. A stalled client cannot hold the keyboard
// adjustment open or receive the release of an intercepted arrow.
probe_keyboard_adjust :: proc "contextless" (first, second: Window_Id) -> bool {
	ws := Mode_Workspace{id=1,scene=3,output=7,applied=.Floating,visibility=.Visible}
	scene := Frame_Scene{layout={generation=3}}
	frames := []Frame_Binding{{first,1,{28,20},0,false,{}},{second,2,{24,20},1,false,{}}}
	order := []Frame_Position{{first,{0,0}},{second,{40,10}}}
	if !arrange_frames(&scene,3,0,{100,60},{0,0,100,60},{1,2,3,6,100},frames,order) ||
	   !choose_tiles(&ws,tiling.defaults()) ||
	   !remember_layout(&ws,&scene,[]Mode_Member{{window=first},{window=second}}) { return false }
	g, ok := start_geometry(second,ws.output,scene.extent,scene.views[1].content.area)
	t := Adjust_Target{ws.scene,2,ws.output,ws.id,second}
	keys: Adjust_Keys
	state: Keymap
	a: Frame_Adjust
	translate(&state,{125,1})
	action := adjust_key(&keys,&state,{66,1},false)
	if !ok || action != .Resize || !begin_frame_adjust(&a,t,action,&ws,&scene,&g) { return false }
	translate(&state,{125,0})
	if adjust_key(&keys,&state,{66,0},true) != .Consume ||
	   !adjust_frame(&a,t,&g,adjust_key(&keys,&state,{106,1},true)) { return false }
	if _, sent := next_geometry(&g,{1,false,true}); sent { return false }
	p, visible := resize_preview(&scene,&g,{expensive=true})
	if !visible || p.mark.content.width != 32 || p.mark.retained != {} ||
	   !adjust_frame(&a,t,&g,adjust_key(&keys,&state,{1,1},true)) || a != {} ||
	   adjust_key(&keys,&state,{106,0},false) != .Consume ||
	   adjust_key(&keys,&state,{1,0},false) != .Consume || g.desired != g.confirmed { return false }
	if !direct_frame_step(t,.Move,.Left,&ws,&scene,&g,true) { return false }
	change, ready := next_geometry(&g,{2,false,false})
	return ready && !change.resize && change.area.x+1 == g.confirmed.x
}
