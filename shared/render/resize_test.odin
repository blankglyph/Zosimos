#+build !freestanding
package render

import "core:testing"
import "os:protocol"

@(test)
resize_feedback_preserves_exposed_neighbors_and_marks_new_space :: proc(t: ^testing.T) {
	src := [6]protocol.RGB{{1,0,0},{2,0,0},{3,0,0},{4,0,0},{5,0,0},{6,0,0}}
	m := Resize_Mark{frame={2,1,14,7},content={3,3,12,4},retained={{4,3,2,2},0,0,4}}
	layers := []Bound_Layer{{{m.retained.area,src[:],true},4}}
	dst: [18*10]protocol.RGB
	background := protocol.RGB{1,2,3}
	for &pixel in dst { pixel = background }
	testing.expect(t, draw_resize_mark(m,layers,{18,10},dst[:]))
	for p, i in dst {
		x, y := i%18, i/18
		if x < 2 || x >= 16 || y < 1 || y >= 8 {
			testing.expect(t, p == background)
		} else if x >= 4 && x < 6 && y >= 3 && y < 5 {
			testing.expect(t, p == src[(y-3)*4+x-4])
		} else {
			testing.expect(t, p != background && p[2] != 0)
		}
	}
	testing.expect(t, dst[3*18+7] != dst[3*18+9])
}

@(test)
invalid_resize_marks_cannot_partially_paint :: proc(t: ^testing.T) {
	src: [6]protocol.RGB
	dst: [12*8]protocol.RGB
	m := Resize_Mark{frame={1,1,8,6},content={2,3,6,3},retained={{2,3,2,2},0,0,4}}
	layer := Bound_Layer{{m.retained.area,src[:],true},4}
	for bad in ([]Bound_Layer{
		{{m.retained.area,src[:5],true},4}, {{m.retained.area,dst[:6],true},4},
		{{m.retained.area,src[:],false},4}, {{m.retained.area,src[:],true},1},
		{{{2,2,2,2},src[:],true},4},
	}) {
		testing.expect(t, !draw_resize_mark(m,[]Bound_Layer{bad},{12,8},dst[:]))
	}
	testing.expect(t, !draw_resize_mark(m,nil,{12,8},dst[:]))
	testing.expect(t, !draw_resize_mark(m,[]Bound_Layer{layer},{12,8},dst[:95]))
	for r in ([]protocol.Rect{{max(u32),0,1,1},{1,1,3,3},{0,0,13,5},{0,0,3,0}}) {
		m.frame = r
		testing.expect(t, !draw_resize_mark(m,[]Bound_Layer{layer},{12,8},dst[:]))
	}
	testing.expect(t, dst == {})
}
