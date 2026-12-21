package render

import "os:protocol"

// Opaque CPU surfaces for the diagnostic. The caller owns the backing
// storage. No physical addresses, device formats or GPU handles cross IPC.
Surface :: struct {
	area: protocol.Rect,
	pixels: []protocol.RGB,
	visible: bool,
}

// Build a visible horizontal span in stacking order, independent of arrival
// order. A repaint of a lower surface must leave its covering window intact.
compose_row :: proc "contextless" (surfaces: []Surface, x, y: u32, dst: []protocol.RGB, background: protocol.RGB) {
	for &p in dst { p = background }
	for s in surfaces {
		r := s.area
		if !s.visible || y < r.y || y-r.y >= r.height { continue }
		left := max(int(x), int(r.x))
		right := min(int(x)+len(dst), int(r.x)+int(r.width))
		if left >= right { continue }
		at := int(y-r.y)*int(r.width)+left-int(r.x)
		copy(dst[left-int(x):right-int(x)], s.pixels[at:at+right-left])
	}
}
