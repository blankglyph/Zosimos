package display

import "os:abi"
import "os:protocol"
import "os:render"

// The service writes only screen.pixels. The other image stays read-only
// until the switch and flush have both completed.
Scanout_Pair :: struct {
	front: []u32,
	hidden: u32,
	repair, changed: protocol.Rect,
	back_ready: bool,
	cursor: render.Cursor_Sprite,
	under: [16][12]u32,
}

cover :: proc "contextless" (a, b: protocol.Rect) -> protocol.Rect {
	if a == {} { return b }
	if b == {} { return a }
	x, y := min(a.x, b.x), min(a.y, b.y)
	return {x, y, max(a.x+a.width,b.x+b.width)-x, max(a.y+a.height,b.y+b.height)-y}
}

// Once the switch and flush have succeeded, the previous front is
// writable. Pay for a large partial repair after replying instead of on
// the next small edit. No device access here. The hidden host resource
// still needs the entire repair on its next transfer. Do not speculate on
// full replacements or small writes, where overlap is often cheaper.
prepare_back :: proc "contextless" (pair: ^Scanout_Pair, s: ^Scanout) {
	d, r := s.layout, pair.repair
	if pair.changed != {} || pair.back_ready || r.width*r.height < 256*256 ||
	   (r.width == d.width && r.height == d.height) { return }
	for y in r.y..<r.y+r.height {
		at := y*d.stride+r.x
		copy(s.pixels[at:][:r.width],pair.front[at:][:r.width])
	}
	pair.back_ready = true
}

