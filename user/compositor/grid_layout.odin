package compositor

import "os:abi"
import "os:protocol"

// A window keeps its session slot when its sibling disappears. Zero area
// means detached. The ordered Layout contains only visible placements.
Window_State :: enum int { New, Open, Closed, Failed, Lost }

// The session outlives both the renderer and the desktop. Keep this
// budget even after a successful manual retry or a close and reopen.
VIEW_RESTARTS :: 3
View_Record :: struct {
	state: Window_State,
	restarts: int,
}

view_failed :: proc "contextless" (view: ^View_Record) -> Window_State {
	if view.state == .Open {
		if view.restarts < VIEW_RESTARTS { view.restarts += 1 }
		else { view.state = .Failed }
	}
	return view.state
}

placed :: proc "contextless" (state: Window_State) -> bool {
	return state == .Open || state == .Failed || state == .Lost
}

Grid_Areas :: [protocol.GRID_WINDOWS]protocol.Rect
GRID_LAYOUT_VERSION :: 1

grid_areas :: proc "contextless" (open: [protocol.GRID_WINDOWS]bool, extent: protocol.Extent) -> (Grid_Areas, bool) {
	w :: protocol.WINDOW_WIDTH
	h :: protocol.WINDOW_HEIGHT
	areas: Grid_Areas
	if extent[0] < w || extent[1] < h { return {}, false }
	y := (extent[1]-h)/2
	if open[0] && open[1] {
		if extent[0] < 2*w { return {}, false }
		gap := min(u32(60), extent[0]-2*w)
		x := (extent[0]-2*w-gap)/2
		areas = {{x,y,w,h}, {x+w+gap,y,w,h}}
	} else {
		for visible, i in open {
			if visible { areas[i] = {(extent[0]-w)/2,y,w,h} }
		}
	}
	return areas, true
}

// The policy sees only the eligible slots and geometry. The controller
// supplies the current generation and revision and owns all associations.
// Keep the paired backend's fixed dimensions and order until it is replaced.
Grid_Proposal :: struct {
	generation, base: u64,
	areas: Grid_Areas,
}

valid_grid :: proc "contextless" (areas: Grid_Areas, extent: protocol.Extent) -> bool {
	for area in areas {
		if area == {} { continue }
		if area.width != protocol.WINDOW_WIDTH || area.height != protocol.WINDOW_HEIGHT ||
		   !fits(area, extent) { return false }
	}
	return areas[1] == {} || areas[0].x+areas[0].width <= areas[1].x
}

commit_grid :: proc "contextless" (layout: ^Layout, proposal: Grid_Proposal,
                                  eligible: [protocol.GRID_WINDOWS]bool, extent: protocol.Extent) -> bool {
	if proposal.generation != layout.generation || proposal.base != layout.revision ||
	   layout.revision == max(u64) || !valid_grid(proposal.areas, extent) { return false }
	placements: [protocol.GRID_WINDOWS]Placement
	n := 0
	for area, i in proposal.areas {
		if (area != {}) != eligible[i] { return false }
		if area == {} { continue }
		placements[n] = {u64(i+1),1,0,area}
		n += 1
	}
	return commit_layout(layout, layout.generation, layout.revision+1, extent, placements[:n])
}

// The scene checks the entire proposal before retiring a grant or moving
// any pixels. Only the supervisor's private CONTROL accepts this format.
decode_grid :: proc "contextless" (m: ^abi.Message, extent: protocol.Extent) -> (Grid_Areas, int) {
	if m.length < 2 || m.length > len(m.bytes) || m.bytes[1] != GRID_LAYOUT_VERSION ||
	   (m.bytes[0] != 'l' && m.bytes[0] != 't') || (m.length-2)%size_of(protocol.Rect) != 0 {
		return {}, abi.INVALID
	}
	if m.length > 2+size_of(Grid_Areas) { return {}, abi.NO_SPACE }
	if m.length != 2+size_of(Grid_Areas) { return {}, abi.INVALID }
	areas: Grid_Areas
	copy((cast(^[size_of(areas)]u8)&areas)[:], m.bytes[2:m.length])
	if !valid_grid(areas, extent) { return {}, abi.INVALID }
	return areas, 0
}

// Bounds were validated against the surface before recording damage.
grid_content :: proc "contextless" (r: protocol.Rect) -> (protocol.Rect, bool) {
	if r.y >= FRAME_HEADER { return r, true }
	if r.height <= FRAME_HEADER-r.y { return {}, false }
	return {r.x,FRAME_HEADER,r.width,r.height-(FRAME_HEADER-r.y)}, true
}

// Only the surviving desktop can associate the fixed slots with their
// terminal sessions. Recheck the complete placement against those slots
// and the current output before issuing a fresh takeover transaction.
recover_grid :: proc "contextless" (saved: ^Layout, eligible: [protocol.GRID_WINDOWS]bool,
                                   extent: protocol.Extent) -> (Grid_Areas, bool) {
	areas: Grid_Areas
	if saved.generation == 0 || saved.revision == 0 || saved.count < 0 || saved.count > len(areas) {
		return {},false
	}
	prev: u64
	for p in saved.windows[:saved.count] {
		if p.key <= prev || p.key > len(areas) || p.workspace != 1 || p.group != 0 || p.area == {} {
			return {},false
		}
		areas[p.key-1], prev = p.area,p.key
	}
	for area, i in areas { if (area != {}) != eligible[i] { return {},false } }
	if !valid_grid(areas,extent) { return {},false }
	return areas,true
}
