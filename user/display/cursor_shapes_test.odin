#+build !freestanding
package display

import "core:slice"
import "core:testing"
import "os:abi"
import "os:protocol"
import "os:render"

@(test)
desktop_shapes_restore_current_pixels_on_both_backings :: proc(t: ^testing.T) {
	W, H, PITCH :: 41, 31, 43
	accept :: proc "contextless" (d: abi.Display_Layout, r: protocol.Rect, resource: u32) -> bool {
		return r.width > 0 && r.height > 0 && r.x+r.width <= d.width && r.y+r.height <= d.height
	}
	a, b, clean, old: [PITCH*H]u32
	for &pixel, i in clean {
		pixel = 0x112233 + u32(i)*0x305 if i%PITCH < W else 0xfeedface
		if i%PITCH >= W { a[i], b[i] = pixel, pixel }
	}
	s := Scanout{{W,H,PITCH,abi.BGRX},a[:]}
	pair := Scanout_Pair{front=b[:],hidden=1}
	testing.expect(t, stage(&pair,&s,{0,0,W,H}))
	copy(s.pixels,clean[:])
	testing.expect(t, commit(&pair,&s,accept))

	hide :: proc(t: ^testing.T, pair: ^Scanout_Pair, s: ^Scanout, clean: []u32) {
		testing.expect(t, stage_cursor(pair,s,{protocol.CURSOR_HIDE,{}}))
		overlay_cursor(pair,s)
		testing.expect(t, commit(pair,s,accept))
		testing.expect(t, slice.equal(pair.front,clean))
	}

	// Finish at the center to change shape without moving. Repaint under
	// the stationary cursor, move by one, then cross every edge and corner.
	Point :: [2]u32
	center := Point{20,14}
	path := []Point{center,center,{21,14},{0,14},{0,0},{20,0},{40,0},{40,14},
	                {40,30},{20,30},{0,30},center}
	shapes := []render.Cursor_Shape{
		render.system_arrow(), render.system_ibeam(), render.system_resize_horizontal(),
		render.system_resize_vertical(), render.system_resize_nw_se(), render.system_resize_ne_sw(),
	}
	ids := []u64{protocol.CURSOR_ARROW, protocol.CURSOR_TEXT, protocol.CURSOR_EW, protocol.CURSOR_NS,
	             protocol.CURSOR_NW_SE, protocol.CURSOR_NE_SW}
	for shape, k in shapes {
		if !testing.expect(t, shape.size[0] <= len(pair.under[0]) && shape.size[1] <= len(pair.under)) { return }
		for p, step in path {
			copy(old[:],pair.front)
			if step == 1 {
				testing.expect(t, stage(&pair,&s,{20,14,2,1}))
				for i in 14*PITCH+20..<14*PITCH+22 {
					clean[i] += 0x10001
					s.pixels[i] = clean[i]
				}
				testing.expect(t, stage_cursor(&pair,&s,{}))
			} else {
				batch := protocol.Output_Batch{version=protocol.OUTPUT_VERSION, cursor={ids[k],p}}
				bodies: [protocol.GRID_WINDOWS]protocol.Bulk_Output
				if !testing.expect(t,decode_batch(&batch,s.layout,&bodies) &&
				                     stage_batch(&pair,&s,&batch,&bodies,nil)) { return }
			}
			overlay_cursor(&pair,&s)
			if !testing.expect(t, slice.equal(old[:],pair.front)) { return }
			if !testing.expect(t, commit(&pair,&s,accept)) { return }

			r := pair.repair
			// Independent signed coordinates into the original, unclipped
			// mask. Check the entire frame including transparent holes and pitch.
			for px, i in pair.front {
				x, y := i%PITCH, i/PITCH
				u := x - int(p[0]) + int(shape.hotspot[0])
				v := y - int(p[1]) + int(shape.hotspot[1])
				want := clean[i]
				if x < W && u >= 0 && v >= 0 && u < int(shape.size[0]) && v < int(shape.size[1]) {
					switch shape.mask[v*int(shape.size[0])+u] {
					case '#': want = 0
					case '.': want = 0xffffff
					}
				}
				if px != old[i] {
					inside := u32(x) >= r.x && u32(x) < r.x+r.width && u32(y) >= r.y && u32(y) < r.y+r.height
					if !testing.expectf(t, inside, "damage %v missed (%d,%d) at %v", r,x,y,p) { return }
				}
				if !testing.expectf(t, px == want, "shape %d step %d at %v, pixel (%d,%d) got %x want %x",
				                    k,step,p,x,y,px,want) { return }
			}
			if (p == Point{W-1,H-1}) { hide(t,&pair,&s,clean[:]) }
		}
	}
	hide(t,&pair,&s,clean[:])
	hide(t,&pair,&s,clean[:])
}

@(test)
replacement_scene_drops_the_old_cursor_and_unpublished_motion :: proc(t: ^testing.T) {
	accept :: proc "contextless" (d: abi.Display_Layout, r: protocol.Rect, resource: u32) -> bool {
		return true
	}
	a, b: [32*24]u32
	s := Scanout{{32,24,32,abi.BGRX},a[:]}
	pair := Scanout_Pair{front=b[:],hidden=1}
	full := protocol.Rect{0,0,32,24}
	testing.expect(t, stage(&pair,&s,full))
	for &px in s.pixels { px = 17 }
	testing.expect(t, stage_cursor(&pair,&s,{protocol.CURSOR_ARROW,{1,1}}))
	overlay_cursor(&pair,&s)
	testing.expect(t, commit(&pair,&s,accept))
	testing.expect(t, pair.front[33] == 0)

	// The old owner left a partial batch. The next owner's opaque fill
	// must reset both the visible arrow and the staged text cursor.
	testing.expect(t, stage_cursor(&pair,&s,{protocol.CURSOR_TEXT,{16,12}}))
	testing.expect(t, stage(&pair,&s,full))
	for &px in s.pixels { px = 23 }
	overlay_cursor(&pair,&s)
	testing.expect(t, commit(&pair,&s,accept))
	testing.expect(t, pair.cursor.area == {})
	for px in pair.front { testing.expect_value(t,px,u32(23)) }
}
