package compositor

import "os:protocol"

// The paired profile uses complete frames. Preserve the retained peer and
// the new terminal's actual grid. Among fitting origins use the least
// overlap, then the smallest move from the ordinary layout. Each axis
// needs only the preferred point and the two sides of the peer, clipped
// to the display. Those are the minima of the overlap on that axis.
place_paired_frame :: proc "contextless" (extent,size: protocol.Extent, x,y: i64, peer: protocol.Rect) -> (protocol.Rect,bool) {
	if !protocol.grid_fits(size) || size[0] > extent[0] || size[1] > extent[1] ||
	   peer != {} && !fits(peer,extent) { return {},false }
	work := protocol.Rect{0,0,extent[0],extent[1]}
	w,h := i64(size[0]),i64(size[1])
	ox,oy := contained_origin(work,x,y,w,h)
	left,top := i64(peer.x),i64(peer.y)
	right,bottom := left+i64(peer.width),top+i64(peer.height)
	best: protocol.Rect
	over,travel := i64(max(i64)),i64(max(i64))
	for a in ([3]i64{ox,left-w,right}) {
		for b in ([3]i64{oy,top-h,bottom}) {
			u,v := contained_origin(work,a,b,w,h)
			pixels := max(0,min(u+w,right)-max(u,left))*max(0,min(v+h,bottom)-max(v,top))
			distance := abs(u-ox)+abs(v-oy)
			if pixels < over || pixels == over && distance < travel {
				best = {u32(u),u32(v),size[0],size[1]}
				over,travel = pixels,distance
			}
		}
	}
	return best,true
}
