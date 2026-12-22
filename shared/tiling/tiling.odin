// Geometry only. A policy gets a snapshot in stable tile order and returns
// one outer rectangle per item in that order. It never needs client images,
// input routes, application names, system handles or decoration metrics.
package tiling

Rect :: struct { x, y, width, height: u32 }
Extent :: [2]u32
LIMIT :: 16 // Current scene fixture, not an application limit.

Window :: struct {
	id: u64,
	minimum, maximum: Extent, // Zero maximum on either axis means unbounded.
}

Input :: struct {
	work: Rect,
	windows: []Window,
	gap: u16,
}

Error :: enum {
	Ok, Invalid_Input, Wrong_Count, Outside, Size, Overlap, Gap, No_Fit, Unknown_Layout, Unassigned,
}

// Also available to independent policy authors for local feedback.
// Always run again with the controller's own copy of the request.
validate :: proc "contextless" (input: Input, rects: []Rect) -> Error {
	err, _, _ := inspect(input,rects)
	return err
}

// Return the offending slot and, for a pairwise conflict, its neighbor.
// A negative index means the problem does not identify a specific tile.
inspect :: proc "contextless" (input: Input, rects: []Rect) -> (err: Error, slot, neighbor: int) {
	if issue := check_input(input,len(rects)); issue != .Ok { return issue,-1,-1 }
	work := input.work
	for r, i in rects {
		if r.x < work.x || r.y < work.y || r.width > work.width || r.height > work.height ||
		   r.x-work.x > work.width-r.width || r.y-work.y > work.height-r.height { return .Outside,i,-1 }
		w := input.windows[i]
		for size, axis in (Extent{r.width,r.height}) {
			if size == 0 || size < w.minimum[axis] ||
			   w.maximum[axis] != 0 && size > w.maximum[axis] { return .Size,i,-1 }
		}
		for a, j in rects[:i] {
			dx := max(i64(r.x)-i64(a.x)-i64(a.width), i64(a.x)-i64(r.x)-i64(r.width))
			dy := max(i64(r.y)-i64(a.y)-i64(a.height), i64(a.y)-i64(r.y)-i64(r.height))
			if max(dx,dy) < 0 { return .Overlap,i,j }
			if max(dx,dy) < i64(input.gap) { return .Gap,i,j }
		}
	}
	return .Ok,-1,-1
}

@(private)
check_input :: proc "contextless" (input: Input, count: int) -> Error {
	r := input.work
	if count != len(input.windows) { return .Wrong_Count }
	if count > LIMIT || r.width == 0 || r.height == 0 ||
	   r.width > max(u32)-r.x || r.height > max(u32)-r.y { return .Invalid_Input }
	for w, i in input.windows {
		if w.id == 0 { return .Invalid_Input }
		for prior in input.windows[:i] { if w.id == prior.id { return .Invalid_Input } }
		for hi, axis in w.maximum {
			if hi != 0 && hi < w.minimum[axis] { return .Invalid_Input }
		}
	}
	return .Ok
}
