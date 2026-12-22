package compositor

import "os:tiling"

#assert(tiling.LIMIT == len(Layout{}.windows))

// Reject outstanding replies on policy edits or provider replacement,
// even if the layout identifier stays the same. The controller owns this
// generation and the bindings. A policy never authorizes its own reply.
invalidate_tile_plan :: proc "contextless" (ws: ^Mode_Workspace) -> bool {
	if ws.settings == max(u64) { return false }
	ws.settings += 1
	return true
}

// Explicit order changes never alter stacking, focus or the association
// between a window and its saved floating position.
swap_tiles :: proc "contextless" (ws: ^Mode_Workspace, a, b: Window_Id) -> bool {
	if a == b || ws.settings == max(u64) { return false }
	first, second := -1, -1
	for m, i in ws.members[:ws.count] {
		if !tile_participant(m) { continue }
		if m.window == a { first = i }
		if m.window == b { second = i }
	}
	return swap_positions(ws,first,second)
}

@(private)
swap_positions :: proc "contextless" (ws: ^Mode_Workspace, first, second: int) -> bool {
	if first < 0 || second < 0 || ws.settings == max(u64) { return false }
	ws.members[first], ws.members[second] = ws.members[second], ws.members[first]
	ws.floating[first], ws.floating[second] = ws.floating[second], ws.floating[first]
	ws.settings += 1
	return true
}

promote_tile :: proc "contextless" (ws: ^Mode_Workspace, window: Window_Id) -> bool {
	// Promotion claims the logical master position, even when its
	// previous occupant is minimized and absent from the proposal.
	first := -1
	for m, i in ws.members[:ws.count] {
		if m.role != .Ordinary || m.floating_exception { continue }
		if first < 0 { first = i }
		if m.window == window && !m.minimized {
			return first == i || swap_positions(ws,first,i)
		}
	}
	return false
}

// Only the controller translates between client constraints and outer
// rectangles. The policy can treat every window as an opaque rectangle.
tile_limits :: proc "contextless" (m: Mode_Member, metrics: Frame_Metrics) -> (tiling.Window, bool) {
	edge, title, menu, grip := frame_dimensions(metrics)
	padding := [2]i64{2*edge,2*edge+title}
	floor := [2]i64{menu+grip,1}
	result := tiling.Window{id=u64(m.window)}
	for low, axis in m.minimum {
		high := m.maximum[axis]
		if high != 0 && high < low { return {}, false }
		lo := max(floor[axis],i64(low))+padding[axis]
		if lo > i64(max(u32)) { return {}, false }
		result.minimum[axis] = u32(lo)
		if high != 0 {
			hi := max(floor[axis],i64(high))+padding[axis]
			result.maximum[axis] = u32(min(hi,i64(max(u32))))
		}
	}
	return result, true
}

tile_input :: proc "contextless" (req: ^Mode_Request) -> tiling.Input {
	return {tiling.Rect(req.work),req.windows[:req.count],req.preference.gap}
}

// Derive the exact image size needed for admission, including trusted
// padding around a client narrower than the title controls.
tile_box :: proc "contextless" (m: Mode_Member, metrics: Frame_Metrics, r: tiling.Rect) -> (Mode_Box, bool) {
	edge, title, _, _ := frame_dimensions(metrics)
	width, height := i64(r.width)-2*edge, i64(r.height)-2*edge-title
	if m.maximum[0] != 0 { width = min(width,i64(m.maximum[0])) }
	if width <= 0 || height <= 0 || width > i64(max(u16)) || width*height > i64(max(u32)) ||
	   r.x > u32(max(i32)) || r.y > u32(max(i32)) { return {}, false }
	return {{i32(r.x),i32(r.y)},{u32(width),u32(height)}}, true
}
