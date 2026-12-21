#+build !freestanding
package render

import "core:testing"
import "os:abi"
import "os:protocol"

example_job :: proc() -> Job {
	job := Job{version=VERSION, extent={3,2}, count=2, id={1,4,{7,8,9},{10,11,12}}}
	job.layers[0] = {{0,0,2,2},0}
	job.layers[1] = {{1,1,2,1},4}
	return job
}

@(test)
immutable_job_and_exact_completion :: proc(t: ^testing.T) {
	m: abi.Message
	job := example_job()
	encode(&m, &job)
	job.layers[0].area.x += 1
	snapshot, ok := decode(&m)
	testing.expect(t, ok && snapshot == example_job())
	m.length -= 1
	_, short := decode(&m)
	m.length += 1
	m.op += 1
	_, other := decode(&m)
	job.version += 1
	encode(&m, &job)
	_, incompatible := decode(&m)
	testing.expect(t, !short && !other && !incompatible)
	id := job.id
	complete(&m, id)
	testing.expect(t, matches(&m, id))
	for old in ([]Job_Id{
		{2,4,id.source,id.output}, {1,3,id.source,id.output},
		{1,4,{7,8,8},id.output}, {1,4,id.source,{9,11,12}},
		{1,4,id.source,{10,10,12}}, {1,4,id.source,{10,11,11}},
	}) {
		testing.expect(t, !matches(&m, old))
	}
	m.length += 1
	testing.expect(t, !matches(&m, id))
	m.length -= 1
	m.op += 1
	testing.expect(t, !matches(&m, id))
}

@(test)
composition_uses_ordered_source_spans :: proc(t: ^testing.T) {
	job := example_job()
	src := [6]protocol.RGB{{1,0,0},{2,0,0},{3,0,0},{4,0,0},{5,0,0},{6,0,0}}
	dst: [6]protocol.RGB
	stack: [len(Job{}.layers)]Surface
	for back_first in ([2]bool{true,false}) {
		testing.expect(t, bind_layers(&job, src[:], dst[:], &stack))
		for y in 0..<2 { compose_row(stack[:job.count], 0, u32(y), dst[y*3:][:3], {}) }
		expected := [6]protocol.RGB{{1,0,0},{2,0,0},{},{3,0,0},{5,0,0},{6,0,0}}
		if !back_first { expected[4] = {4,0,0} }
		testing.expect(t, dst == expected)
		job.layers[0], job.layers[1] = job.layers[1], job.layers[0]
	}
}

@(test)
reject_invalid_spans_before_composition :: proc(t: ^testing.T) {
	job := example_job()
	src, dst: [6]protocol.RGB
	stack: [len(Job{}.layers)]Surface
	testing.expect(t, !bind_layers(&job, src[:5], dst[:], &stack))
	testing.expect(t, !bind_layers(&job, src[:], dst[:5], &stack))
	for bad in ([]Layer{
		{{1,1,2,1},max(u32)}, {{2,1,2,1},0}, {{max(u32),0,2,1},0},
		{{0,0,0,1},0}, {{0,0,1,max(u32)},0},
	}) {
		job.layers[1] = bad
		testing.expect(t, !bind_layers(&job, src[:], dst[:], &stack))
	}
	job = example_job()
	job.count = len(job.layers)+1
	testing.expect(t, !bind_layers(&job, src[:], dst[:], &stack))
	job = example_job()
	job.id.output.allocation = job.id.source.allocation
	testing.expect(t, !bind_layers(&job, src[:], dst[:], &stack))
	job = example_job()
	job.id.output.sequence = 0
	testing.expect(t, !bind_layers(&job, src[:], dst[:], &stack))
}
