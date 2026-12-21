package compositor

import "os:protocol"

// Borrow the fixed grid's geometry for one controller decision. Keep the
// window names with that scene. A slot can be reused in the next layout.
Pointer_Scene :: struct {
	surfaces: []Surface,
	windows: Grid_Windows,
	header: u32,
}

Pointer_Hit :: struct {
	window: Window_Id,
	local: Point,
	frame: bool,
}

// For this unscaled grid translation is the entire inverse transform.
// An occluding surface without a live binding still blocks the one below.
grid_hit :: proc "contextless" (scene: ^Pointer_Scene, pixel: Point) -> Pointer_Hit {
	if scene == nil { return {} }
	slot := hit_test(scene.surfaces, pixel[0], pixel[1])-1
	if slot < 0 || slot >= len(scene.windows.ids) { return {} }
	id := scene.windows.ids[slot]
	if id == 0 { return {} }
	r := scene.surfaces[slot].area
	local := Point{pixel[0]-r.x, pixel[1]-r.y}
	return {id, local, local[1] < scene.header}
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
held_origin :: proc "contextless" (scene: ^Pointer_Scene, owner: Window_Id) -> (Point, bool) {
	if scene == nil || owner == 0 { return {}, false }
	for id, i in scene.windows.ids {
		if id != owner || i >= len(scene.surfaces) { continue }
		s := scene.surfaces[i]
		if s.visible && s.area.width > 0 && s.area.height > 0 {
			return {s.area.x, s.area.y}, true
		}
	}
	return {}, false
}

// Invalidate delivery before reporting loss. Keep the physical hold until
// release or explicit device resynchronization. Never transfer it on hover.
held_point :: proc "contextless" (button: ^Primary_Button, authorized: Pointer_Route,
                                   confirmed, pending: ^Pointer_Scene, pixel: Point) -> ([2]i64, bool) {
	if !button.down || button.delivered.generation == 0 { return {}, false }
	origin, valid := held_origin(confirmed, button.delivered.window)
	if pending != nil {
		next, live := held_origin(pending, button.delivered.window)
		valid = valid && live && next == origin
	}
	if !valid || authorized != button.delivered {
		button.delivered = {}
		return {}, false
	}
	return {i64(pixel[0])-i64(origin[0]), i64(pixel[1])-i64(origin[1])}, true
}
