package compositor

import "os:protocol"

// Borrow the grid's geometry for one controller decision. Keep the
// window names with that scene. A slot can be reused in the next layout.
Hit_Scene :: struct($N: int) {
	surfaces: []Surface,
	windows: Window_Names(N),
	owners: [N]Window_Owner, // From the same records as the names.
	header: u32, // The fixed pair's uniform header. Unused where an owner is named.
	floating, reordering: bool,
	popup: protocol.Rect, // The confirmed Start menu covers any window beneath it.
	order: Window_Order,
	later: Window_Order,
	next: Window_Order, // Beyond a pair, the order of the outstanding switch.
	parked: u8,
	disputed: [4*N]protocol.Rect, // Four for each slot.
	layouts: [N]u64, // Content interpretation, independent of repaint.
}
Pointer_Scene :: Hit_Scene(FLOATING_LIMIT)

Pointer_Hit :: struct {
	window: Window_Id,
	local: Point,
	frame: bool,
	mapping: u64,
}

// For this unscaled grid translation is the entire inverse transform.
// An occluding surface without a live binding still blocks the one below.
grid_hit :: proc "contextless" (scene: ^Hit_Scene($N), pixel: Point) -> Pointer_Hit {
	if scene == nil || point_in(pixel,scene.popup) { return {} }
	slot := hit_test(scene.surfaces, pixel[0], pixel[1])-1
	if scene.floating { slot = top_hit(scene.order,scene.surfaces,scene.parked,pixel) }
	if slot < 0 || slot >= len(scene.windows.ids) { return {} }
	id := scene.windows.ids[slot]
	if id == 0 { return {} }
	shape := Frame_Shape{scene.header,FRAME_EDGE}
	if owner := scene.owners[slot]; owner != .None { shape = frame_shape(owner) }
	else {
		// A shared title height does not identify the owner or its grips.
		when N > protocol.GRID_WINDOWS { if slot >= protocol.GRID_WINDOWS || len(scene.surfaces) > protocol.GRID_WINDOWS { return {} } }
	}
	r := scene.surfaces[slot].area
	local := Point{pixel[0]-r.x, pixel[1]-r.y}
	if local[1] < shape.header || scene.floating && edge_cursor(local,{r.width,r.height},shape.edge) != protocol.CURSOR_ARROW { return {id, local, true, 0} }
	if scene.layouts[slot] == 0 { return {} }
	return {id, local, false, scene.layouts[slot]}
}

// Would the outstanding order show a different window here? The pair has
// no record of that order, so its whole overlap stays in doubt. With more
// windows, peers that merely overlap each other keep their input.
reorder_doubt :: proc "contextless" (scene: ^Hit_Scene($N), pixel: Point) -> bool {
	if !scene.reordering { return false }
	when N > protocol.GRID_WINDOWS {
		shown := top_hit(scene.order,scene.surfaces,scene.parked,pixel)
		return shown != top_hit(scene.next,scene.surfaces,scene.parked,pixel) ||
		       scene.later != {} && shown != top_hit(scene.later,scene.surfaces,scene.parked,pixel)
	} else {
		return len(scene.surfaces) == 2 && point_in(pixel,scene.surfaces[0].area) && point_in(pixel,scene.surfaces[1].area)
	}
}

order_rank :: proc "contextless" (order: Window_Order, slot: int) -> int {
	for s,i in order { if int(s) == slot { return i } }
	return len(order)
}

// The window hit is in front of this slot and will stay there, so nothing
// the slot did or is about to do could have been visible at the pixel. A
// window that only just came forward is refused by its own cutoff instead.
// The pair's order can run ahead of the screen and never answers yes.
hidden_behind :: proc "contextless" (scene: ^Hit_Scene($N), hit: Window_Id, slot: int) -> bool {
	when N > protocol.GRID_WINDOWS {
		if hit == 0 { return false }
		for id,i in scene.windows.ids {
			if id == hit {
				return order_rank(scene.order,i) < order_rank(scene.order,slot) &&
				       (!scene.reordering || order_rank(scene.next,i) < order_rank(scene.next,slot) &&
				       (scene.later == {} || order_rank(scene.later,i) < order_rank(scene.later,slot)))
			}
		}
	}
	return false
}

