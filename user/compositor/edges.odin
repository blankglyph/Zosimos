package compositor

import "os:protocol"

FRAME_EDGE :: 8
FRAME_HEADER :: 64

// A retained terminal includes its trusted frame. The geometry scheduler
// operates on just the inner rectangle, as for a separately drawn frame.
inner_grid :: proc "contextless" (r: protocol.Rect) -> protocol.Rect {
	return {r.x+FRAME_EDGE,r.y+FRAME_HEADER,r.width-2*FRAME_EDGE,r.height-FRAME_HEADER-FRAME_EDGE}
}

outer_grid :: proc "contextless" (r: protocol.Rect) -> protocol.Rect {
	return {r.x-FRAME_EDGE,r.y-FRAME_HEADER,r.width+2*FRAME_EDGE,r.height+FRAME_HEADER+FRAME_EDGE}
}

inner_limit :: proc "contextless" (extent: protocol.Extent) -> protocol.Extent {
	return {extent[0]-2*FRAME_EDGE,extent[1]-FRAME_HEADER-FRAME_EDGE}
}

// The same half-open strips supply the directional sprite, validation
// and the pressed control. A title between side grips keeps the arrow.
edge_cursor :: proc "contextless" (local: Point, size: protocol.Extent) -> u64 {
	left,top := local[0] < FRAME_EDGE,local[1] < FRAME_EDGE
	right,bottom := local[0]+FRAME_EDGE >= size[0],local[1]+FRAME_EDGE >= size[1]
	if left || right {
		if top || bottom {
			return protocol.CURSOR_NW_SE if left == top else protocol.CURSOR_NE_SW
		}
		return protocol.CURSOR_EW
	}
	if top || bottom { return protocol.CURSOR_NS }
	return protocol.CURSOR_ARROW
}

point_in :: proc "contextless" (pixel: Point, area: protocol.Rect) -> bool {
	return pixel[0] >= area.x && pixel[0]-area.x < area.width &&
	       pixel[1] >= area.y && pixel[1]-area.y < area.height
}

scene_hover :: proc "contextless" (c: ^Scene_Point, scene: ^Pointer_Scene, pixel: Point, hit: Pointer_Hit) {
	size: protocol.Extent
	if scene != nil && scene.floating && hit.window != 0 {
		for id,i in scene.windows.ids {
			if hit.window == id {
				a := scene.surfaces[i].area
				size = {a.width,a.height}
			}
		}
	}
	hover_point(c,pixel,hit,size)
}