// Called only for validated tiles. On the first partial write bring the
// older backing up to date once. A replacement scene starts with a full
// fill, superseding even an abandoned, partially written batch.
stage :: proc "contextless" (pair: ^Scanout_Pair, s: ^Scanout, r: protocol.Rect, opaque := true) -> bool {
	d := s.layout
	if opaque && r == (protocol.Rect{0,0,d.width,d.height}) {
		pair.cursor = {}
		pair.changed = r
		return true
	}
	if pair.changed == {} {
		old := pair.repair
		if old == {} { return false }
		if pair.back_ready { old = {} }
		// Only repair stale pixels that the first write will leave
		// untouched. The host transfer still includes the whole repair.
		right := old.x+old.width
		left_edge, right_edge := max(old.x,r.x), min(right,r.x+r.width)
		for y in old.y..<old.y+old.height {
			row := y*d.stride
			if !opaque || y < r.y || y >= r.y+r.height || left_edge >= right_edge {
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
		// The repaired copy still includes the last visible cursor.
		// Restore its whole clean rectangle before any new drawing.
		c := pair.cursor.area
		for y in 0..<c.height {
			at := (c.y+y)*d.stride+c.x
			copy(s.pixels[at:][:c.width], pair.under[y][:c.width])
		}
		pair.changed = c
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
	for r in p.damage.rects[:p.damage.count] { if r.y < protocol.TITLE_HEIGHT { return false } }
	return true
}

// Validate both descriptions before mapping the source or changing even
// the hidden image. Header and caret are separate from body damage.
decode_batch :: proc "contextless" (batch: ^protocol.Output_Batch, d: abi.Display_Layout,
                                    bodies: ^[protocol.GRID_WINDOWS]protocol.Bulk_Output) -> bool {
	if batch.version != protocol.OUTPUT_VERSION { return false }
	c := batch.cursor
	switch c.shape {
	case 0, protocol.CURSOR_HIDE:
		if c.pixel != {} { return false }
	case protocol.CURSOR_ARROW, protocol.CURSOR_TEXT, protocol.CURSOR_EW, protocol.CURSOR_NS,
	     protocol.CURSOR_NW_SE, protocol.CURSOR_NE_SW:
		if c.pixel[0] >= d.width || c.pixel[1] >= d.height { return false }
	case: return false
	}
	right: u32
	for &w, i in batch.windows {
		if w == {} { continue }
		if !valid_window(w.area, d) || w.area.x < right || w.header > 1 || w.count > len(w.body) { return false }
		right = w.area.x+w.area.width
		if w.caret != {} {
			c := w.caret
			if c.y < protocol.TITLE_HEIGHT || c.x >= w.area.width || c.y >= w.area.height ||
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
	return right != 0 || c.shape != 0
}

stage_cursor :: proc "contextless" (pair: ^Scanout_Pair, s: ^Scanout, update: protocol.Cursor_Update) -> bool {
	if update.shape == 0 { return true }
	next: render.Cursor_Sprite
	shape: render.Cursor_Shape
	switch update.shape {
	case protocol.CURSOR_HIDE: if update.pixel != {} { return false }
	case protocol.CURSOR_ARROW: shape = render.system_arrow()
	case protocol.CURSOR_TEXT: shape = render.system_ibeam()
	case protocol.CURSOR_EW: shape = render.system_resize_horizontal()
	case protocol.CURSOR_NS: shape = render.system_resize_vertical()
	case protocol.CURSOR_NW_SE: shape = render.system_resize_nw_se()
	case protocol.CURSOR_NE_SW: shape = render.system_resize_ne_sw()
	case: return false
	}
	if update.shape != protocol.CURSOR_HIDE {
		ok: bool
		next, ok = render.place_cursor({s.layout.width,s.layout.height}, update.pixel, shape)
		if !ok || next.area.width > len(pair.under[0]) || next.area.height > len(pair.under) { return false }
	}
	// A hide following a replacement scene is idempotent. Still complete
	// the requested switch, even when there is no old sprite to remove.
	r := next.area
	if r == {} { r = {0,0,1,1} }
	if !stage(pair, s, r, false) { return false }
	pair.cursor = next
	return true
}

// Stage and stage_cursor already included the old and new rectangles
// where needed. Do not enlarge damage here for an unchanged overlay.
// Called once per publication, after caret and header updates. A retry
// after GPU reset transfers the exact same finished image.
overlay_cursor :: proc "contextless" (pair: ^Scanout_Pair, s: ^Scanout) {
	sprite := pair.cursor
	c := sprite.area
	for y in 0..<c.height {
		at := (c.y+y)*s.layout.stride+c.x
		row := s.pixels[at:][:c.width]
		copy(pair.under[y][:], row)
		for &px, x in row {
			switch sprite.mask[int(y)*sprite.stride+x] {
			case '#': px = 0
			case '.': px = 0xffffff
			}
		}
	}
}

stage_batch :: proc "contextless" (pair: ^Scanout_Pair, s: ^Scanout, batch: ^protocol.Output_Batch,
                                   bodies: ^[protocol.GRID_WINDOWS]protocol.Bulk_Output,
                                   src: ^[protocol.GRID_WINDOWS][protocol.WINDOW_PIXELS]protocol.RGB) -> bool {
	for &w, i in batch.windows {
		if w.area == {} { continue }
		p := &bodies[i]
		if !stage_output(pair, s, p, src[i][:]) { return false }
		if w.header != 0 {
			p.damage.count, p.damage.rects[0] = 1, {0,0,w.area.width,protocol.TITLE_HEIGHT}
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
	return stage_cursor(pair, s, batch.cursor)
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

Upload :: #type proc "contextless" (r: protocol.Rect, stride, resource: u32) -> bool

commit :: proc "contextless" (pair: ^Scanout_Pair, s: ^Scanout, flip: Switch, upload: Upload = nil) -> bool {
	if pair.changed == {} { return false }
	// The hidden host resource needs the repaired pixels too. Carry only
	// this batch's damage forward or every update would stay full-screen.
	old, new := pair.repair, pair.changed
	all := cover(old,new)
	// A small edit and a distant pointer can enclose most of the
	// screen. Spend at most one extra fence, only for a large saving.
	// Both rectangles come from the same finished hidden backing.
	if upload != nil && all.width*all.height > old.width*old.height + new.width*new.height + 256*256 {
		if !upload(old,s.layout.stride,pair.hidden) { return false }
		all = new
	}
	if !flip(s.layout, all, pair.hidden) { return false }
	s.pixels, pair.front = pair.front, s.pixels
	pair.hidden = 3-pair.hidden
	pair.repair, pair.changed = pair.changed, {}
	pair.back_ready = false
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
	overlay_cursor(pair, s)
	when #config(GPU_RECOVERY_TEST, false) {
		// First character, two successful alternating updates, then a
		// second lost switch after the single recovery has been spent.
		if pair.changed.height <= 28 && pair.changed.width < 100 {
			small_edits += 1
			drop_switch = small_edits == 1 || small_edits == 4
		}
	}
	when abi.OFFLINE_KIT {
		if commit(pair, s, switch_gpu, transfer) { return true }
	} else {
		if commit(pair, s, switch_gpu) { return true }
	}
	if reset_attempted { return false }
	reset_attempted = true
	d, ok := start_gpu()
	if !ok || d != s.layout { return false }
	pair.changed = {0,0,d.width,d.height}
	return commit(pair, s, switch_gpu)
}
