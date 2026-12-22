package compositor

import "os:render"
import "os:protocol"

// Two real identities with private content and simulated output replies.
// Snapping alone creates no relationship. A stalled partner cannot block
// outline feedback, cancellation, or the still-confirmed input mapping.
probe_divider :: proc "contextless" (a, b: Window_Id) -> bool {
	ws := Mode_Workspace{id=1,scene=3,output=7,applied=.Floating,visibility=.Visible}
	scene := Frame_Scene{layout={generation=3}}
	live := []Mode_Member{{window=a},{window=b}}
	frames := []Frame_Binding{{a,1,{18,16},0,false,{}},{b,2,{18,16},1,false,{}}}
	if !arrange_frames(&scene,3,0,{40,20},{0,0,40,20},{1,2,3,6,100},frames,
	                  []Frame_Position{{a,{0,0}},{b,{20,0}}}) || !remember_layout(&ws,&scene,live) { return false }
	ids := [2]Window_Id{a,b}
	if _, linked := plan_divider(&ws,&scene,ids,.Right,24,false); linked { return false }
	first, ok := plan_divider(&ws,&scene,ids,.Right,24,true)
	pixels: [40*20]protocol.RGB
	mark := divider_mark(first.pair,false)
	if !ok || !render.draw_resize_mark(mark,nil,scene.extent,pixels[:]) ||
	   pixels[24] == {} || pixels[23] != {} || mark.frame != {24,0,1,20} { return false }
	ticket := render.Output_Ticket{7,1,{1,2,3}}
	ready := []Frame_Binding{{a,3,{22,16},0,false,{}},{b,4,{14,16},1,false,{}}}
	before := scene.layout
	if stage_divider(&ws,&scene,first,ready[:1],ticket) || !cancel_divider(&ws) ||
	   stage_divider(&ws,&scene,first,ready,ticket) || scene.layout != before { return false }
	retry, valid := plan_divider(&ws,&scene,ids,.Right,24,true)
	if !valid || stage_divider(&ws,&scene,first,ready,ticket) ||
	   !stage_divider(&ws,&scene,retry,ready,ticket) || scene.layout != before ||
	   confirmed_frame_hit(&scene,&ws.candidate,{21,10}) != {} ||
	   !finish_mode(&ws,&scene,ticket,true) { return false }
	return pair_slot(&ws.pairs,a) >= 0 && scene.layout.windows[0].area.width == 24 &&
	       scene.layout.windows[1].area.x == 24 && unlink_pair(&ws,b) && pair_slot(&ws.pairs,a) < 0
}
