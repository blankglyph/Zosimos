#+build !freestanding
package tiling

import "core:testing"

@(test)
monocle_fills_one_work_area_with_centered_limits :: proc(t: ^testing.T) {
	input := Input{{13,27,1001,701},[]Window{{id=4}},9}
	settings := Settings{layout=MONOCLE,gap=9}
	out: [1]Rect
	testing.expect(t,builtin(input,settings,out[:]) == .Ok && out[0] == input.work)
	input.windows[0].maximum = {400,300}
	testing.expect(t,builtin(input,settings,out[:]) == .Ok && out[0] == {313,227,400,300})
	before := out
	input.windows[0].maximum = {}
	input.windows[0].minimum = {1002,1}
	testing.expect(t,builtin(input,settings,out[:]) == .No_Fit && out == before)
}

@(test)
monocle_requires_the_caller_to_select_the_visible_lifetime :: proc(t: ^testing.T) {
	input := Input{{0,0,100,60},[]Window{{id=1},{id=2}},0}
	out: [2]Rect
	testing.expect(t,builtin(input,{layout=MONOCLE},out[:]) == .Wrong_Count && out == {})
	input.windows = nil
	testing.expect(t,builtin(input,{layout=MONOCLE},nil) == .Ok)
}
