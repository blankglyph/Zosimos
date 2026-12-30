package render

import "os:protocol"

// A local description after decoding. No public packet numbers or methods.
// Only complete top-down opaque sRGB at unit scale is supported here.
Client_Image :: struct {
	size: protocol.Extent,
	offset, stride, limit: u64, // byte units from the start of this allocation
	version, scale, flags: u32,
	format: enum { Unknown, RGB24_sRGB },
}
#assert(size_of(protocol.RGB) == 3)

visible_end :: proc "contextless" (img: Client_Image, offer: protocol.Extent, granted: u64) -> (u64,bool) {
	if img.version != 1 || img.format != .RGB24_sRGB || img.flags != 0 || img.scale != 1 ||
	   img.size != offer || !protocol.client_size(offer) ||
	   img.limit > granted || granted > protocol.CLIENT_BYTES || img.offset > img.limit { return 0,false }
	// Validate dimensions before multiplication. Division bounds the row
	// count before forming either the last row offset or the exclusive end.
	row := u64(offer[0])*3
	rows := u64(offer[1])-1
	room := img.limit-img.offset
	if img.stride < row || img.stride > 2880 || row > room ||
	   rows > (room-row)/img.stride { return 0,false }
	return img.offset+rows*img.stride+row,true
}

// The trusted controller supplies the exact outer slot. No client-selected
// destination, chrome or padding. The caller clears the whole withdrawn
// slot (including unused page bytes) before composing a fresh picture.
body_row :: proc "contextless" (slot: []protocol.RGB, size: protocol.Extent, y: int) -> []protocol.RGB {
	start := (y+protocol.TITLE_HEIGHT)*(int(size[0])+protocol.FRAME_WIDTH)+protocol.FRAME_EDGE
	return slot[start:][:size[0]]
}

copy_client :: proc "contextless" (slot: []protocol.RGB, offer: protocol.Extent,
                                  img: Client_Image, source: []u8) -> bool {
	_,ok := visible_end(img,offer,u64(len(source)))
	if !ok || len(slot) != int((offer[0]+protocol.FRAME_WIDTH)*(offer[1]+protocol.FRAME_HEIGHT)) { return false }
	for y in 0..<int(offer[1]) {
		row := body_row(slot,offer,y)
		start := img.offset+u64(y)*img.stride
		dst := (cast([^]u8)raw_data(row))[:len(row)*3]
		copy(dst,source[start:][:len(dst)])
	}
	return true
}

// Use separate private storage for just the confirmed pixels. Refresh
// before overwriting S. The caller can split work between control turns.
mirror_rows :: proc "contextless" (slot, private_body: []protocol.RGB, size: protocol.Extent,
                                   first, end: int, restore: bool) -> bool {
	if !protocol.client_size(size) || first < 0 || first >= end || end > int(size[1]) ||
	   len(slot) != int((size[0]+protocol.FRAME_WIDTH)*(size[1]+protocol.FRAME_HEIGHT)) || len(private_body) < int(size[0]*size[1]) { return false }
	for y in first..<end {
		dst := body_row(slot,size,y)
		src := private_body[y*int(size[0]):][:size[0]]
		if restore { copy(dst,src) } else { copy(src,dst) }
	}
	return true
}

// Clip validated content to a trusted viewport and the output. Signed
// positions are widened before any edge calculation. No hit on empty.
client_crop :: proc "contextless" (size: protocol.Extent, x,y: i32, viewport: protocol.Rect,
                                  display: protocol.Extent) -> (Layer,bool) {
	if !protocol.client_size(size) { return {},false }
	left,top := max(i64(x),i64(viewport.x)),max(i64(y),i64(viewport.y))
	right := min(i64(x)+i64(size[0]),i64(viewport.x)+i64(viewport.width),i64(display[0]))
	bottom := min(i64(y)+i64(size[1]),i64(viewport.y)+i64(viewport.height),i64(display[1]))
	if left >= right || top >= bottom { return {},false }
	stride := size[0]+protocol.FRAME_WIDTH
	return {area={u32(left),u32(top),u32(right-left),u32(bottom-top)},stride=u16(stride),
	        offset=(protocol.TITLE_HEIGHT+u32(top-i64(y)))*stride+protocol.FRAME_EDGE+u32(left-i64(x))},true
}

// Fit the entire frame, even when opening the guide. Clipping alone
// cannot keep a modal button or a close control reachable.
place_client :: proc "contextless" (size, work: protocol.Extent, x,y: i32) -> (protocol.Rect,bool) {
	if !protocol.client_size(size) { return {},false }
	w,h := size[0]+protocol.FRAME_WIDTH,size[1]+protocol.FRAME_HEIGHT
	if w > work[0] || h > work[1] { return {},false }
	return {min(u32(max(x,0)),work[0]-w),min(u32(max(y,0)),work[1]-h),w,h},true
}
