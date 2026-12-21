package compositor

import "os:protocol"
import "os:render"

Surface :: render.Surface
compose_row :: render.compose_row

// Fixed-size window slots keep previously issued images stable. Bound
// both offsets before multiplication and keep each slice inside its image.
window_images :: proc "contextless" (storage: []protocol.RGB, slot, pixels: int) -> (front, staging: []protocol.RGB) {
	if pixels <= 0 || slot < 0 || slot >= len(storage)/pixels/2 { return nil, nil }
	at := slot*2*pixels
	return storage[at:at+pixels], storage[at+pixels:at+2*pixels]
}

paint :: proc "contextless" (s: ^Surface, r: protocol.Rect, colors: []protocol.RGB) -> bool {
	w, h := s.area.width, s.area.height
	if !fits(r, {w,h}) || u64(w)*u64(h) > u64(len(s.pixels)) ||
	   (len(colors) != 1 && u64(len(colors)) != u64(r.width)*u64(r.height)) { return false }
	// Never expose uninitialized storage on a partial first update.
	if !s.visible && (r.width != w || r.height != h) { return false }
	for y in 0..<int(r.height) {
		at := (int(r.y)+y)*int(w)+int(r.x)
		row := s.pixels[at:at+int(r.width)]
		if len(colors) == 1 {
			for &p in row { p = colors[0] }
		} else {
			copy(row, colors[y*len(row):][:len(row)])
		}
	}
	s.visible = true
	return true
}
