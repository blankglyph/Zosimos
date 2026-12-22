package main

import "os:tiling"

Step :: struct {
	target, window: u64,
	direction: string,
	share: u16,
}

// Replay explicit arrivals. The final snapshot may use a different order
// from the edits, so return the last proposal in the caller's order.
preview_tree :: proc(input: tiling.Input, root: u64, steps: []Step, out: []tiling.Rect) -> tiling.Error {
	if len(input.windows) > tiling.LIMIT || len(steps) >= tiling.LIMIT { return .Invalid_Input }
	state: tiling.Split_State
	windows: [tiling.LIMIT]tiling.Window
	boxes: [tiling.LIMIT]tiling.Rect
	for i in 0..=len(steps) {
		edit := tiling.Split_Edit{action=.Begin,window=root}
		if i > 0 {
			step := steps[i-1]
			edit = {action=.Insert,target=step.target,window=step.window,share=step.share}
			switch step.direction {
			case "right": edit.axis = .Right
			case "below": edit.axis = .Below
			case: return .Invalid_Input
			}
		}
		for w in input.windows {
			if w.id == edit.window { windows[i] = w; break }
		}
		snapshot := tiling.Input{input.work,windows[:i+1],input.gap}
		if err := tiling.plan_split(&state,snapshot,edit,boxes[:i+1]); err != .Ok { return err }
	}
	return tiling.plan_split(&state,input,{},out)
}
