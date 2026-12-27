package compositor

import "os:protocol"
import "os:render"

// Private controller model for one work area and one ordinary window
// layer. Only positions and their back-to-front order come from policy.
Frame_Position :: struct {
	window: Window_Id,
	origin: [2]i32,
}
Frame_Binding :: struct {
	window: Window_Id,
	mapping: u64,
	image: protocol.Extent,
	source: u16,
	park: bool, // Authorized by the controller for this placement.
	pan: Point, // Trusted viewport offset for an oversized image.
}
Frame_Metrics :: struct {
	edge, title, menu, grip: u16, // Logical dimensions supplied by the controller.
	percent: u16,
}
Frame_View :: struct {
	origin: [2]i32, // Preserve the signed placement independently of cropping.
	mapping: u64,
	image: protocol.Extent,
	menu: protocol.Rect,
	content: render.Layer,
	covered: bool, // Retained binding, excluded from presentation and targeting.
}
Frame_Scene :: struct {
	layout: Layout,
	workspace: u32,
	extent: protocol.Extent,
	work: protocol.Rect,
	metrics: Frame_Metrics,
	views: [len(Layout{}.windows)]Frame_View,
}

frame_dimensions :: proc "contextless" (metrics: Frame_Metrics) -> (i64,i64,i64,i64) {
	scale :: proc "contextless" (value, percent: u16) -> i64 {
		return (i64(value)*i64(percent)+99)/100
	}
	edge, title := scale(metrics.edge,metrics.percent), scale(metrics.title,metrics.percent)
	menu, grip := scale(metrics.menu,metrics.percent), scale(metrics.grip,metrics.percent)
	return edge,title,menu,grip
}

// Bring back a fitting frame with both grips and its complete header.
// Use signed arithmetic until the origin is inside the work area.
contained_origin :: proc "contextless" (work: protocol.Rect, x,y,w,h: i64) -> (i64,i64) {
	left,top := i64(work.x),i64(work.y)
	return clamp(x,left,left+i64(work.width)-w),clamp(y,top,top+i64(work.height)-h)
}

// A controller can also use this path without the shell for bring-back.
// Fit the decorated frame first. On intentional parking keep a complete
// menu and grip together, with resize targets inset on the visible edges.
// If the image cannot fit, pan a viewport without resizing the producer.
project_frame :: proc "contextless" (work: protocol.Rect, metrics: Frame_Metrics, b: Frame_Binding,
                                    origin: [2]i32) -> (protocol.Rect, Frame_View, bool) {
	edge, title, menu, grip := frame_dimensions(metrics)
	w, h := i64(b.image[0]), i64(b.image[1])
	// The private renderer represents row stride in u16 and offset in u32.
	if edge == 0 || title == 0 || menu == 0 || grip == 0 || w == 0 || h == 0 ||
	   w > i64(max(u16)) || w*h > i64(max(u32)) || b.mapping == 0 || int(b.source) >= len(render.Job_Id{}.reads) ||
	   !fits(work,{max(u32),max(u32)}) { return {}, {}, false }
	min_w, min_h := 2*edge+menu+grip, 2*edge+title+1
	ww, wh := i64(work.width), i64(work.height)
	if ww < min_w || wh < min_h { return {}, {}, false }
	full_w, full_h := max(w+2*edge,min_w), h+2*edge+title
	fw, fh := min(full_w,ww), min(full_h,wh)
	left, top := i64(work.x), i64(work.y)
	right, bottom := left+ww, top+wh
	x, y := contained_origin(work,i64(origin[0]),i64(origin[1]),fw,fh)
	if b.park && fw == full_w && fh == full_h {
		x = clamp(i64(origin[0]),left+min_w-fw,right-min_w)
		y = clamp(i64(origin[1]),top,bottom-min_h)
	}
	vx := max(left,x)
	vw, vh := min(x+fw,right)-vx, min(y+fh,bottom)-y
	// Re-anchor system controls to the visible frame. A left crop
	// advances the first source pixel but retains the original row pitch.
	sx := vx-x+min(i64(b.pan[0]),max(0,w-(fw-2*edge)))
	sy := min(i64(b.pan[1]),max(0,h-(fh-2*edge-title)))
	cw, ch := min(vw-2*edge,w-sx), min(vh-2*edge-title,h-sy)
	area := protocol.Rect{u32(vx),u32(y),u32(vw),u32(vh)}
	button := protocol.Rect{u32(vx+edge),u32(y+edge),u32(menu),u32(title)}
	dst := protocol.Rect{button.x,button.y+button.height,u32(cw),u32(ch)}
	layer := render.Layer{dst,u32(sy*w+sx),b.source,u16(w)}
	return area, {origin,b.mapping,b.image,button,layer,false}, true
}

