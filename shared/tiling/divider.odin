package tiling

// A policy can use this for a shared edge without adopting a layout tree.
// The offset is measured from the work rectangle's left or top edge.
// Both members must fill their side. An impossible pair leaves out intact.
divide_pair :: proc "contextless" (input: Input, axis: Split_Axis, offset: i64, out: []Rect) -> Error {
	if err := check_input(input,len(out)); err != .Ok { return err }
	if len(out) != 2 { return .Wrong_Count }
	if axis > .Below { return .Invalid_Input }
	size := [2]i64{i64(input.work.width),i64(input.work.height)}
	d := int(axis)
	for w in input.windows {
		cross := bounds(w,1-d)
		if size[1-d] < cross.lo || size[1-d] > cross.hi { return .No_Fit }
	}
	space := size[d]-i64(input.gap)
	a, b := bounds(input.windows[0],d), bounds(input.windows[1],d)
	lo, hi := max(a.lo,space-b.hi), min(a.hi,space-b.lo)
	if lo > hi { return .No_Fit }
	first := clamp(offset,lo,hi)
	result := [2]Rect{input.work,input.work}
	if axis == .Right {
		result[0].width, result[1].width = u32(first),u32(space-first)
		result[1].x += u32(first)+u32(input.gap)
	} else {
		result[0].height, result[1].height = u32(first),u32(space-first)
		result[1].y += u32(first)+u32(input.gap)
	}
	if err := validate(input,result[:]); err != .Ok { return err }
	copy(out,result[:])
	return .Ok
}
