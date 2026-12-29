package compositor

import "os:protocol"

// The trusted outer frame uses four-pixel borders with a shared
// title. The client owns only the rectangular body inside.
client_extent :: proc "contextless" (r: protocol.Rect) -> protocol.Extent {
	if r.width < 8 || r.height < protocol.CLIENT_FRAME_HEIGHT { return {} }
	return {r.width-8,r.height-protocol.CLIENT_FRAME_HEIGHT}
}

fits_client :: proc "contextless" (r: protocol.Rect,work: protocol.Extent) -> bool {
	return protocol.client_size(client_extent(r)) && r.width <= work[0] && r.height <= work[1] &&
	       r.x <= work[0]-r.width && r.y <= work[1]-r.height
}

client_maximum :: proc "contextless" (work: protocol.Extent) -> protocol.Rect {
	w,h := min(work[0],protocol.CLIENT_MAX[0]+2*CLIENT_EDGE),min(work[1],protocol.CLIENT_MAX[1]+protocol.CLIENT_FRAME_HEIGHT)
	return {(work[0]-w)/2,(work[1]-h)/2,w,h}
}

fit_client :: proc "contextless" (r: protocol.Rect, work: protocol.Extent) -> protocol.Rect {
	if r.width > work[0] || r.height > work[1] { return {} }
	a := protocol.Rect{min(r.x,work[0]-r.width),min(r.y,work[1]-r.height),r.width,r.height}
	if !fits_client(a,work) { return {} }
	return a
}
