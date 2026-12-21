#+build !freestanding
package compositor

import "core:testing"
import "os:protocol"

@(test)
publish_only_a_complete_current_layout :: proc(t: ^testing.T) {
	layout: Layout
	extent := protocol.Extent{800,600}
	windows := []Placement{
		{7,1,5,{100,100,300,200}},
		{2,2,5,{150,250,250,100}},
	}
	testing.expect(t, !commit_layout(&layout, 0, 1, extent, windows))
	testing.expect(t, next_generation(&layout))
	testing.expect(t, commit_layout(&layout, 1, 4, extent, windows))
	saved := layout
	testing.expect(t, !commit_layout(&layout, 1, 4, extent, nil))
	testing.expect(t, !commit_layout(&layout, 1, 3, extent, nil))
	testing.expect(t, !commit_layout(&layout, 2, 5, extent, nil))
	too_many: [len(layout.windows)+1]Placement
	for &w, i in too_many { w = Placement{u64(i+1),1,0,{0,0,1,1}} }
	testing.expect(t, !commit_layout(&layout, 1, 5, extent, too_many[:]))
	for bad in ([]Placement{
		{7,2,0,{0,0,1,1}}, {0,1,0,{0,0,1,1}}, {1,0,0,{0,0,1,1}},
		{1,1,0,{799,0,2,1}}, {1,1,0,{1,1,max(u32),1}}, {1,1,0,{0,0,1,0}},
	}) {
		windows[1] = bad
		testing.expect(t, !commit_layout(&layout, 1, 5, extent, windows))
	}
	testing.expect(t, layout == saved)
	testing.expect(t, next_generation(&layout))
	testing.expect(t, !commit_layout(&layout, 1, max(u64), extent, nil))
	testing.expect(t, layout.count == 2 && layout.windows == saved.windows)
	testing.expect(t, commit_layout(&layout, 2, 1, extent, nil))
	testing.expect(t, layout.count == 0 && layout.windows == {})
	layout.generation = max(u64)
	testing.expect(t, !next_generation(&layout) && layout.generation == max(u64))
}

@(test)
recover_on_a_smaller_output_or_wait :: proc(t: ^testing.T) {
	w := Placement{8,2,3,{1400,900,400,160}}
	same, ok := restore_placement(w, {1920,1080})
	testing.expect(t, ok && same == w)
	_, available := restore_placement(w, {0,0})
	testing.expect(t, !available)
	moved, valid := restore_placement(w, {320,240})
	testing.expect(t, valid && moved == Placement{8,2,3,{0,80,320,160}})
	testing.expect(t, w.area == {1400,900,400,160})
}

@(test)
reject_partial_first_frame_and_invalid_damage :: proc(t: ^testing.T) {
	pixels: [4]protocol.RGB
	s := Surface{{80,60,2,2}, pixels[:], false}
	fill := []protocol.RGB{{1,2,3}}
	testing.expect(t, !paint(&s, {0,0,1,2}, fill))
	testing.expect(t, !paint(&s, {0,0,2,2}, nil))
	testing.expect(t, !s.visible && pixels == {})
	testing.expect(t, paint(&s, {0,0,2,2}, fill))
	saved := pixels
	testing.expect(t, !paint(&s, {1,1,max(u32),1}, fill))
	testing.expect(t, !paint(&s, {0,0,2,2}, []protocol.RGB{{},{}}))
	s.pixels = pixels[:3]
	testing.expect(t, !paint(&s, {1,1,1,1}, []protocol.RGB{{}}))
	testing.expect(t, pixels == saved)
}

@(test)
compose_visible_spans_in_saved_order :: proc(t: ^testing.T) {
	back, front: [4]protocol.RGB
	layers := []Surface{{{1,1,2,2},back[:],false}, {{2,2,2,2},front[:],false}}
	row: [5]protocol.RGB
	a, b := protocol.RGB{1,2,3}, protocol.RGB{4,5,6}
	testing.expect(t, paint(&layers[1], {0,0,2,2}, []protocol.RGB{b}))
	compose_row(layers, 0, 2, row[:], {})
	testing.expect(t, row == {{},{},b,b,{}})
	testing.expect(t, paint(&layers[0], {0,0,2,2}, []protocol.RGB{b,b,a,a}))
	compose_row(layers, 0, 2, row[:], {})
	testing.expect(t, row == {{},a,b,b,{}})
	compose_row(layers, 2, 1, row[:2], a)
	testing.expect(t, row[0] == b && row[1] == a)
}
