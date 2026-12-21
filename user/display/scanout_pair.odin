package display

import "os:abi"
import "os:protocol"

// The service writes only screen.pixels. The other image stays read-only
// until the switch and flush have both completed.
Scanout_Pair :: struct {
	front: []u32,
	hidden: u32,
	repair, changed: protocol.Rect,
}

cover :: proc "contextless" (a, b: protocol.Rect) -> protocol.Rect {
	if a == {} { return b }
	if b == {} { return a }
	x, y := min(a.x, b.x), min(a.y, b.y)
	return {x, y, max(a.x+a.width,b.x+b.width)-x, max(a.y+a.height,b.y+b.height)-y}
}

// Called only for validated tiles. On the first partial write bring the
// older backing up to date once. A replacement scene starts with a full
// fill, superseding even an abandoned, partially written batch.
stage :: proc "contextless" (pair: ^Scanout_Pair, s: ^Scanout, r: protocol.Rect) -> bool {
	d := s.layout
	if r == (protocol.Rect{0,0,d.width,d.height}) {
		pair.changed = r
		return true
	}
	if pair.changed == {} {
		old := pair.repair
		if old == {} { return false }
		// Only repair stale pixels that the first write will leave
		// untouched. The host transfer still includes the whole repair.
		right := old.x+old.width
		left_edge, right_edge := max(old.x,r.x), min(right,r.x+r.width)
		for y in old.y..<old.y+old.height {
			row := y*d.stride
			if y < r.y || y >= r.y+r.height || left_edge >= right_edge {
				copy(s.pixels[row+old.x:row+right], pair.front[row+old.x:row+right])
				continue
			}
			if old.x < left_edge {
				copy(s.pixels[row+old.x:row+left_edge], pair.front[row+old.x:row+left_edge])
			}
			if right_edge < right {
				copy(s.pixels[row+right_edge:row+right], pair.front[row+right_edge:row+right])
			}
		}
	}
	pair.changed = cover(pair.changed, r)
	return true
}

valid_window :: proc "contextless" (a: protocol.Rect, d: abi.Display_Layout) -> bool {
	return a.width == protocol.WINDOW_WIDTH && a.height == protocol.WINDOW_HEIGHT &&
	       a.x < d.width && a.y < d.height && a.width <= d.width-a.x && a.height <= d.height-a.y
}

valid_output :: proc "contextless" (p: ^protocol.Bulk_Output, d: abi.Display_Layout) -> bool {
	if p.version != protocol.BULK_VERSION || p.slot >= protocol.GRID_WINDOWS || !valid_window(p.area, d) ||
	   p.damage.count == 0 || !protocol.valid_regions(&p.damage, false) { return false }
	for r in p.damage.rects[:p.damage.count] { if r.y < 64 { return false } }
	return true
}

// Validate both descriptions before mapping the source or changing even
// the hidden image. Header and caret are separate from body damage.
decode_batch :: proc "contextless" (batch: ^protocol.Output_Batch, d: abi.Display_Layout,
                                    bodies: ^[protocol.GRID_WINDOWS]protocol.Bulk_Output) -> bool {
	if batch.version != protocol.OUTPUT_VERSION { return false }
	right: u32
	for &w, i in batch.windows {
		if w == {} { continue }
		if !valid_window(w.area, d) || w.area.x < right || w.header > 1 || w.count > len(w.body) { return false }
		right = w.area.x+w.area.width
		if w.caret != {} {
			c := w.caret
			if c.y < 64 || c.x >= w.area.width || c.y >= w.area.height ||
			   c.width == 0 || c.height == 0 || c.width > w.area.width-c.x || c.height > w.area.height-c.y { return false }
		} else if w.header == 0 && w.count == 0 { return false }
		p := &bodies[i]
		p^ = {version=protocol.BULK_VERSION, slot=u32(i), area=w.area}
		p.damage.count = int(w.count)
		for r, j in w.body[:w.count] {
			p.damage.rects[j] = {u32(r[0]),u32(r[1]),u32(r[2]),u32(r[3])}
		}
		if w.count != 0 && !valid_output(p, d) { return false }
	}
	return right != 0
}

