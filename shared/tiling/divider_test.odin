#+build !freestanding
package tiling

import "core:testing"

@(test)
divider_clamps_both_sides_to_their_shared_range :: proc(t: ^testing.T) {
	input := Input{{7,21,105,83},[]Window{
		{id=1,minimum={20,10},maximum={75,0}},
		{id=2,minimum={31,12},maximum={65,0}},
	},3}
	result: [2]Rect
	testing.expect(t, divide_pair(input,.Right,min(i64),result[:]) == .Ok)
	testing.expect(t, result == {{7,21,37,83},{47,21,65,83}})
	testing.expect(t, divide_pair(input,.Right,max(i64),result[:]) == .Ok)
	testing.expect(t, result == {{7,21,71,83},{81,21,31,83}})
	old := result
	testing.expect(t, divide_pair(input,.Below,40,result[:]) == .No_Fit && result == old)
	input.windows[0].maximum, input.windows[1].maximum = {},{}
	testing.expect(t, divide_pair(input,.Below,40,result[:]) == .Ok)
	testing.expect(t, result == {{7,21,105,40},{7,64,105,40}})
}

@(test)
divider_refuses_impossible_or_ambiguous_pairs :: proc(t: ^testing.T) {
	input := Input{{0,0,100,60},[]Window{{id=1,maximum={40,0}},{id=2,maximum={40,0}}},0}
	result: [2]Rect
	testing.expect(t, divide_pair(input,.Right,50,result[:]) == .No_Fit)
	input.windows[0].maximum, input.windows[1].maximum = {},{}
	input.windows[0].minimum[0] = 70
	input.windows[1].minimum[0] = 31
	testing.expect(t, divide_pair(input,.Right,50,result[:]) == .No_Fit)
	input.windows[1].id = 1
	testing.expect(t, divide_pair(input,.Right,50,result[:]) == .Invalid_Input && result == {})
}
