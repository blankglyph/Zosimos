#+build !freestanding
package main

import "core:testing"
import "os:tiling"

@(test)
independent_columns_and_builtin_settings_use_the_same_snapshot :: proc(t: ^testing.T) {
	e := Example{layout="columns",work={5,8,100,50},windows=[]tiling.Window{{id=1},{id=2},{id=3}},gap=2}
	out: [3]tiling.Rect
	testing.expect(t, preview(e,out[:]) == .Ok && out[2] == {73,8,32,50})
	e.windows[0].minimum[0] = 40
	testing.expect(t, preview(e,out[:]) == .Size)
	e.layout, e.split, e.masters = "master-left",600,1
	testing.expect(t, preview(e,out[:]) == .Ok && out[0] == {5,8,59,50})
	e.layout = "unknown"
	testing.expect(t, preview(e,out[:]) == .Unknown_Layout)
}

@(test)
recursive_preview_requires_explicit_placement_and_preserves_input_order :: proc(t: ^testing.T) {
	e := Example{layout="recursive",root=1,work={0,0,100,80},windows=[]tiling.Window{{id=2},{id=3},{id=1}},
	             splits=[]Step{{1,2,"right",600},{2,3,"below",500}}}
	out: [3]tiling.Rect
	testing.expect(t, preview(e,out[:]) == .Ok && out == {{60,0,40,40},{60,40,40,40},{0,0,60,80}})
	before := out
	e.splits[1].direction = "down"
	testing.expect(t, preview(e,out[:]) == .Invalid_Input && out == before)
	e.splits = e.splits[:1]
	testing.expect(t, preview(e,out[:]) == .Unassigned && out == before)
}

@(test)
monocle_previews_one_unambiguous_selection :: proc(t: ^testing.T) {
	e := Example{layout="monocle",selected=2,work={5,8,100,50},windows=[]tiling.Window{{id=1},{id=2,maximum={80,0}}}}
	v, err := visible_example(e)
	out: [1]tiling.Rect
	testing.expect(t, err == .Ok && len(v.windows) == 1 && v.windows[0].id == 2 && len(e.windows) == 2)
	testing.expect(t, preview(v,out[:]) == .Ok && out[0] == {15,8,80,50})
	e.selected = 3
	_, err = visible_example(e)
	testing.expect(t, err == .Unassigned)
	e.selected, e.windows[0].id = 2,2
	_, err = visible_example(e)
	testing.expect(t, err == .Invalid_Input)
}
