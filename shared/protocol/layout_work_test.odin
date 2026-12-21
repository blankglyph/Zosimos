#+build !freestanding
package protocol

import "core:testing"

@(test)
layout_keeps_only_the_latest_resize :: proc(t: ^testing.T) {
	q: Layout_Work
	testing.expect(t, request_layout(&q, 1, 1, 8))
	first, ok := take_layout(&q)
	testing.expect(t, ok && request_layout(&q, 1, 2, 5) && request_layout(&q, 1, 2, 2))
	_, busy := take_layout(&q)
	testing.expect(t, !busy && finish_layout(&q, first) == .Discard)
	next, ready := take_layout(&q)
	testing.expect(t, ready && next == Layout_Job{1,2,3,2})
	for wrong in ([?]Layout_Job{{}, first, {2,2,3,2}, {1,1,3,2}, {1,2,2,2}, {1,2,3,5}}) {
		before := q
		testing.expect(t, finish_layout(&q, wrong) == .Invalid && q == before)
	}
	testing.expect(t, finish_layout(&q, next) == .Apply && finish_layout(&q, next) == .Invalid)
	_, extra := take_layout(&q)
	testing.expect(t, !extra)
}

@(test)
layout_cancellation_and_fault_preserve_ownership :: proc(t: ^testing.T) {
	q: Layout_Work
	testing.expect(t, request_layout(&q, 8, 1, 8))
	old, ok := take_layout(&q)
	cancel_layout(&q)
	testing.expect(t, ok && q.active == old && finish_layout(&q, old) == .Discard)
	testing.expect(t, request_layout(&q, 8, 1, 8))
	failed, started := take_layout(&q)
	testing.expect(t, started && request_layout(&q, 9, 1, 8))
	layout_worker_exited(&q)
	replacement, ready := take_layout(&q)
	testing.expect(t, ready && replacement == Layout_Job{9,1,3,8})
	testing.expect(t, finish_layout(&q, failed) == .Invalid && q.active == replacement)
	layout_worker_exited(&q)
	testing.expect(t, q.wanted == {} && q.active == {} && q.last == 3)
}

@(test)
layout_identity_never_wraps :: proc(t: ^testing.T) {
	q := Layout_Work{last=max(u64)-1}
	testing.expect(t, !request_layout(&q, 1, 1, 0))
	testing.expect(t, !request_layout(&q, 0, 1, 8) && !request_layout(&q, 1, 0, 8))
	testing.expect(t, request_layout(&q, 1, 1, 8))
	before := q
	testing.expect(t, !request_layout(&q, 2, 2, 8) && q == before)
}
