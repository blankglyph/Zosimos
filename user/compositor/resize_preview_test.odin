#+build !freestanding
package compositor

import "core:testing"
import "os:protocol"
import "os:render"

preview_fixture :: proc(t: ^testing.T) -> (Frame_Scene, Window_Geometry) {
	scene := Frame_Scene{layout={generation=3}}
	live := []Frame_Binding{{9,1,{28,16},1,false,{}},{10,2,{12,8},0,false,{}}}
	order := []Frame_Position{{9,{0,0}},{10,{6,4}}}
	testing.expect(t, arrange_frames(&scene,3,0,{32,24},{0,0,32,24},{1,2,2,3,100},live,order))
	g, ok := start_geometry(10,7,scene.extent,scene.views[1].content.area)
	testing.expect(t, ok && g.confirmed == {7,7,12,8})
	return scene, g
}

@(test)
clipped_feedback_holds_retained_pixels_on_all_four_edges :: proc(t: ^testing.T) {
	testing.expect(t, probe_resize_feedback(7))
	scene, g := preview_fixture(t)
	saved := scene
	for r in ([]protocol.Rect{{9,7,10,8},{7,7,10,8},{7,9,12,6},{7,7,12,6},{8,8,10,6},{4,5,19,12}}) {
		testing.expect(t, preview_geometry(&g,r,false))
		before := g
		p, ok := resize_preview(&scene,&g,{can_recompose=true})
		layer := p.mark.retained
		testing.expect(t, ok && p.mark.content == r && !p.mark.released)
		testing.expect(t, layer.stride == 12 && layer.source == 0)
		testing.expect(t, layer.area == (r if r.width <= 12 else g.confirmed))
		testing.expect(t, layer.offset == (layer.area.y-7)*12+(layer.area.x-7))
		testing.expect(t, scene == saved && g == before)
	}
}

@(test)
preview_policy_never_issues_or_retires_a_resize :: proc(t: ^testing.T) {
	scene, g := preview_fixture(t)
	target := protocol.Rect{7,7,16,8}
	testing.expect(t, preview_geometry(&g,target,false))
	offer, sent := next_geometry(&g,{1,true,true})
	testing.expect(t, sent)
	before := g
	for policy in ([]Preview_Policy{{},{true,true,false},{true,false,true},{true,true,true}}) {
		p, ok := resize_preview(&scene,&g,policy)
		testing.expect(t, ok && p.mark.retained == {} && p.mark.content == target)
		testing.expect(t, g == before && scene.views[1].content.area == g.confirmed)
	}
	clip, ok := resize_preview(&scene,&g,{can_recompose=true})
	testing.expect(t, ok && clip.mark.retained == scene.views[1].content && g == before)
	testing.expect(t, escape_geometry(&g) && g.revoked && g.active == offer)
	_, after_escape := resize_preview(&scene,&g,{can_recompose=true})
	testing.expect(t, !after_escape && reject_geometry(&g,offer))
	testing.expect(t, preview_geometry(&g,{8,7,12,8},false))
	_, move := resize_preview(&scene,&g,{can_recompose=true})
	testing.expect(t, !move)
}

