package compositor

import "os:protocol"

FRAME_EDGE :: protocol.FRAME_EDGE
FRAME_HEADER :: protocol.TITLE_HEIGHT

// The trusted frame is common. Check the content limits against the
// receiver's own owner record, never a size or an incoming message.
frame_fits :: proc "contextless" (owner: Window_Owner, size: protocol.Extent) -> bool {
	#partial switch owner {
	case .Terminal: return protocol.grid_fits(size)
	case .Application: return protocol.client_size(client_extent({0,0,size[0],size[1]}))
	}
	return false
}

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
	edge :: FRAME_EDGE
	left,top := local[0] < edge,local[1] < edge
	right,bottom := local[0]+edge >= size[0],local[1]+edge >= size[1]
	if left || right {
		if top || bottom {
			return protocol.CURSOR_NW_SE if left == top else protocol.CURSOR_NE_SW
		}
		return protocol.CURSOR_EW
	}
	if top && point_in(local,title_buttons(size[0])) { return protocol.CURSOR_ARROW }
	if top || bottom { return protocol.CURSOR_NS }
	return protocol.CURSOR_ARROW
}

point_in :: proc "contextless" (pixel: Point, area: protocol.Rect) -> bool {
	return pixel[0] >= area.x && pixel[0]-area.x < area.width &&
	       pixel[1] >= area.y && pixel[1]-area.y < area.height
}

scene_hover :: proc "contextless" (c: ^Scene_Cursor($N), scene: ^Hit_Scene(N), pixel: Point, hit: Pointer_Hit) {
	size: protocol.Extent
	owner := Window_Owner.None
	if scene != nil && scene.floating && hit.window != 0 {
		for id,i in scene.windows.ids {
			if hit.window == id {
				a := scene.surfaces[i].area
				size,owner = {a.width,a.height},scene.owners[i]
			}
		}
	}
	hover_point(c,pixel,hit,size,owner)
}

// The square faces take priority where they meet the top resize grip.
// Keep the full grip elsewhere and the wider hit targets between faces.
TITLE_STEP :: protocol.TITLE_STEP
TITLE_SIDE :: 30
#assert(TITLE_SIDE <= TITLE_STEP && TITLE_SIDE+2*3 <= FRAME_HEADER)
#assert(protocol.TITLE_CONTROLS-3*TITLE_STEP >= FRAME_EDGE)
title_buttons :: proc "contextless" (width: u32) -> protocol.Rect {
	if width < protocol.TITLE_CONTROLS { return {} }
	padding :: (FRAME_HEADER-TITLE_SIDE)/2
	return {width-protocol.TITLE_CONTROLS,padding,3*TITLE_STEP,FRAME_HEADER-2*padding}
}
