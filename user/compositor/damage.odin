package compositor

import "os:protocol"

// Surface-local rectangles come only from successful paints. Keep
// disjoint changes separate (e.g. the title and caret). A fragmented
// frame can always fall back to the whole surface.
Damage :: protocol.Regions

record_damage :: proc "contextless" (d: ^Damage, area, r: protocol.Rect) {
	for &old in d.rects[:d.count] {
		if old.x <= r.x && old.y <= r.y && old.x+old.width >= r.x+r.width && old.y+old.height >= r.y+r.height {
			return
		}
		if old.x == r.x && old.width == r.width && old.y+old.height == r.y {
			old.height += r.height
			return
		}
		if old.y == r.y && old.height == r.height && old.x+old.width == r.x {
			old.width += r.width
			return
		}
	}
	if d.count == len(d.rects) {
		d.rects[0] = {0,0,area.width,area.height}
		d.count = 1
		return
	}
	d.rects[d.count] = r
	d.count += 1
}

// After a swap, the old front differs only where the last writer painted.
// After cancellation, the same list covers all unpublished changes.
repair_staging :: proc "contextless" (frame: ^Copy_Frame, front: ^Surface) {
	dst := &frame.pending
	if !dst.visible {
		copy(dst.pixels, front.pixels)
		dst.visible = true
		return
	}
	for r in frame.damage.rects[:frame.damage.count] {
		for y in r.y..<r.y+r.height {
			at := int(y)*int(front.area.width)+int(r.x)
			copy(dst.pixels[at:][:r.width], front.pixels[at:][:r.width])
		}
	}
}

Tile_Sink :: #type proc "contextless" (screen: int, area: protocol.Rect, pixels: []protocol.RGB)

// Pack short spans into a single display request. Include every visible
// layer, even when only the bottom surface changed.
compose_region :: proc "contextless" (screen: int, surfaces: []Surface, area: protocol.Rect,
                                      background: protocol.RGB, emit: Tile_Sink, bottom_up := false) {
	buf: [protocol.MAX_PIXELS]protocol.RGB
	rows := max(u32(1), u32(len(buf))/area.width)
	for offset := u32(0); offset < area.height; offset += rows {
		h := min(rows, area.height-offset)
		y := area.height-offset-h if bottom_up else offset
		for x := u32(0); x < area.width; x += protocol.MAX_PIXELS {
			w := min(area.width-x, u32(len(buf)))
			for i in 0..<h {
				compose_row(surfaces, area.x+x, area.y+y+i, buf[i*w:][:w], background)
			}
			emit(screen, {area.x+x,area.y+y,w,h}, buf[:w*h])
		}
	}
}

compose_damage :: proc "contextless" (screen: int, surfaces: []Surface, slot: int, d: ^Damage,
                                      background: protocol.RGB, emit: Tile_Sink, activating := false) {
	origin := surfaces[slot].area
	// The trusted grid paints the top accent first. Submit it last
	// during activation, even when damage collapsed to a full frame.
	for i in 0..<d.count {
		r := d.rects[d.count-1-i if activating else i]
		r.x += origin.x
		r.y += origin.y
		compose_region(screen, surfaces, r, background, emit, activating)
	}
}

// The grid layout forbids overlap. Its published body is opaque, so
// coalesce adjacent columns of one color into a single display fill.
// Keep top-to-bottom order and pack all other pixels into bounded tiles.
compose_grid_body :: proc "contextless" (screen: int, s: ^Surface, damage: protocol.Rect,
                                         background: protocol.RGB, emit: Tile_Sink) {
	body, visible := grid_content(damage)
	if !visible { return }
	if !s.visible {
		body.x += s.area.x
		body.y += s.area.y
		emit(screen, body, []protocol.RGB{background})
		return
	}
	tile: [protocol.MAX_PIXELS]protocol.RGB
	stride := int(s.area.width)
	right, bottom := int(body.x+body.width), int(body.y+body.height)
	// Preserve a full-width tile for small edits. On wide regions a
	// short band can cover blank lines and margins without splitting
	// every scanline at the payload boundary.
	rows := len(tile)/int(body.width)
	if rows == 0 { rows = 7 } // Four bands per 28-pixel bitmap row.
	for y := int(body.y); y < bottom; y += rows {
		h := min(rows, bottom-y)
		for x := int(body.x); x < right; {
			at := y*stride+x
			color := s.pixels[at]
			w := 0
			columns: for x+w < right {
				for row in 0..<h {
					if s.pixels[at+row*stride+w] != color { break columns }
				}
				w += 1
			}
			n := 1
			if w >= len(tile)/h || x+w == right {
				tile[0] = color
			} else {
				w = min(right-x, len(tile)/h)
				n = w*h
				for row in 0..<h {
					copy(tile[row*w:][:w], s.pixels[at+row*stride:][:w])
				}
			}
			emit(screen, {s.area.x+u32(x), s.area.y+u32(y), u32(w), u32(h)}, tile[:n])
			x += w
		}
	}
}