@(test)
both_possible_previews_mask_presses_until_exact_presentation :: proc(t: ^testing.T) {
	scene, g := preview_fixture(t)
	a, b, pixels: [32*24]protocol.RGB
	pair, ok := render.start_output(g.generation,g.extent,a[:],b[:])
	out := Preview_Output{pair=pair}
	ticket := render.Output_Ticket{7,1,{1,2,3}}
	policy := Preview_Policy{can_recompose=true}
	testing.expect(t, ok && preview_geometry(&g,{7,7,18,8},false))
	p, valid := resize_preview(&scene,&g,policy)
	right, left := Point{22,8}, Point{4,8}
	testing.expect(t, valid && frame_hit(&scene,right).hit.window == 9)
	testing.expect(t, stage_preview(&out,ticket,pixels[:],&scene,&g,policy,p))
	testing.expect(t, finish_preview(&out,ticket,true))
	testing.expect(t, confirmed_frame_hit(&scene,nil,right,&out) == {})
	testing.expect(t, confirmed_frame_hit(&scene,nil,left,&out).hit.window == 9)
	testing.expect(t, preview_geometry(&g,{3,7,16,8},true))
	q, ready := resize_preview(&scene,&g,policy)
	ticket.sequence += 1
	testing.expect(t, ready && q.mark.released && stage_preview(&out,ticket,pixels[:],&scene,&g,policy,q))
	stale := ticket
	stale.frame.sequence += 1
	testing.expect(t, !finish_preview(&out,stale,true))
	testing.expect(t, confirmed_frame_hit(&scene,nil,left,&out) == {})
	testing.expect(t, confirmed_frame_hit(&scene,nil,right,&out) == {})
	testing.expect(t, confirmed_frame_hit(&scene,nil,{28,8},&out).hit.window == 9)
	cancel_geometry(&g)
	testing.expect(t, confirmed_frame_hit(&scene,nil,left,&out) == {})
	testing.expect(t, finish_preview(&out,ticket,false) && out.visible == p)
	testing.expect(t, confirmed_frame_hit(&scene,nil,left,&out).hit.window == 9)
	testing.expect(t, confirmed_frame_hit(&scene,nil,right,&out) == {})
}

@(test)
stale_or_unsafe_preview_cannot_replace_the_confirmed_scene :: proc(t: ^testing.T) {
	scene, g := preview_fixture(t)
	a, b, pixels: [32*24]protocol.RGB
	pair, ok := render.start_output(g.generation,g.extent,a[:],b[:])
	out := Preview_Output{pair=pair}
	ticket := render.Output_Ticket{7,1,{1,2,3}}
	policy := Preview_Policy{can_recompose=true}
	testing.expect(t, ok && preview_geometry(&g,{7,7,15,8},false))
	p, valid := resize_preview(&scene,&g,policy)
	testing.expect(t, valid && !stage_preview(&out,ticket,pixels[:],&scene,&g,{},p))
	for field in 0..<4 {
		stale := p
		switch field {
		case 0: stale.window += 1
		case 1: stale.revision += 1
		case 2: stale.scene += 1
		case 3: stale.output_generation += 1
		}
		testing.expect(t, !stage_preview(&out,ticket,pixels[:],&scene,&g,policy,stale))
	}
	testing.expect(t, !out.pair.pending && out.visible == {} && out.submitted == {})
	// Content could fit, but its decorations would enter the reserved area.
	scene.work = {3,0,29,24}
	testing.expect(t, preview_geometry(&g,{3,7,16,8},true))
	_, invalid := resize_preview(&scene,&g,policy)
	testing.expect(t, !invalid)
}

@(test)
outline_marks_only_its_perimeter_and_blocks_exactly_those_hits :: proc(t: ^testing.T) {
	scene, g := preview_fixture(t)
	background := protocol.RGB{7,7,7}
	for final in ([2]bool{false,true}) {
		testing.expect(t, preview_geometry(&g,{5,6,17,10},final))
		p, ok := resize_preview(&scene,&g,{})
		dst: [32*24]protocol.RGB
		for &pixel in dst { pixel = background }
		testing.expect(t, ok && render.draw_resize_mark(p.mark,nil,scene.extent,dst[:]))
		for pixel, i in dst {
			x, y := u32(i%32), u32(i/32)
			stroke := (x == 4 || x == 22) && y >= 3 && y <= 16 ||
			          (y == 3 || y == 16) && x >= 4 && x <= 22
			testing.expect(t, (pixel != background) == stroke && preview_blocks(&p,{x,y}) == stroke)
		}
		testing.expect(t, (dst[3*32+4] == dst[3*32+8]) == final)
	}
}
