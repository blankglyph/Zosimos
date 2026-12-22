#+build !freestanding
package tiling

import "core:testing"

@(private)
comparison :: proc(t: ^testing.T) -> (s: Split_State, out: [4]Rect) {
	w := [4]Window{{id=1},{id=2},{id=3},{id=4}}
	for e, i in ([]Split_Edit{
		{action=.Begin,window=1},
		{action=.Insert,target=1,window=2,share=600},
		{action=.Insert,target=2,window=3,axis=.Below,share=500},
		{action=.Insert,target=3,window=4,share=500},
	}) {
		testing.expect(t, plan_split(&s,{{5,3,1010,610},w[:i+1],10},e,out[:i+1]) == .Ok)
	}
	return
}

@(test)
split_nested_comparison_close_and_reorder :: proc(t: ^testing.T) {
	s, out := comparison(t)
	testing.expect(t, out == {{5,3,600,610},{615,3,400,300},{615,313,195,300},{820,313,195,300}})
	original := out
	// A temporary disappearance preserves the tree, a close consumes it.
	input := Input{{5,3,1010,610},[]Window{{id=3},{id=1},{id=2}},10}
	before := s
	testing.expect(t, plan_split(&s,input,{},out[:3]) == .Ok && s == before)
	testing.expect(t, out[0] == {615,313,400,300} && out[1] == original[0] && out[2] == original[1])
	input.windows = []Window{{id=1},{id=2},{id=3},{id=4}}
	testing.expect(t, plan_split(&s,input,{},out[:]) == .Ok && out == original)
	forget_split(&s,2)
	input.windows = []Window{{id=1},{id=3},{id=4}}
	testing.expect(t, plan_split(&s,input,{},out[:3]) == .Ok && !s.can_undo)
	testing.expect(t, out[0] == original[0] && out[1] == {615,3,195,610} && out[2] == {820,3,195,610})
	forget_split(&s,4)
	forget_split(&s,3)
	forget_split(&s,1)
	testing.expect(t, s == {})
}

@(test)
split_edits_and_undo_respect_lifetimes :: proc(t: ^testing.T) {
	s, out := comparison(t)
	input := Input{{5,3,1010,610},[]Window{{id=1},{id=2},{id=3},{id=4}},10}
	original := out
	testing.expect(t, plan_split(&s,input,{action=.Resize,target=4,levels=2,share=400},out[:]) == .Ok)
	testing.expect(t, out[0].width == 400 && out[1].width == 600)
	testing.expect(t, plan_split(&s,input,{action=.Undo},out[:]) == .Ok && out == original)
	testing.expect(t, plan_split(&s,input,{action=.Undo},out[:]) == .Invalid_Input)
	testing.expect(t, plan_split(&s,input,{action=.Swap,target=1,window=4},out[:]) == .Ok)
	testing.expect(t, out[0] == original[3] && out[3] == original[0])
	testing.expect(t, plan_split(&s,input,{action=.Undo},out[:]) == .Ok && out == original)
	testing.expect(t, plan_split(&s,input,{action=.Insert,target=1,window=4,axis=.Below,share=500},out[:]) == .Ok)
	testing.expect(t, out[0] == {5,3,600,300} && out[3] == {5,313,600,300} && out[1] == original[1])
	testing.expect(t, plan_split(&s,input,{action=.Undo},out[:]) == .Ok && out == original)
	forget_split(&s,4)
	input.windows[3].id = 44
	testing.expect(t, plan_split(&s,input,{},out[:]) == .Unassigned && out == original)
}

@(test)
split_suggests_only_local_fits_and_never_implicitly_changes_axis :: proc(t: ^testing.T) {
	s, out := comparison(t)
	forget_split(&s,4)
	input := Input{{5,3,1010,610},[]Window{{id=1},{id=2},{id=3,minimum={200,90}},{id=4,minimum={210,90}}},10}
	old, previous := s,out
	edit := Split_Edit{action=.Insert,target=3,window=4,share=500}
	// Widening the right column would work, but would disturb the editor.
	testing.expect(t, plan_split(&s,input,edit,out[:]) == .No_Fit && out == previous && s == old)
	axis, err := suggest_split(&s,input,3,4)
	testing.expect(t, err == .Ok && axis == .Below && s == old)
	input.windows[3].minimum[1] = 250
	_, err = suggest_split(&s,input,3,4)
	testing.expect(t, err == .No_Fit && s == old)
	input.windows[3].minimum[1] = 90
	edit.axis = axis
	testing.expect(t, plan_split(&s,input,edit,out[:]) == .Ok && out[3] == {615,468,400,145})
	testing.expect(t, !split_member(&s,4,true) && split_member(&s,4))
	testing.expect(t, plan_split(&s,input,{action=.Undo},out[:]) == .Unassigned)
	input.windows = input.windows[:3]
	testing.expect(t, plan_split(&s,input,{action=.Undo},out[:3]) == .Ok && s == old)
}

@(test)
split_deep_tree_bounds_and_repeated_local_collapse :: proc(t: ^testing.T) {
	s: Split_State
	w: [LIMIT]Window
	out: [LIMIT]Rect
	for &window, i in w {
		window.id = u64(i+1)
		edit := Split_Edit{action=.Insert,target=u64(i),window=window.id,share=500}
		if i == 0 { edit.action = .Begin }
		testing.expect(t, plan_split(&s,{{0,0,131071,3},w[:i+1],1},edit,out[:i+1]) == .Ok)
	}
	input := Input{{0,0,131071,3},w[:],1}
	for invalid in ([]Split_Edit{
		{action=.Insert,target=1,window=1,share=500},{action=.Resize,target=1,levels=1,share=500},
		{action=.Swap,target=1,window=17},{action=.Resize,target=1,share=1000},
	}) {
		before, original := s,out
		testing.expect(t, plan_split(&s,input,invalid,out[:]) == .Invalid_Input && s == before && out == original)
	}
	for i in 0..<LIMIT {
		forget_split(&s,w[i].id)
		input.windows = w[i+1:]
		testing.expect(t, plan_split(&s,input,{},out[:len(input.windows)]) == .Ok)
	}
	testing.expect(t, s == {})
}

@(test)
split_limits_clamp_without_forgetting_the_preference :: proc(t: ^testing.T) {
	s, out := comparison(t)
	input := Input{{5,3,1010,610},[]Window{{id=1,minimum={700,0}},{id=2},{id=3},{id=4,maximum={50,60}}},10}
	original := out
	testing.expect(t, plan_split(&s,input,{},out[:]) == .Ok && out[0].width == 700 && out[3] == {870,313,50,60})
	input.windows[0].minimum = {}
	input.windows[3].maximum = {}
	testing.expect(t, plan_split(&s,input,{},out[:]) == .Ok && out == original)
	input.windows[1].minimum[0] = max(u32)
	testing.expect(t, plan_split(&s,input,{},out[:]) == .No_Fit && out == original)
}

@(test)
keyboard_divider_skips_collapsed_branches :: proc(t: ^testing.T) {
	s, _ := comparison(t)
	input := Input{windows=[]Window{{id=1},{id=3}}}
	edit, ok := visible_divider(&s,input,3)
	testing.expect(t,ok && edit.levels == 2 && edit.axis == .Right && edit.share == 600)
	input.windows = []Window{{id=2},{id=3}}
	edit, ok = visible_divider(&s,input,3)
	testing.expect(t,ok && edit.levels == 1 && edit.axis == .Below && edit.share == 500)
	input.windows = input.windows[:1]
	_, ok = visible_divider(&s,input,2)
	testing.expect(t,!ok)
}
