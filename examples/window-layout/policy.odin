package main

import "os:tiling"

// An independent layout. Use vertical strips, with rounding pixels
// distributed across the width. The host checks all size constraints.
columns :: proc(input: tiling.Input, out: []tiling.Rect) -> tiling.Error {
	n := len(input.windows)
	if n != len(out) { return .Wrong_Count }
	if n == 0 { return .Ok }
	work, gap := input.work, int(input.gap)
	space := int(work.width)-gap*(n-1)
	if space < n { return .No_Fit }
	for &rect, i in out {
		left, right := space*i/n, space*(i+1)/n
		rect = {work.x+u32(left+gap*i),work.y,u32(right-left),work.height}
	}
	return .Ok
}
