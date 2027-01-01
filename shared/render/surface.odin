package render

import "base:intrinsics"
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
	// The paired renderer starts each row with one opaque background.
	// Sixteen RGB triples repeat on a 48-byte boundary. SSE2 is part of
	// the x86-64 baseline. A crop or an odd pitch can misalign the row.
	i := 0
	when S == Bound_Layer && ODIN_ARCH == .amd64 {
		if len(dst) >= 16 {
			tile: [16]protocol.RGB
			for &color in tile { color = background }
			V :: #simd[16]u8
			blocks := transmute([3]V)tile
			for ; i+16 <= len(dst); i += 16 {
				q := cast([^]V)&dst[i]
				intrinsics.unaligned_store(&q[0], blocks[0])
				intrinsics.unaligned_store(&q[1], blocks[1])
				intrinsics.unaligned_store(&q[2], blocks[2])
			}
		}
	}
	for &p in dst[i:] { p = background }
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
