package compositor

import "os:protocol"

// In-memory supervisor state. A key is assigned by the supervisor and
// associated with a live client capability outside this record. It never
// authorizes a caller. Entries are ordered from back to front.
Placement :: struct {
	key: u64,
	workspace, group: u32,
	area: protocol.Rect,
}

Layout :: struct {
	generation, revision: u64,
	count: int,
	windows: [16]Placement,
}

// Advance only after the old compositor has been isolated. A failed
// replacement must leave the last complete layout available for retry.
next_generation :: proc "contextless" (layout: ^Layout) -> bool {
	if layout.generation == max(u64) { return false }
	layout.generation += 1
	layout.revision = 0
	return true
}

fits :: proc "contextless" (r: protocol.Rect, extent: protocol.Extent) -> bool {
	return r.width > 0 && r.height > 0 && r.x < extent[0] && r.y < extent[1] &&
	       r.width <= extent[0]-r.x && r.height <= extent[1]-r.y
}

// Validate a whole update before publishing any part of it. Only the
// supervisor supplies the associations, never an application message.
commit_layout :: proc "contextless" (layout: ^Layout, generation, revision: u64,
                                    extent: protocol.Extent, windows: []Placement) -> bool {
	if generation == 0 || generation != layout.generation || revision <= layout.revision ||
	   len(windows) > len(layout.windows) { return false }
	for w, i in windows {
		if w.key == 0 || w.workspace == 0 || !fits(w.area, extent) { return false }
		for prior in windows[:i] {
			if w.key == prior.key { return false }
		}
	}
	next := Layout{generation=generation, revision=revision, count=len(windows)}
	copy(next.windows[:], windows)
	layout^ = next
	return true
}

// Preserve the original record if the replacement has a smaller output.
// With no usable output the supervisor can wait for one without losing it.
restore_placement :: proc "contextless" (saved: Placement, extent: protocol.Extent) -> (Placement, bool) {
	if saved.key == 0 || saved.workspace == 0 || saved.area.width == 0 || saved.area.height == 0 ||
	   extent[0] == 0 || extent[1] == 0 { return {}, false }
	w := saved
	w.area.width = min(saved.area.width, extent[0])
	w.area.height = min(saved.area.height, extent[1])
	w.area.x = min(saved.area.x, extent[0]-w.area.width)
	w.area.y = min(saved.area.y, extent[1]-w.area.height)
	return w, true
}
