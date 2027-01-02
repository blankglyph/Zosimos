#+build !freestanding
package controls

import "core:testing"

@(test)
clipped_fill_matches_scalar_on_odd_widths_and_offsets :: proc(t: ^testing.T) {
	for w in 13..=53 {
		for start in -3..=5 {
			data, expected: [53*5+2]RGB
			for &p in data { p = {1,7,94} }
			expected = data
			for r in ([]Rect{{start,-2,w-7,6},{start+1,2,w+7,6},{w+1,0,16,4},{4,0,0,3}}) {
				fill({w,5,data[1:][:w*5]},r,ACCENT)
				for y in 0..<5 {
					for x in 0..<w {
						if x >= r.x && x < r.x+r.w && y >= r.y && y < r.y+r.h {
							expected[1+y*w+x] = ACCENT
						}
					}
				}
				testing.expect(t,data == expected)
			}
		}
	}
}