stage_batch :: proc "contextless" (pair: ^Scanout_Pair, s: ^Scanout, batch: ^protocol.Output_Batch,
                                   bodies: ^[protocol.GRID_WINDOWS]protocol.Bulk_Output,
                                   src: ^[protocol.GRID_WINDOWS][protocol.WINDOW_PIXELS]protocol.RGB) -> bool {
	for &w, i in batch.windows {
		if w.area == {} { continue }
		p := &bodies[i]
		if !stage_output(pair, s, p, src[i][:]) { return false }
		if w.header != 0 {
			p.damage.count, p.damage.rects[0] = 1, {0,0,w.area.width,64}
			if !stage_output(pair, s, p, src[i][:]) { return false }
		}
		if w.caret != {} {
			r := w.caret
			r.x += w.area.x
			r.y += w.area.y
			if !stage(pair, s, r) { return false }
			for y in r.y..<r.y+r.height {
				at := y*s.layout.stride+r.x
				for &px in s.pixels[at:][:r.width] { px = pixel(s.layout.format, {91,228,197}) }
			}
		}
	}
	return true
}

// Source and destination bounds were checked before accepting the loan.
// Convert directly into the hidden output, without another staging image.
stage_output :: proc "contextless" (pair: ^Scanout_Pair, s: ^Scanout, p: ^protocol.Bulk_Output, src: []protocol.RGB) -> bool {
	for r in p.damage.rects[:p.damage.count] {
		x, y := p.area.x+r.x, p.area.y+r.y
		if !stage(pair, s, {x,y,r.width,r.height}) { return false }
		for row in 0..<r.height {
			at := (r.y+row)*protocol.WINDOW_WIDTH+r.x
			to := (y+row)*s.layout.stride+x
			for color, j in src[at:][:r.width] {
				s.pixels[int(to)+j] = pixel(s.layout.format, color)
			}
		}
	}
	return true
}

Switch :: #type proc "contextless" (d: abi.Display_Layout, r: protocol.Rect, resource: u32) -> bool

commit :: proc "contextless" (pair: ^Scanout_Pair, s: ^Scanout, flip: Switch) -> bool {
	if pair.changed == {} { return false }
	// The hidden host resource needs the repaired pixels too. Carry only
	// this batch's damage forward or every update would stay full-screen.
	if !flip(s.layout, cover(pair.repair, pair.changed), pair.hidden) { return false }
	s.pixels, pair.front = pair.front, s.pixels
	pair.hidden = 3-pair.hidden
	pair.repair, pair.changed = pair.changed, {}
	return true
}

switch_gpu :: proc "contextless" (d: abi.Display_Layout, r: protocol.Rect, resource: u32) -> bool {
	if !transfer(r, d.stride, resource) { return false }
	if !command(SET_SCANOUT, {0,0,d.width,d.height,0,resource}) { return false }
	when abi.GPU_TIMING {
		if timing_enabled { return timed_flush(d, resource) }
	}
	return command(FLUSH, {0,0,d.width,d.height,resource,0})
}

// One in-service recovery for the entire boot. Keep the caller blocked
// and both images reserved. A successful device reset loses BOTH host
// images. Rebuild this one fully and force full repair on the next flip.
reset_attempted: bool

when #config(GPU_RECOVERY_TEST, false) {
	small_edits: int
	drop_switch: bool
}

publish :: proc "contextless" (pair: ^Scanout_Pair, s: ^Scanout) -> bool {
	if pair.changed == {} { return false }
	when #config(GPU_RECOVERY_TEST, false) {
		// First character, two successful alternating updates, then a
		// second lost switch after the single recovery has been spent.
		if pair.changed.height <= 28 && pair.changed.width < 100 {
			small_edits += 1
			drop_switch = small_edits == 1 || small_edits == 4
		}
	}
	if commit(pair, s, switch_gpu) { return true }
	if reset_attempted { return false }
	reset_attempted = true
	d, ok := start_gpu()
	if !ok || d != s.layout { return false }
	pair.changed = {0,0,d.width,d.height}
	return commit(pair, s, switch_gpu)
}
