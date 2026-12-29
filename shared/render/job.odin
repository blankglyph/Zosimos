package render

import "os:abi"
import "os:protocol"

// Private CPU renderer contract. A job snapshots geometry in back-to-front
// order. Only the controller knows window identities, focus and clients.
// Each allocation is bound separately by the controller. IDs confer no access.
COMPOSE :: 0x524e4401
VERSION :: 3
Layer :: struct {
	area: protocol.Rect,
	offset: u32, // Pixel offset within this source, including packed snapshots.
	source: u16,
	stride: u16, // Pixels between source rows. Zero selects tightly packed rows.
}

Job_Id :: struct {
	scene, revision: u64,
	output: protocol.Frame_Id,
	// Each non-recycled read grant binds one immutable frame to this
	// worker. Retrying even the same scene gets a new set of grants.
	reads: [8]u64,
}

Job :: struct {
	id: Job_Id,
	extent: protocol.Extent,
	version, count: u32,
	layers: [16]Layer,
}
#assert(size_of(Job) <= len(abi.Payload))

// Never send a local slice, address or device handle across this boundary.
encode :: proc "contextless" (m: ^abi.Message, job: ^Job) {
	m^ = {op=COMPOSE, length=size_of(Job)}
	copy(m.bytes[:], (cast(^[size_of(Job)]u8)job)[:])
}

decode :: proc "contextless" (m: ^abi.Message) -> (Job, bool) {
	if m.op != COMPOSE || m.length != size_of(Job) { return {}, false }
	job: Job
	copy((cast(^[size_of(Job)]u8)&job)[:], m.bytes[:m.length])
	if job.version != VERSION { return {}, false }
	return job, true
}

complete :: proc "contextless" (m: ^abi.Message, id: Job_Id) {
	m^ = {op=COMPOSE, length=size_of(id)}
	bytes := transmute([size_of(id)]u8)id
	copy(m.bytes[:], bytes[:])
}

// Check the exact request after a successful reply from the bound endpoint.
// Completion alone neither withdraws a mapping nor confirms presentation.
matches :: proc "contextless" (m: ^abi.Message, expected: Job_Id) -> bool {
	if m.op != COMPOSE || m.length != size_of(expected) { return false }
	bytes := transmute([size_of(expected)]u8)expected
	return string(m.bytes[:m.length]) == string(bytes[:])
}

valid_frame :: proc "contextless" (id: protocol.Frame_Id) -> bool {
	return id.generation != 0 && id.allocation != 0 && id.sequence != 0
}

// Local bindings supplied independently of the job. A source can serve
// several layers. The controller checks the exact lease before delegation.
Source :: struct {
	grant: u64,
	frame: protocol.Frame_Id,
	pixels: []protocol.RGB,
}

overlap :: proc "contextless" (a, b: []protocol.RGB) -> bool {
	x, y := uintptr(raw_data(a)), uintptr(raw_data(b))
	if x <= y { return y-x < uintptr(len(a))*size_of(protocol.RGB) }
	return x-y < uintptr(len(b))*size_of(protocol.RGB)
}

// Each row can start inside a wider retained image. The slice ends at
// the last visible pixel, so the final row needs no trailing padding.
layer_span :: proc "contextless" (layer: Layer) -> (stride: u32, span: u64) {
	stride = layer.area.width if layer.stride == 0 else u32(layer.stride)
	span = u64(layer.area.height-1)*u64(stride)+u64(layer.area.width)
	return
}

// Before lending any object the controller checks that every source is
// required and every layer fits. Repeat with the worker's actual lengths.
valid_layout :: proc "contextless" (job: ^Job, lengths: []int, capacity: int) -> bool {
	w, h := job.extent[0], job.extent[1]
	if job.version != VERSION || job.id.scene == 0 || job.id.revision == 0 ||
	   len(lengths) > len(job.id.reads) || job.count > len(job.layers) ||
	   w == 0 || h == 0 || capacity <= 0 || u64(w)*u64(h) > u64(capacity) { return false }
	used: [len(job.id.reads)]bool
	for layer in job.layers[:job.count] {
		r := layer.area
		if int(layer.source) >= len(lengths) || r.width == 0 || r.height == 0 || r.x >= w || r.y >= h ||
		   r.width > w-r.x || r.height > h-r.y { return false }
		length := lengths[layer.source]
		at := u64(layer.offset)
		stride, span := layer_span(layer)
		if stride < r.width || length <= 0 || at > u64(length) || span > u64(length)-at { return false }
		used[layer.source] = true
	}
	for live in used[:len(lengths)] { if !live { return false } }
	return true
}

// Validate the entire grant set and all spans before publishing even the
// first layer. CPU mappings enforce access rights and physical isolation.
bind_layers :: proc "contextless" (job: ^Job, sources: []Source, dst: []protocol.RGB,
                                  stack: ^[len(Job{}.layers)]Bound_Layer) -> bool {
	id := job.id
	lengths: [len(id.reads)]int
	if len(sources) > len(lengths) || !valid_frame(id.output) { return false }
	for grant in id.reads[len(sources):] { if grant != 0 { return false } }
	for s, i in sources {
		lengths[i] = len(s.pixels)
		if s.grant == 0 || s.grant != id.reads[i] || !valid_frame(s.frame) ||
		   s.frame.allocation == id.output.allocation || overlap(s.pixels, dst) { return false }
		for prior in sources[:i] {
			if s.grant == prior.grant || s.frame.allocation == prior.frame.allocation ||
			   overlap(s.pixels, prior.pixels) { return false }
		}
	}
	if !valid_layout(job, lengths[:len(sources)], len(dst)) { return false }
	stack^ = {}
	for layer, i in job.layers[:job.count] {
		r := layer.area
		at := int(layer.offset)
		stride, span := layer_span(layer)
		stack[i] = {{r, sources[layer.source].pixels[at:at+int(span)], true}, stride}
	}
	return true
}

// Check before indexing the packet. Source bindings themselves are
// checked separately when the worker acquires the immutable reads.
append_layer :: proc "contextless" (job: ^Job, layer: Layer) -> bool {
	if job.count >= len(job.layers) || layer.source >= len(job.id.reads) { return false }
	job.layers[job.count] = layer
	job.count += 1
	return true
}
#assert(size_of(Job) == 504)