// A nil confirmed scene means unavailable. A nil pending scene means no
// competing switch can land. Hover alone never changes focus or stacking.
pointer_hit :: proc "contextless" (confirmed, pending: ^Pointer_Scene, pixel: Point) -> Pointer_Hit {
	hit := grid_hit(confirmed, pixel)
	if pending != nil && grid_hit(pending, pixel) != hit { return {} }
	return hit
}

// Internal result of checking a live method grant. Never accept this pair
// from a client. A fresh authorization must have a fresh generation.
Pointer_Route :: struct {
	window: Window_Id,
	generation: u64,
}

Primary_Button :: struct {
	down: bool,
	delivered: Pointer_Route,
}

Press_Action :: enum { Ignore, Frame, Select, Deliver }

// Resolve an ordinary press outside capture. Selecting the window consumes
// the entire gesture. Never defer a client press until the cue arrives.
primary_press :: proc "contextless" (button: ^Primary_Button, hit: Pointer_Hit, focused: Window_Id, authorized: Pointer_Route) -> Press_Action {
	if button.down { return .Ignore }
	button^ = {down=true}
	if hit.window == 0 { return .Ignore }
	if hit.frame { return .Frame }
	if focused != hit.window { return .Select }
	if authorized.window != focused || authorized.generation == 0 { return .Ignore }
	button.delivered = authorized
	return .Deliver
}

// A release can only complete a delivered press on the same live route.
// Pass an empty route on loss. A late release cannot activate anything.
primary_release :: proc "contextless" (button: ^Primary_Button, authorized: Pointer_Route) -> bool {
	deliver := button.down && authorized.generation != 0 && button.delivered == authorized
	button^ = {}
	return deliver
}

// Only the scroll grant for the hit region is relevant. No keyboard
// authority, fallback recipient or focus change accompanies this action.
scroll_allowed :: proc "contextless" (hit: Pointer_Hit, scroll: Pointer_Route, region: protocol.Rect) -> bool {
	if hit.frame || hit.window == 0 || hit.window != scroll.window || scroll.generation == 0 { return false }
	x, y := hit.local[0], hit.local[1]
	return x >= region.x && y >= region.y && x-region.x < region.width && y-region.y < region.height
}

// A held press follows the original live window, even outside its bounds.
// For a translating grid a changed origin requires a new confirmed mapping.
held_origin :: proc "contextless" (scene: ^Hit_Scene($N), owner: Window_Id) -> (Point, u64) {
	if scene == nil || owner == 0 { return {}, 0 }
	for id, i in scene.windows.ids {
		if id != owner || i >= len(scene.surfaces) { continue }
		s := scene.surfaces[i]
		if s.visible && s.area.width > 0 && s.area.height > 0 {
			return {s.area.x, s.area.y}, scene.layouts[i]
		}
	}
	return {}, 0
}

// Check releases too. A stationary pointer can outlive a layout switch.
held_mapping :: proc "contextless" (confirmed, pending: ^Pointer_Scene, owner: Window_Id, mapping: u64) -> (Point, bool) {
	origin, layout := held_origin(confirmed, owner)
	valid := layout != 0 && layout == mapping
	if pending != nil {
		next, proposed := held_origin(pending, owner)
		valid = valid && proposed == layout && next == origin
	}
	return origin, valid
}

// Invalidate delivery before reporting loss. Keep the physical hold until
// release or explicit device resynchronization. Never transfer it on hover.
held_point :: proc "contextless" (button: ^Primary_Button, authorized: Pointer_Route,
                                   confirmed, pending: ^Pointer_Scene, pixel: Point, mapping: u64) -> ([2]i64, bool) {
	if !button.down || button.delivered.generation == 0 { return {}, false }
	origin, valid := held_mapping(confirmed, pending, button.delivered.window, mapping)
	if !valid || authorized != button.delivered {
		button.delivered = {}
		return {}, false
	}
	return {i64(pixel[0])-i64(origin[0]), i64(pixel[1])-i64(origin[1])}, true
}
