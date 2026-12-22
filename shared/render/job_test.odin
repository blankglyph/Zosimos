#+build !freestanding
package render

import "core:testing"
import "os:abi"
import "os:protocol"

example_job :: proc() -> Job {
	job := Job{version=VERSION, extent={3,2}, count=2, id={scene=1,revision=4,output={10,11,12}}}
	job.id.reads[0] = 17
	job.layers[0] = {{0,0,2,2},0,0,0}
	job.layers[1] = {{1,1,2,1},4,0,0}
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
		{2,4,id.output,id.reads}, {1,3,id.output,id.reads},
		{1,4,id.output,{}}, {1,4,{9,11,12},id.reads},
		{1,4,{10,10,12},id.reads}, {1,4,{10,11,11},id.reads},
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
	stack: [len(Job{}.layers)]Bound_Layer
	for back_first in ([2]bool{true,false}) {
		testing.expect(t, bind_layers(&job, []Source{{17,{7,8,9},src[:]}}, dst[:], &stack))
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
	stack: [len(Job{}.layers)]Bound_Layer
	testing.expect(t, !bind_layers(&job, []Source{{17,{7,8,9},src[:5]}}, dst[:], &stack))
	testing.expect(t, !bind_layers(&job, []Source{{17,{7,8,9},src[:]}}, dst[:5], &stack))
	for bad in ([]Layer{
		{{1,1,2,1},max(u32),0,0}, {{2,1,2,1},0,0,0}, {{max(u32),0,2,1},0,0,0},
		{{0,0,0,1},0,0,0}, {{0,0,1,max(u32)},0,0,0},
	}) {
		job.layers[1] = bad
		testing.expect(t, !bind_layers(&job, []Source{{17,{7,8,9},src[:]}}, dst[:], &stack))
	}
	job = example_job()
	job.count = len(job.layers)+1
	testing.expect(t, !bind_layers(&job, []Source{{17,{7,8,9},src[:]}}, dst[:], &stack))
	job = example_job()
	job.id.output.allocation = 8
	testing.expect(t, !bind_layers(&job, []Source{{17,{7,8,9},src[:]}}, dst[:], &stack))
	job = example_job()
	job.id.output.sequence = 0
	testing.expect(t, !bind_layers(&job, []Source{{17,{7,8,9},src[:]}}, dst[:], &stack))
}

@(test)
independent_sources_require_exact_grants :: proc(t: ^testing.T) {
	job := example_job()
	job.id.reads[1] = 21
	job.layers[1] = {{1,1,2,1},0,1,0}
	a := [4]protocol.RGB{{1,0,0},{2,0,0},{3,0,0},{4,0,0}}
	b := [2]protocol.RGB{{5,0,0},{6,0,0}}
	sources := [2]Source{{17,{7,8,9},a[:]},{21,{3,4,5},b[:]}}
	dst: [6]protocol.RGB
	stack: [len(job.layers)]Bound_Layer
	testing.expect(t, bind_layers(&job, sources[:], dst[:], &stack))
	for y in 0..<2 { compose_row(stack[:job.count], 0, u32(y), dst[y*3:][:3], {}) }
	testing.expect(t, dst == {a[0],a[1],{},a[2],b[0],b[1]})
	m: abi.Message
	complete(&m, job.id)
	retry := job
	retry.id.reads[1] += 1
	testing.expect(t, !matches(&m, retry.id))
	testing.expect(t, !bind_layers(&retry, sources[:], dst[:], &stack))
	testing.expect(t, !bind_layers(&job, sources[:1], dst[:], &stack))
	for invalid in ([]Source{
		{21,{3,4,5},b[:1]}, {21,{3,8,5},b[:]}, {21,{3,11,5},b[:]},
		{21,{3,4,0},b[:]}, {21,{3,4,5},dst[1:]}, {21,{3,4,5},a[1:]},
	}) {
		stack = {}
		wrong := [2]Source{sources[0],invalid}
		testing.expect(t, !bind_layers(&job, wrong[:], dst[:], &stack))
		testing.expect(t, !stack[0].visible && !stack[1].visible)
	}
	for index in ([]u16{0,2,max(u16)}) {
		job.layers[1].source = index
		testing.expect(t, !bind_layers(&job, sources[:], dst[:], &stack))
	}
	job.layers[1].source = 1
	job.id.reads[1], sources[1].grant = 17, 17
	testing.expect(t, !bind_layers(&job, sources[:], dst[:], &stack))
}

@(test)
cropped_layers_validate_the_last_row_before_binding :: proc(t: ^testing.T) {
	job := example_job()
	job.count = 1
	job.layers[0] = {{1,0,2,2},1,0,4}
	src: [7]protocol.RGB
	for &p, i in src { p[0] = u8(i+1) }
	sources := []Source{{17,{7,8,9},src[:]}}
	dst: [6]protocol.RGB
	stack: [len(Job{}.layers)]Bound_Layer
	testing.expect(t, bind_layers(&job,sources,dst[:],&stack))
	for y in 0..<2 { compose_row(stack[:1],0,u32(y),dst[3*y:][:3],{}) }
	testing.expect(t, dst == {{},src[1],src[2],{},src[5],src[6]})
	for stride in ([]u16{1,5,max(u16)}) {
		job.layers[0].stride = stride
		testing.expect(t, !bind_layers(&job,sources,dst[:],&stack))
	}
}