// Stage the whole candidate against an exact base. The caller keeps the
// confirmed scene separate until its output ticket is acknowledged.
arrange_frames :: proc "contextless" (candidate: ^Frame_Scene, generation, base: u64, extent: protocol.Extent,
                                     work: protocol.Rect, metrics: Frame_Metrics, live: []Frame_Binding,
                                     order: []Frame_Position, workspace: u32 = 1) -> bool {
	if workspace == 0 || generation == 0 || generation != candidate.layout.generation || base != candidate.layout.revision ||
	   base == max(u64) || !fits(work,extent) || len(order) != len(live) ||
	   len(order) > len(candidate.views) { return false }
	placements: [len(Layout{}.windows)]Placement
	views: [len(placements)]Frame_View
	for p, i in order {
		for b in live {
			if b.window != p.window { continue }
			r, view, ok := project_frame(work,metrics,b,p.origin)
			if !ok { return false }
			placements[i] = {u64(p.window),workspace,0,r}
			// Reordering or recomputing the work area alone cannot expose
			// a covered peer. Only carry this over for the same lifetime.
			for old, j in candidate.layout.windows[:candidate.layout.count] {
				if old.workspace == workspace && old.key == u64(p.window) {
					view.covered = candidate.views[j].covered
					break
				}
			}
			views[i] = view
			break
		}
		// Missing and duplicate identities fail commit_layout together.
	}
	if !commit_layout(&candidate.layout,generation,base+1,extent,placements[:len(order)]) { return false }
	candidate.extent, candidate.work, candidate.metrics = extent, work, metrics
	candidate.workspace, candidate.views = workspace, views
	return true
}

// Raise within this ordinary layer. This action cannot authorize input.
raise_frame :: proc "contextless" (order: []Frame_Position, window: Window_Id) -> bool {
	if window == 0 { return false }
	for p, i in order {
		if p.window != window { continue }
		for j in i..<len(order)-1 { order[j] = order[j+1] }
		order[len(order)-1] = p
		return true
	}
	return false
}

Frame_Edge :: enum { Left, Top, Right, Bottom }
Frame_Hit :: struct {
	hit: Pointer_Hit,
	menu: bool,
	edges: bit_set[Frame_Edge],
}

// Collect only visible content in stacking order. Binding the sources
// and drawing trusted decorations remain separate controller operations.
frame_layers :: proc "contextless" (scene: ^Frame_Scene, layers: ^[len(Layout{}.windows)]render.Layer) -> int {
	count := 0
	for v in scene.views[:scene.layout.count] {
		if v.covered { continue }
		layers[count] = v.content
		count += 1
	}
	return count
}

// Use the same translation in both directions, including viewport pan.
frame_damage :: proc "contextless" (view: Frame_View, dirty: protocol.Rect) -> (protocol.Rect, bool) {
	if view.covered || !fits(dirty,view.image) { return {}, false }
	layer := view.content
	r := layer.area
	sx, sy := layer.offset%u32(layer.stride), layer.offset/u32(layer.stride)
	x, y := max(sx,dirty.x), max(sy,dirty.y)
	end_x, end_y := min(sx+r.width,dirty.x+dirty.width), min(sy+r.height,dirty.y+dirty.height)
	if x >= end_x || y >= end_y { return {}, false }
	return {r.x+(x-sx),r.y+(y-sy),end_x-x,end_y-y}, true
}

