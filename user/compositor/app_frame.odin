package compositor

import "os:protocol"

// An application owns only the rectangular body inside the shared frame.
client_extent :: proc "contextless" (r: protocol.Rect) -> protocol.Extent {
	if r.width < protocol.FRAME_WIDTH || r.height < protocol.FRAME_HEIGHT { return {} }
	return {r.width-protocol.FRAME_WIDTH,r.height-protocol.FRAME_HEIGHT}
}

fits_client :: proc "contextless" (r: protocol.Rect,work: protocol.Extent) -> bool {
	return protocol.client_size(client_extent(r)) && r.width <= work[0] && r.height <= work[1] &&
	       r.x <= work[0]-r.width && r.y <= work[1]-r.height
}

client_maximum :: proc "contextless" (work: protocol.Extent) -> protocol.Rect {
	w,h := min(work[0],protocol.CLIENT_MAX[0]+protocol.FRAME_WIDTH),min(work[1],protocol.CLIENT_MAX[1]+protocol.FRAME_HEIGHT)
	return {(work[0]-w)/2,(work[1]-h)/2,w,h}
}

fit_client :: proc "contextless" (r: protocol.Rect, work: protocol.Extent) -> protocol.Rect {
	if r.width > work[0] || r.height > work[1] { return {} }
	a := protocol.Rect{min(r.x,work[0]-r.width),min(r.y,work[1]-r.height),r.width,r.height}
	if !fits_client(a,work) { return {} }
	return a
}
