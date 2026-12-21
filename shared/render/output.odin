package render

import "os:protocol"

// Private, single-owner CPU model. The controller supplies a fresh output
// generation and increasing presentation numbers, independent of the
// renderer allocation's own sequence. No client or layer list crosses here.
Output_Ticket :: struct {
	generation, sequence: u64,
	frame: protocol.Frame_Id,
}

Output_Pair :: struct {
	extent: protocol.Extent,
	front, hidden: []protocol.RGB,
	generation, confirmed: u64,
	last: Output_Ticket,
	pending: bool,
	repair: protocol.Regions,
}

// Both images belong exclusively to the presenter for this generation.
// A replacement starts without a base even if its buffers contain pixels.
start_output :: proc "contextless" (generation: u64, extent: protocol.Extent,
                                    front, hidden: []protocol.RGB) -> (Output_Pair, bool) {
	n := u64(extent[0])*u64(extent[1])
	if generation == 0 || n == 0 || n > u64(len(front)) || n > u64(len(hidden)) { return {}, false }
	a, b := uintptr(raw_data(front)), uintptr(raw_data(hidden))
	if max(a,b)-min(a,b) < uintptr(n)*size_of(protocol.RGB) { return {}, false }
	return {generation=generation, extent=extent, front=front[:n], hidden=hidden[:n]}, true
}

copy_regions :: proc "contextless" (dst: []protocol.RGB, width: u32, src: []protocol.RGB,
                                    stride: u32, regions: ^protocol.Regions) {
	for r in regions.rects[:regions.count] {
		for y in r.y..<r.y+r.height {
			to := int(y)*int(width)+int(r.x)
			from := int(y)*int(stride)+int(r.x)
			copy(dst[to:][:r.width], src[from:][:r.width])
		}
	}
}

// Caller binds a distinct read-only grant for ticket.frame. Stride counts
// packed RGB pixels. Validate the entire transaction before repairing even
// one stale pixel. A zero base requests an independent full replacement.
stage_output :: proc "contextless" (pair: ^Output_Pair, ticket: Output_Ticket, base: u64,
                                    src: []protocol.RGB, stride: u32, damage: ^protocol.Regions) -> bool {
	w, h := pair.extent[0], pair.extent[1]
	if pair.pending || pair.generation == 0 || ticket.generation != pair.generation ||
	   ticket.sequence <= pair.last.sequence || !valid_frame(ticket.frame) ||
	   stride < w || u64(h-1)*u64(stride)+u64(w) > u64(len(src)) ||
	   damage.count < 1 || damage.count > len(damage.rects) { return false }
	if base == 0 {
		if damage.count != 1 || damage.rects[0] != {0,0,w,h} { return false }
	} else {
		if base != pair.confirmed { return false }
		for r in damage.rects[:damage.count] {
			if r.width == 0 || r.height == 0 || r.x >= w || r.y >= h ||
			   r.width > w-r.x || r.height > h-r.y { return false }
		}
		copy_regions(pair.hidden, w, pair.front, w, &pair.repair)
	}
	copy_regions(pair.hidden, w, src, stride, damage)
	// Whether published or rejected, only these regions can now differ.
	pair.repair = damage^
	pair.last, pair.pending = ticket, true
	return true
}

// A definitive rejection leaves the old image visible. If completion is
// uncertain keep the pair pending and quarantine it until access is retired.
finish_output :: proc "contextless" (pair: ^Output_Pair, ticket: Output_Ticket, presented: bool) -> bool {
	if !pair.pending || ticket != pair.last { return false }
	if presented {
		pair.front, pair.hidden = pair.hidden, pair.front
		pair.confirmed = ticket.sequence
	}
	pair.pending = false
	return true
}