frame_hit :: proc "contextless" (scene: ^Frame_Scene, pixel: Point) -> Frame_Hit {
	x, y := pixel[0], pixel[1]
	#reverse for w, i in scene.layout.windows[:scene.layout.count] {
		if scene.views[i].covered { continue }
		a := w.area
		if x < a.x || x-a.x >= a.width || y < a.y || y-a.y >= a.height { continue }
		v := scene.views[i]
		r := v.content.area
		result := Frame_Hit{hit={window=Window_Id(w.key),local={x-a.x,y-a.y},frame=true}}
		edge := v.menu.x-a.x
		if x < v.menu.x { result.edges += {.Left} }
		if y < v.menu.y { result.edges += {.Top} }
		if x-a.x >= a.width-edge { result.edges += {.Right} }
		if y-a.y >= a.height-edge { result.edges += {.Bottom} }
		if result.edges != {} { return result }
		if y < r.y {
			result.menu = x-v.menu.x < v.menu.width
			return result
		}
		// Padding around a tiny client belongs to the system.
		if x-r.x >= r.width || y-r.y >= r.height { return result }
		stride, offset := u32(v.content.stride), v.content.offset
		local := Point{offset%stride+(x-r.x),offset/stride+(y-r.y)}
		return {hit={Window_Id(w.key),local,false,v.mapping}}
	}
	return {}
}

// Include previews still visible or able to land, even after the pointer
// reverses or the request is refused. Only presentation retires the mask.
confirmed_frame_hit :: proc "contextless" (confirmed, pending: ^Frame_Scene, pixel: Point,
                                           feedback: ^Preview_Output = nil) -> Frame_Hit {
	if confirmed == nil || confirmed.layout.generation == 0 { return {} }
	if feedback != nil && (preview_blocks(&feedback.visible,pixel) ||
	   feedback.pair.pending && preview_blocks(&feedback.submitted,pixel)) { return {} }
	hit := frame_hit(confirmed,pixel)
	if pending != nil && (confirmed.layout.generation != pending.layout.generation ||
	   frame_hit(pending,pixel) != hit) { return {} }
	return hit
}

// Update only after presentation. Pass zero on ordinary confirmation and
// a live window only on deliberate, authorized activation. This history
// orders candidates for switching and never grants keyboard delivery.
Frame_History :: struct {
	generation: u64,
	recent: [len(Layout{}.windows)]Window_Id,
}

remember_frame :: proc "contextless" (history: ^Frame_History, confirmed: ^Frame_Scene, activated: Window_Id,
                                   minimized: []Window_Id = nil) -> bool {
	layout := &confirmed.layout
	if layout.generation == 0 || layout.revision == 0 { return false }
	live :: proc "contextless" (layout: ^Layout, id: Window_Id) -> bool {
		for w in layout.windows[:layout.count] { if Window_Id(w.key) == id { return true } }
		return false
	}
	// Minimized lifetimes are absent from the scene. Keep their deliberate
	// activation order, but never accept them as newly activated.
	if len(minimized) > len(history.recent)-layout.count { return false }
	for id, i in minimized {
		if id == 0 || live(layout,id) { return false }
		for prior in minimized[:i] { if prior == id { return false } }
	}
	if activated != 0 {
		if !live(layout,activated) { return false }
		for w, i in layout.windows[:layout.count] {
			if Window_Id(w.key) == activated && confirmed.views[i].covered { return false }
		}
	}
	ids: [len(history.recent)]Window_Id
	for w, i in layout.windows[:layout.count] { ids[i] = Window_Id(w.key) }
	copy(ids[layout.count:],minimized)
	remember_lifetimes(history,layout.generation,activated,ids[:layout.count+len(minimized)])
	return true
}

@(private)
remember_lifetimes :: proc "contextless" (history: ^Frame_History, generation: u64, activated: Window_Id, live: []Window_Id) {
	next := Frame_History{generation=generation}
	n := 0
	if activated != 0 { next.recent[0], n = activated, 1 }
	if history.generation == generation {
		for id in history.recent {
			if id == 0 || n == len(next.recent) { break }
			if id == activated { continue }
			for member in live {
				if member == id {
					next.recent[n] = id
					n += 1
					break
				}
			}
		}
	}
	history^ = next
}
