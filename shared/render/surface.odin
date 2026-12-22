package render

import "os:protocol"

// Opaque CPU surfaces for the diagnostic. The caller owns the backing
// storage. No physical addresses, device formats or GPU handles cross IPC.
Surface :: struct {
	area: protocol.Rect,
	pixels: []protocol.RGB,
	visible: bool,
}

// Only validated renderer bindings can supply a cropped row stride.
// Writable surfaces in the paired desktop remain tightly packed.
Bound_Layer :: struct {
	using surface: Surface,
	stride: u32,
}

// Build a visible horizontal span in stacking order, independent of arrival
// order. A repaint of a lower surface must leave its covering window intact.
compose_row :: proc "contextless" (surfaces: []$S, x, y: u32, dst: []protocol.RGB, background: protocol.RGB) where S == Surface || S == Bound_Layer {
	for &p in dst { p = background }
	for s in surfaces {
		r := s.area
		if !s.visible || y < r.y || y-r.y >= r.height { continue }
		left := max(int(x), int(r.x))
		right := min(int(x)+len(dst), int(r.x)+int(r.width))
		if left >= right { continue }
		stride := r.width
		when S == Bound_Layer { stride = s.stride }
		at := int(y-r.y)*int(stride)+left-int(r.x)
		copy(dst[left-int(x):right-int(x)], s.pixels[at:at+right-left])
	}
}
