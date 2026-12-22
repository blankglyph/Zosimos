package tiling

MASTER_LEFT  :: 1
MASTER_RIGHT :: 2
MASTER_TOP   :: 3
MASTER_BOTTOM :: 4
GRID_ROWS    :: 5
GRID_COLUMNS :: 6
MONOCLE      :: 8 // Recursive splits use 7.

Settings :: struct {
	layout: u32, // A different provider can use its own layout identifiers.
	split: u16,  // Master share in thousandths, excluding the gap.
	masters: u16,
	gap: u16,
}

defaults :: proc "contextless" () -> Settings {
	return {MASTER_LEFT,500,1,0}
}

@(private)
Range :: struct { lo, hi: i64 }

@(private)
bounds :: proc "contextless" (w: Window, axis: int) -> Range {
	hi := w.maximum[axis]
	return {max(1,i64(w.minimum[axis])), i64(max(u32)) if hi == 0 else i64(hi)}
}

// Allocate equal strips subject to hard minima and maxima. Find the
// largest common size that fits, then give rounding pixels in stable
// order. Bounded by coordinate precision, independent of pixel count.
@(private)
divide :: proc "contextless" (space: i64, limits: []Range, sizes: []i64) -> bool {
	available := space
	for r in limits { available -= r.lo }
	if available < 0 { return false }
	low, high := i64(0), space
	for low < high {
		mid := (low+high+1)/2
		total: i64
		for r in limits { total += clamp(mid,r.lo,r.hi) }
		if total <= space { low = mid } else { high = mid-1 }
	}
	left := space
	for r, i in limits {
		sizes[i] = clamp(low,r.lo,r.hi)
		left -= sizes[i]
	}
	for r, i in limits {
		if left == 0 { break }
		if sizes[i] == low && low < r.hi { sizes[i] += 1; left -= 1 }
	}
	return true
}

// Groups are columns for a left/right master or column grid, rows for
// a top/bottom master or row grid. Cap individual panes even when a
// larger neighbor determines their group's width or height.
@(private)
arrange :: proc "contextless" (input: Input, settings: Settings, result: []Rect) -> Error {
	n := len(input.windows)
	// The controller chooses the visible lifetime. No other window is
	// resized, and the normal non-overlap validator stays in force.
	if settings.layout == MONOCLE {
		if n == 0 { return .Ok }
		if n != 1 { return .Wrong_Count }
		r := input.work
		x, y := bounds(input.windows[0],0), bounds(input.windows[0],1)
		if x.lo > i64(r.width) || y.lo > i64(r.height) { return .No_Fit }
		w, h := min(r.width,u32(x.hi)), min(r.height,u32(y.hi))
		result[0] = {r.x+(r.width-w)/2,r.y+(r.height-h)/2,w,h}
		return .Ok
	}
	grid := settings.layout == GRID_ROWS || settings.layout == GRID_COLUMNS
	if settings.layout < MASTER_LEFT || settings.layout > GRID_COLUMNS { return .Unknown_Layout }
	if !grid && (settings.split == 0 || settings.split >= 1000 || settings.masters == 0) { return .Invalid_Input }
	if n == 0 { return .Ok }

	axis := 0
	if settings.layout == MASTER_TOP || settings.layout == MASTER_BOTTOM || settings.layout == GRID_ROWS { axis = 1 }
	reverse := settings.layout == MASTER_RIGHT || settings.layout == MASTER_BOTTOM
	counts: [LIMIT]int
	groups := 1
	if grid {
		lanes := 1
		for lanes*lanes < n { lanes += 1 }
		groups = (n+lanes-1)/lanes
		for i in 0..<groups { counts[i] = n/groups+int(i < n%groups) }
	} else {
		counts[0] = min(int(settings.masters),n)
		counts[1] = n-counts[0]
		if counts[1] > 0 { groups = 2 }
	}

	work := input.work
	dim := [2]i64{i64(work.width),i64(work.height)}
	gap := i64(input.gap)
	limits: [LIMIT]Range
	sizes: [LIMIT]i64
	start := 0
	for k, i in counts[:groups] {
		for w in input.windows[start:start+k] {
			r := bounds(w,axis)
			limits[i].lo = max(limits[i].lo,r.lo)
			limits[i].hi = max(limits[i].hi,r.hi)
		}
		start += k
	}
	space := dim[axis]-gap*i64(groups-1)
	if !grid && groups == 2 {
		a, b := limits[0], limits[1]
		if a.lo+b.lo > space { return .No_Fit }
		// First leave both groups their minimum, then give spare space
		// to a neighbor that can still use it. Never rewrite the preference.
		usable := min(space,a.hi+b.hi)
		sizes[0] = clamp((usable*i64(settings.split)+500)/1000,max(a.lo,usable-b.hi),min(a.hi,usable-b.lo))
		sizes[1] = usable-sizes[0]
	} else if !divide(space,limits[:groups],sizes[:groups]) { return .No_Fit }

	start = 0
	offset: i64
	for k, i in counts[:groups] {
		inner: [LIMIT]Range
		spans: [LIMIT]i64
		group := input.windows[start:start+k]
		for w, j in group { inner[j] = bounds(w,1-axis) }
		if !divide(dim[1-axis]-gap*i64(k-1),inner[:k],spans[:k]) { return .No_Fit }
		cross: i64
		for w, j in group {
			pos := [2]i64{i64(work.x),i64(work.y)}
			size: [2]i64
			size[axis], size[1-axis] = min(sizes[i],bounds(w,axis).hi), spans[j]
			pos[axis] += dim[axis]-offset-size[axis] if reverse else offset
			pos[1-axis] += cross
			result[start+j] = {u32(pos[0]),u32(pos[1]),u32(size[0]),u32(size[1])}
			cross += spans[j]+gap
		}
		start += k
		offset += sizes[i]+gap
	}
	return .Ok
}

// A failed layout leaves the caller's last proposal intact. The caller
// chooses whether to offer a grid or floating placement after No_Fit.
builtin :: proc "contextless" (input: Input, settings: Settings, rects: []Rect) -> Error {
	if err := check_input(input,len(rects)); err != .Ok { return err }
	if settings.gap != input.gap { return .Invalid_Input }
	scratch: [LIMIT]Rect
	out := scratch[:len(rects)]
	if err := arrange(input,settings,out); err != .Ok { return err }
	if err := validate(input,out); err != .Ok { return err }
	copy(rects,out)
	return .Ok
}
