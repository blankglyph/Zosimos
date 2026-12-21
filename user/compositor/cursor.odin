package compositor

import "os:protocol"

// Trusted, monochrome software cursor. A space leaves the clean scene
// untouched. The outline remains visible on both light and dark surfaces.
Cursor_Shape :: struct {
	size: protocol.Extent,
	hotspot: Point,
	mask: string,
}

system_arrow :: proc "contextless" () -> Cursor_Shape {
	return {{12,16}, {0,0},
		"#           " +
		"##          " +
		"#.#         " +
		"#..#        " +
		"#...#       " +
		"#....#      " +
		"#.....#     " +
		"#......#    " +
		"#.......#   " +
		"#........#  " +
		"#.....##### " +
		"#..#..#     " +
		"#.# #..#    " +
		"##  #..#    " +
		"     #..#   " +
		"      ##    "}
}

Cursor_Sprite :: struct {
	area: protocol.Rect,
	stride: int,
	mask: string,
}

// The projected point remains fixed as shapes change. Clip the mask
// around that point and keep its original stride for partial rows.
place_cursor :: proc "contextless" (extent: protocol.Extent, pixel: Point, shape: Cursor_Shape) -> (Cursor_Sprite, bool) {
	if u64(shape.size[0])*u64(shape.size[1]) != u64(len(shape.mask)) { return {}, false }
	dst, src, size: Point
	for p, i in pixel {
		h := shape.hotspot[i]
		if p >= extent[i] || h >= shape.size[i] { return {}, false }
		dst[i], src[i] = p-min(p,h), h-min(p,h)
		size[i] = min(shape.size[i]-src[i], extent[i]-dst[i])
	}
	stride := int(shape.size[0])
	start := int(src[1])*stride + int(src[0])
	return {{dst[0], dst[1], size[0], size[1]}, stride, shape.mask[start:]}, true
}

// Overlay last, after compose_row has restored the underlying span.
cursor_row :: proc "contextless" (sprite: Cursor_Sprite, x, y: u32, dst: []protocol.RGB) {
	r := sprite.area
	if y < r.y || y-r.y >= r.height { return }
	left := max(int(x), int(r.x))
	right := min(int(x)+len(dst), int(r.x)+int(r.width))
	if left >= right { return }
	at := int(y-r.y)*sprite.stride + left-int(r.x)
	for i in left..<right {
		switch sprite.mask[at+i-left] {
		case '#': dst[i-int(x)] = {0,0,0}
		case '.': dst[i-int(x)] = {255,255,255}
		}
	}
}
