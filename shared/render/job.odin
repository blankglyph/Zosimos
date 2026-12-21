package render

import "os:abi"
import "os:protocol"

// Private CPU renderer contract. A job snapshots geometry in back-to-front
// order. Only the controller knows window identities, focus and clients.
// Each allocation is bound separately by the controller. IDs confer no access.
COMPOSE :: 0x524e4401
VERSION :: 1
Layer :: struct {
	area: protocol.Rect,
	offset: u32, // Pixel offset in the read-only packed RGB source.
}

Job_Id :: struct {
	scene, revision: u64,
	source, output: protocol.Frame_Id,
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

// Bind only after matching the job to the actual grants. Validate every
// span before touching output, including the last layer of a partial job.
bind_layers :: proc "contextless" (job: ^Job, src, dst: []protocol.RGB,
                                  stack: ^[len(Job{}.layers)]Surface) -> bool {
	w, h := job.extent[0], job.extent[1]
	id := job.id
	if job.version != VERSION || id.scene == 0 || id.revision == 0 ||
	   !valid_frame(id.source) || !valid_frame(id.output) || id.source.allocation == id.output.allocation ||
	   job.count > len(job.layers) || w == 0 || h == 0 || u64(w)*u64(h) > u64(len(dst)) { return false }
	for layer, i in job.layers[:job.count] {
		r := layer.area
		if r.width == 0 || r.height == 0 || r.x >= w || r.y >= h ||
		   r.width > w-r.x || r.height > h-r.y { return false }
		at := u64(layer.offset)
		n := u64(r.width)*u64(r.height)
		if at > u64(len(src)) || n > u64(len(src))-at { return false }
		stack[i] = {r, src[at:at+n], true}
	}
	return true
}
