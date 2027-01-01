package compositor

import "base:intrinsics"
import "os:abi"
import "os:protocol"
import "os:render"

// The isolated worker owns a complete, cursor-free RGB image. Only geometry
// survives with it. No slice from an expiring input grant may remain here.
Previous_Image :: struct {
	id: protocol.Frame_Id,
	extent: protocol.Extent,
	areas: [len(render.Job{}.layers)]protocol.Rect,
	count: int,
}

// Equal-length visible spans, possibly cropped or unaligned. Sixteen RGB
// pixels occupy exactly three vectors. Never inspect padding or the next row.
same_pixels :: proc "contextless" (a, b: []protocol.RGB) -> bool {
	if len(a) != len(b) { return false }
	i := 0
	when ODIN_ARCH == .amd64 {
		V :: #simd[2]u64
		diff := V{}
		left, right := raw_data(a), raw_data(b)
		for ; i+16 <= len(a); i += 16 {
			x, y := cast([^]V)&left[i], cast([^]V)&right[i]
			#unroll for j in 0..<3 {
				diff |= intrinsics.unaligned_load(&x[j]) ~ intrinsics.unaligned_load(&y[j])
			}
		}
		if intrinsics.simd_reduce_or(diff) != 0 { return false }
	}
	for ; i < len(a); i += 1 { if a[i] != b[i] { return false } }
	return true
}

// The ascending walk splits wherever the visible source could change.
// Layer geometry and strides were validated by bind_layers.
span_edge :: proc "contextless" (r: protocol.Rect, x, y: u32, end: ^u32) -> bool {
	if y < r.y || y-r.y >= r.height || r.x+r.width <= x { return false }
	if x < r.x { end^ = min(end^, r.x); return false }
	end^ = min(end^, r.x+r.width)
	return true
}

update_row :: proc "contextless" (row: []protocol.RGB, y: u32, bg: protocol.RGB,
                                 before: []protocol.Rect, layers: []render.Bound_Layer,
                                 damage: ^protocol.Rect) {
	for x := u32(0); x < u32(len(row)); {
		end := u32(len(row))
		covered := false
		for r in before {
			if span_edge(r,x,y,&end) { covered = true }
		}
		// The last covering opaque layer wins, including a lower window
		// newly exposed by moving, resizing or removing its neighbour.
		ink: []protocol.RGB
		for layer in layers {
			r := layer.area
			if span_edge(r,x,y,&end) {
				at := (y-r.y)*layer.stride+(x-r.x)
				ink = layer.pixels[at:]
			}
		}
		next := end
		dst := row[x:end]
		if len(ink) != 0 {
			src := ink[:len(dst)]
			if same_pixels(dst,src) { x = end; continue }
			// Tighten only changed rows. The preceding comparison makes
			// the normal identical row a single streaming read.
			first, last := 0, len(dst)
			for ; first+16 <= last && same_pixels(dst[first:first+16], src[first:first+16]); first += 16 {}
			for ; first+16 <= last && same_pixels(dst[last-16:last], src[last-16:last]); last -= 16 {}
			for ; first < last && dst[first] == src[first]; first += 1 {}
			for ; last > first && dst[last-1] == src[last-1]; last -= 1 {}
			copy(dst[first:last], src[first:last])
			end = x + u32(last)
			x += u32(first)
		} else {
			// The background is a function of y and extent alone.
			if !covered { x = end; continue }
			render.compose_row(layers[:0],x,y,dst,bg)
		}
		if damage.height == 0 { damage^ = {x,y,end-x,1} }
		right := max(damage.x+damage.width,end)
		damage.x = min(damage.x,x)
		damage.width, damage.height = right-damage.x, y+1-damage.y
		x = next
	}
}

compose_image :: proc "contextless" (previous: ^Previous_Image, id: protocol.Frame_Id,
                                    extent: protocol.Extent, layers: []render.Bound_Layer,
                                    output: []protocol.RGB, background: protocol.RGB) -> protocol.Staged_Pixels {
	w, h := extent[0], extent[1]
	request := protocol.Staged_Pixels{id=id, damage={0,0,w,h}}
	if previous.id != {} && previous.extent == extent &&
	   previous.id.generation == id.generation && previous.id.allocation == id.allocation {
		request.base, request.damage = previous.id, {}
	}
	for y in 0..<h {
		bg := background
		if h >= TASK_BAR_HEIGHT && y >= h-TASK_BAR_HEIGHT {
			bg = taskbar_row(int(y-(h-TASK_BAR_HEIGHT)))
		}
		row := output[y*w:][:w]
		if request.base == {} {
			render.compose_row(layers,0,y,row,bg)
		} else {
			update_row(row,y,bg,previous.areas[:previous.count],layers,&request.damage)
		}
	}
	// Even identical content still needs a matching publication and receipt.
	if request.damage == {} { request.damage = {0,0,1,1} }
	previous.id, previous.extent, previous.count = id, extent, len(layers)
	for layer,i in layers { previous.areas[i] = layer.area }
	return request
}

// Called with the entire page-aligned scene after exclusive access returns.
// Clear the unused portion of the final page too. Keep the fixed-size stores
// explicit because the freestanding byte loop dominates small editor updates.
clear_client_tail :: proc "contextless" (backing: ^[protocol.CLIENT_SCENE_PAGES*abi.PAGE]u8) {
	start :: protocol.CLIENT_SLOT*size_of(protocol.RGB)
	tail := backing[start:]
	when ODIN_ARCH == .amd64 {
		V :: #simd[16]u8
		#assert(start%16 == 0 && (protocol.CLIENT_SCENE_PAGES*abi.PAGE-start)%64 == 0)
		if uintptr(raw_data(tail))%align_of(V) == 0 {
			blocks := cast([^]V)raw_data(tail)
			for i := 0; i < len(tail)/16; i += 4 {
				intrinsics.volatile_store(&blocks[i], V{})
				intrinsics.volatile_store(&blocks[i+1], V{})
				intrinsics.volatile_store(&blocks[i+2], V{})
				intrinsics.volatile_store(&blocks[i+3], V{})
			}
			return
		}
	}
	for &b in tail { b = 0 }
}
