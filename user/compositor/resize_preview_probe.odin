package compositor

import "os:protocol"
import "os:render"

// Use a small synthetic scene in the host and routing diagnostics. The
// underlying terminal is represented by a solid color. A real worker
// would get the same crop through its separately checked source grant.
probe_resize_feedback :: proc "contextless" (window: Window_Id) -> bool {
	w :: 24
	h :: 16
	extent := protocol.Extent{w,h}
	scene := Frame_Scene{layout={generation=3}}
	live := []Frame_Binding{{window,1,{12,8},0,false,{}}}
	if !arrange_frames(&scene,3,0,extent,{0,0,w,h},{1,2,2,3,100},live,[]Frame_Position{{window,{3,2}}}) {
		return false
	}
	g, ok := start_geometry(window,7,extent,scene.views[0].content.area)
	if !ok || !preview_geometry(&g,{8,5,8,8},false) { return false }
	first, sent := next_geometry(&g,{1,true,true})
	policy := Preview_Policy{can_recompose=true}
	p, valid := resize_preview(&scene,&g,policy)
	if !sent || !valid || p.mark.retained.offset != 4 || p.mark.retained.stride != 12 { return false }
	src: [12*8]protocol.RGB
	for &pixel, i in src { pixel[0] = u8(i+1) }
	background := protocol.RGB{0,16,40}
	pixels, a, b: [w*h]protocol.RGB
	for &pixel in pixels { pixel = background }
	job := render.Job{version=render.VERSION,extent=extent,count=1,id={scene=3,revision=1,output={1,2,3}}}
	job.layers[0], job.id.reads[0] = p.mark.retained, 5
	stack: [len(job.layers)]render.Bound_Layer
	if !render.bind_layers(&job,[]render.Source{{5,{1,1,1},src[:]}},pixels[:],&stack) ||
	   !render.draw_resize_mark(p.mark,stack[:1],extent,pixels[:]) ||
	   pixels[6*w+8] != src[16] || pixels[6*w+4] != background { return false }

	out: Preview_Output
	out.pair, ok = render.start_output(7,extent,a[:],b[:])
	ticket := render.Output_Ticket{7,1,job.id.output}
	point := Point{4,6}
	if !ok || !stage_preview(&out,ticket,pixels[:],&scene,&g,policy,p) ||
	   confirmed_frame_hit(&scene,nil,point,&out) != {} || !finish_preview(&out,ticket,true) { return false }

	// Reverse and release while the old offer is outstanding. The outline
	// needs no new source or client submission. A stale crop cannot land.
	if !preview_geometry(&g,{2,5,14,8},true) { return false }
	light := Preview_Policy{expensive=true,can_recompose=true}
	outline, ready := resize_preview(&scene,&g,light)
	ticket.sequence += 1
	ticket.frame.sequence += 1
	if !ready || !outline.mark.released || outline.mark.retained != {} ||
	   stage_preview(&out,ticket,pixels[:],&scene,&g,policy,p) ||
	   !reject_geometry(&g,first) { return false }
	last, offered := next_geometry(&g,{2,true,false})
	if !offered || last.area != g.desired || !reject_geometry(&g,last) ||
	   g.desired != g.confirmed || confirmed_frame_hit(&scene,nil,point,&out) != {} { return false }

	// Restore the original content and retire the visible mask only on
	// acknowledgement of the replacement image.
	for &pixel in pixels { pixel = background }
	for y in 0..<8 { copy(pixels[(5+y)*w+4:][:12],src[y*12:][:12]) }
	return stage_preview(&out,ticket,pixels[:],&scene,&g,policy,{}) &&
	       confirmed_frame_hit(&scene,nil,point,&out) == {} && finish_preview(&out,ticket,true) &&
	       confirmed_frame_hit(&scene,nil,point,&out).hit.window == window
}
