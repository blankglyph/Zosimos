package render

import "os:protocol"

// Private CPU diagnostic, separate from the worker message. A zero
// retained layer requests an outline over the current complete scene.
// Otherwise recompose the lower windows first, omitting the old frame.
Resize_Mark :: struct {
	frame, content: protocol.Rect,
	retained: Layer,
	released: bool,
}

// The caller supplies a layer from bind_layers for the exact retained
// grant. Validate the complete mark before touching the output. Draw
// trusted overlays and the pointer above this pass.
draw_resize_mark :: proc "contextless" (m: Resize_Mark, bound: []Bound_Layer,
                                       extent: protocol.Extent, dst: []protocol.RGB) -> bool {
	within :: proc "contextless" (outer, r: protocol.Rect) -> bool {
		return r.width > 0 && r.height > 0 && r.x >= outer.x && r.y >= outer.y &&
		       r.width <= outer.width && r.height <= outer.height &&
		       r.x-outer.x <= outer.width-r.width && r.y-outer.y <= outer.height-r.height
	}
	f, c := m.frame, m.content
	if !within({0,0,extent[0],extent[1]},f) || !within(f,c) ||
	   u64(extent[0])*u64(extent[1]) > u64(len(dst)) { return false }
	clipped := m.retained != {}
	if clipped {
		r := m.retained.area
		if len(bound) != 1 || !within(c,r) { return false }
		stride, span := layer_span(m.retained)
		if !bound[0].visible || bound[0].area != r || bound[0].stride != stride ||
		   stride < r.width || u64(len(bound[0].pixels)) != span || overlap(bound[0].pixels,dst) { return false }
	} else if len(bound) != 0 { return false }

	// Diagnostic colors. The dashed border becomes solid while awaiting
	// the released size. Only uncovered pixels need the provisional fill.
	bright := protocol.RGB{255,222,100}
	dark := protocol.RGB{38,42,52}
	for y in f.y..<f.y+f.height {
		row := dst[int(y)*int(extent[0])+int(f.x):][:f.width]
		if clipped {
			r := m.retained.area
			left, right := 0, 0
			if y >= r.y && y-r.y < r.height {
				left, right = int(r.x-f.x),int(r.x-f.x+r.width)
				at := int(y-r.y)*int(bound[0].stride)
				copy(row[left:right],bound[0].pixels[at:][:r.width])
			}
			for x := 0; x < len(row); {
				if x == left && right > left { x = right; continue }
				row[x] = dark
				if y >= c.y && y-c.y < c.height && f.x+u32(x) >= c.x &&
				   f.x+u32(x)-c.x < c.width && (x+int(y))%8 < 2 { row[x] = {68,74,88} }
				x += 1
			}
		}
		// An outline updates only the perimeter, regardless of its area.
		if y == f.y || y-f.y == f.height-1 {
			for &pixel, x in row { pixel = bright if m.released || x%8 < 4 else dark }
		} else {
			color := bright if m.released || (y-f.y)%8 < 4 else dark
			row[0], row[len(row)-1] = color, color
		}
	}
	return true
}
