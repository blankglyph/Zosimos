#+build !freestanding
package tiling

import "core:testing"

@(test)
six_layouts_cover_odd_work_areas_without_overlap :: proc(t: ^testing.T) {
	windows: [LIMIT]Window
	for &w, i in windows { w.id = u64(i+1) }
	for n in 0..=LIMIT {
		for layout in MASTER_LEFT..=GRID_COLUMNS {
			for masters in ([]u16{1,2,5}) {
				input := Input{{13,37,1333,771},windows[:n],0}
				opts := Settings{u32(layout),603,masters,0}
				scratch, again: [LIMIT]Rect
				out := scratch[:n]
				testing.expect(t, builtin(input,opts,out) == .Ok)
				testing.expect(t, validate(input,out) == .Ok)
				testing.expect(t, builtin(input,opts,again[:n]) == .Ok && scratch == again)
				area: u64
				for r in out { area += u64(r.width)*u64(r.height) }
				testing.expect(t, area == (1333*771 if n > 0 else 0))
			}
		}
	}
}

@(test)
master_orientation_count_and_gaps_are_explicit :: proc(t: ^testing.T) {
	input := Input{{10,20,102,82},[]Window{{id=1},{id=2},{id=3},{id=4}},2}
	out: [4]Rect
	for layout in MASTER_LEFT..=MASTER_BOTTOM {
		opts := Settings{u32(layout),600,2,2}
		testing.expect(t, builtin(input,opts,out[:]) == .Ok)
		switch layout {
		case MASTER_LEFT:   testing.expect(t, out[0] == {10,20,60,40} && out[2] == {72,20,40,40})
		case MASTER_RIGHT:  testing.expect(t, out[0] == {52,20,60,40} && out[2] == {10,20,40,40})
		case MASTER_TOP:    testing.expect(t, out[0] == {10,20,50,48} && out[2] == {10,70,50,32})
		case MASTER_BOTTOM: testing.expect(t, out[0] == {10,54,50,48} && out[2] == {10,20,50,32})
		}
	}
}

@(test)
grid_shares_the_incomplete_band :: proc(t: ^testing.T) {
	input := Input{{0,0,100,80},[]Window{{id=1},{id=2},{id=3}},0}
	out: [3]Rect
	testing.expect(t, builtin(input,{layout=GRID_ROWS},out[:]) == .Ok)
	testing.expect(t, out == {{0,0,50,40},{50,0,50,40},{0,40,100,40}})
	testing.expect(t, builtin(input,{layout=GRID_COLUMNS},out[:]) == .Ok)
	testing.expect(t, out == {{0,0,50,40},{0,40,50,40},{50,0,50,80}})
}

@(test)
limits_redistribute_space_without_changing_the_preference :: proc(t: ^testing.T) {
	input := Input{{0,0,100,90},[]Window{
		{id=1,maximum={40,0}}, {id=2,minimum={0,47}}, {id=3,maximum={0,12}}, {id=4},
	},0}
	out: [4]Rect
	opts := Settings{MASTER_LEFT,750,1,0}
	testing.expect(t, builtin(input,opts,out[:]) == .Ok)
	testing.expect(t, out == {{0,0,40,90},{40,0,60,47},{40,47,60,12},{40,59,60,31}})
	input.windows[0].maximum = {}
	input.windows[2].minimum[0] = 35
	testing.expect(t, builtin(input,opts,out[:]) == .Ok && out[0].width == 65)
	input.windows[2].minimum = {}
	testing.expect(t, builtin(input,opts,out[:]) == .Ok && out[0].width == 75)
}

@(test)
refused_stack_preserves_previous_layout_and_grid_can_fit :: proc(t: ^testing.T) {
	input := Input{{0,0,1920,1080},[]Window{{id=1},{id=2},{id=3},{id=4}},0}
	for &w in input.windows { w.minimum = {400,392} }
	out: [4]Rect
	out[0] = {1,2,3,4}
	before := out
	testing.expect(t, builtin(input,defaults(),out[:]) == .No_Fit && out == before)
	testing.expect(t, builtin(input,{layout=GRID_ROWS},out[:]) == .Ok && out[3] == {960,540,960,540})
}

@(test)
policy_output_is_checked_independently_of_the_algorithm :: proc(t: ^testing.T) {
	input := Input{{10,20,99,80},[]Window{{id=1},{id=2,minimum={12,10},maximum={50,0}}},4}
	out := []Rect{{10,20,40,45},{55,20,50,60}}
	testing.expect(t, validate(input,out) == .Ok)
	testing.expect(t, validate(input,out[:1]) == .Wrong_Count)
	out[1].x = 49
	testing.expect(t, validate(input,out) == .Overlap)
	out[1].x = 53
	testing.expect(t, validate(input,out) == .Gap)
	err, slot, other := inspect(input,out)
	testing.expect(t, err == .Gap && slot == 1 && other == 0)
	out[1].width = 51
	testing.expect(t, validate(input,out) == .Size)
	err, slot, other = inspect(input,out)
	testing.expect(t, err == .Size && slot == 1 && other == -1)
	out[1] = {max(u32),0,3,4}
	testing.expect(t, validate(input,out) == .Outside)
	input.windows[1].id = 1
	testing.expect(t, validate(input,out) == .Invalid_Input)
}

@(test)
infeasible_and_extreme_inputs_fail_without_overflow :: proc(t: ^testing.T) {
	input := Input{{0,0,max(u32),max(u32)},[]Window{{id=1},{id=2}},0}
	out: [2]Rect
	testing.expect(t, builtin(input,defaults(),out[:]) == .Ok)
	testing.expect(t, out[0].width == 1<<31 && out[1].width == (1<<31)-1)
	input.work.x = 1
	testing.expect(t, builtin(input,defaults(),out[:]) == .Invalid_Input)
	input.work = {0,0,4,5}
	input.gap = 5
	testing.expect(t, builtin(input,{MASTER_LEFT,500,1,5},out[:]) == .No_Fit)
	input.windows[1].minimum = {6,1}
	input.windows[1].maximum = {5,0}
	testing.expect(t, builtin(input,{MASTER_LEFT,500,1,5},out[:]) == .Invalid_Input)
}
