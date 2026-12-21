package render

import "os:protocol"

// Internal, single-output coordinates. Retain the fractional point between
// reports. Only the resulting pixel is used for the sprite and hit testing.
CURSOR_UNIT :: 1 << 20
Cursor_Point :: [2]i64
Cursor_Map :: struct {
	last: Cursor_Point,
	percent: i64,
}

// Compute the position of the last pixel center once per output change.
// Bound both products below, including a full 16-bit absolute input range.
cursor_map :: proc "contextless" (extent: protocol.Extent, percent: u16) -> (Cursor_Map, bool) {
	if percent == 0 || percent > 800 { return {}, false }
	m := Cursor_Map{percent=i64(percent)}
	for n, i in extent {
		if n == 0 || n > u32(max(u16)) { return {}, false }
		m.last[i] = (i64(n-1)*CURSOR_UNIT*100 + m.percent/2)/m.percent
	}
	return m, true
}

// Only for absolute reports with both axes known. Reject invalid samples
// instead of turning an out-of-range input into an edge press.
absolute_point :: proc "contextless" (m: Cursor_Map, sample: [2]i64, maximum: u16) -> (Cursor_Point, bool) {
	limit := i64(maximum)
	if limit == 0 || m.percent == 0 { return {}, false }
	p: Cursor_Point
	for value, i in sample {
		if value < 0 || value > limit { return {}, false }
		p[i] = (value*m.last[i] + limit/2)/limit
	}
	return p, true
}

// Clamp the stored desktop point too, so reversing at an edge takes effect
// immediately. Captured deltas never pass through this function.
cursor_pixel :: proc "contextless" (m: Cursor_Map, point: ^Cursor_Point) -> ([2]u32, bool) {
	if m.percent == 0 { return {}, false }
	pixel: [2]u32
	for &v, i in point^ {
		v = clamp(v, 0, m.last[i])
		if m.percent == 100 {
			pixel[i] = u32((v + CURSOR_UNIT/2) / CURSOR_UNIT)
		} else {
			pixel[i] = u32((v*m.percent + 50*CURSOR_UNIT) / (100*CURSOR_UNIT))
		}
	}
	return pixel, true
}
