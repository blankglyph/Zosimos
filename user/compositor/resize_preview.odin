package compositor

import "os:protocol"
import "os:render"

// These are controller decisions for a presentation opportunity. A client
// hint alone cannot force more work. Default to the cheaper outline.
Preview_Policy :: struct {
	can_recompose, expensive, preserve_reference: bool,
}

// A visual overlay on an exact confirmed scene. It is never a candidate
// client layout, a resize offer or evidence of successful presentation.
Resize_Preview :: struct {
	window: Window_Id,
	scene, revision, output_generation: u64,
	previous: protocol.Rect,
	mark: render.Resize_Mark,
}

// The private model resizes the front ordinary window. Geometry describes
// content in output pixels. Validate the proposed decorations against the
// same work area and metrics as the confirmed frame, without a new image.
resize_preview :: proc "contextless" (scene: ^Frame_Scene, g: ^Window_Geometry,
                                     policy: Preview_Policy) -> (Resize_Preview, bool) {
	layout := &scene.layout
	if layout.count == 0 || layout.revision == 0 || g.generation == 0 ||
	   layout.generation == 0 || scene.extent != g.extent { return {}, false }
	i := layout.count-1
	w, v := layout.windows[i], scene.views[i]
	old, target := g.confirmed, g.desired
	if v.covered || Window_Id(w.key) != g.window || old != v.content.area || !fits(target,g.extent) ||
	   old.width == target.width && old.height == target.height { return {}, false }

	edge := v.menu.x-w.area.x
	top := v.menu.y-w.area.y+v.menu.height
	if target.x < edge || target.y < top ||
	   target.x-edge > u32(max(i32)) || target.y-top > u32(max(i32)) { return {}, false }
	origin := [2]i32{i32(target.x-edge),i32(target.y-top)}
	b := Frame_Binding{window=g.window,mapping=v.mapping,image={target.width,target.height}}
	frame, proposed, ok := project_frame(scene.work,scene.metrics,b,origin)
	if !ok || proposed.content.area != target { return {}, false }
	p := Resize_Preview{g.window,layout.generation,layout.revision,g.generation,w.area,
	                    {frame=frame,content=target,released=g.final}}
	if !policy.can_recompose || policy.expensive || policy.preserve_reference { return p, true }

	// Leave each retained pixel at its confirmed screen coordinate. The
	// source offset may already include a parked edge or viewport pan.
	x, y := max(old.x,target.x), max(old.y,target.y)
	right := min(old.x+old.width,target.x+target.width)
	bottom := min(old.y+old.height,target.y+target.height)
	if x >= right || y >= bottom { return p, true }
	crop := v.content
	crop.offset += (y-old.y)*u32(crop.stride)+(x-old.x)
	crop.area = {x,y,right-x,bottom-y}
	p.mark.retained = crop
	return p, true
}

// A clipped preview covers the proposed frame and may expose a sibling
// where the previous frame stood. Neither region is a new press target.
// An outline leaves the confirmed scene visible except for its strokes.
preview_blocks :: proc "contextless" (p: ^Resize_Preview, pixel: Point) -> bool {
	inside :: proc "contextless" (r: protocol.Rect, x, y: u32) -> bool {
		return x >= r.x && y >= r.y && x-r.x < r.width && y-r.y < r.height
	}
	x, y := pixel[0], pixel[1]
	r := p.mark.frame
	if p.mark.retained != {} { return inside(r,x,y) || inside(p.previous,x,y) }
	return inside(r,x,y) && (x == r.x || y == r.y || x-r.x == r.width-1 || y-r.y == r.height-1)
}

// Keep the visual masks with the output that carries them. This private
// diagnostic submits complete composites. The scene revision and the
// output generation have separate owners and independent lifetimes.
Preview_Output :: struct {
	pair: render.Output_Pair,
	visible, submitted: Resize_Preview,
}

// Recheck against the latest desired bounds and controller policy before
// submitting a completed preview. An empty mark accompanies a clean redraw.
stage_preview :: proc "contextless" (out: ^Preview_Output, ticket: render.Output_Ticket, pixels: []protocol.RGB,
                                    scene: ^Frame_Scene, g: ^Window_Geometry, policy: Preview_Policy,
                                    preview: Resize_Preview) -> bool {
	if ticket.generation != g.generation || out.pair.extent != scene.extent { return false }
	if preview != {} {
		current, valid := resize_preview(scene,g,policy)
		if !valid || current != preview { return false }
	}
	w, h := scene.extent[0], scene.extent[1]
	damage: protocol.Regions
	damage.count, damage.rects[0] = 1, {0,0,w,h}
	if !render.stage_output(&out.pair,ticket,0,pixels,w,&damage) { return false }
	out.submitted = preview
	return true
}

finish_preview :: proc "contextless" (out: ^Preview_Output, ticket: render.Output_Ticket, presented: bool) -> bool {
	if !render.finish_output(&out.pair,ticket,presented) { return false }
	if presented { out.visible = out.submitted }
	out.submitted = {}
	return true
}
