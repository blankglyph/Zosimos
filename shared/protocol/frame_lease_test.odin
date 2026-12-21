#+build !freestanding
package protocol

import "core:testing"

@(test)
source_reuse_is_independent_of_output_completion :: proc(t: ^testing.T) {
	source, output: Frame_Lease
	a, ok := begin_frame_write(&source, 7, 11)
	b, other := begin_frame_write(&output, 7, 12)
	testing.expect(t, ok && other && a.sequence == b.sequence)
	testing.expect(t, !accept_frame(&source, a, []int{21}) && submit_frame(&source, a))
	testing.expect(t, accept_frame(&source, a, []int{21}) && !submit_frame(&source, a))
	testing.expect(t, submit_frame(&output, b) && accept_frame(&output, b, []int{22}))
	testing.expect(t, !finish_frame_read(&output, a, 22) && !finish_frame_read(&source, b, 21))
	testing.expect(t, finish_frame_read(&source, a, 21) && collect_frame_release(&source, a))
	next, reused := begin_frame_write(&source, 7, 11)
	testing.expect(t, reused && next.sequence > a.sequence && output.phase == .Reading)
	testing.expect(t, !discard_frame(&output, b) && !collect_frame_release(&output, b))
	testing.expect(t, finish_frame_read(&output, b, 22) && collect_frame_release(&output, b))
	testing.expect(t, source.phase == .Writing && !collect_frame_release(&output, b))
}

@(test)
all_exact_readers_must_finish_in_either_order :: proc(t: ^testing.T) {
	lease: Frame_Lease
	for first in 0..<2 {
		id, ok := begin_frame_write(&lease, 3, 4)
		testing.expect(t, ok && submit_frame(&lease, id))
		readers := [2]int{11,12}
		testing.expect(t, accept_frame(&lease, id, readers[:]))
		testing.expect(t, !accept_frame(&lease, id, []int{13}) && !finish_frame_read(&lease, id, 13))
		testing.expect(t, finish_frame_read(&lease, id, readers[first]))
		testing.expect(t, !finish_frame_read(&lease, id, readers[first]) && !finish_frame_read(&lease, id, 0))
		_, occupied := begin_frame_write(&lease, 4, 4)
		testing.expect(t, !occupied && !collect_frame_release(&lease, id) && !discard_frame(&lease, id))
		testing.expect(t, finish_frame_read(&lease, id, readers[1-first]) && lease.phase == .Released)
		_, pending := begin_frame_write(&lease, 4, 4)
		testing.expect(t, !pending && collect_frame_release(&lease, id))
	}
}

@(test)
failed_handoff_never_publishes_partial_reader_set :: proc(t: ^testing.T) {
	lease: Frame_Lease
	id, ok := begin_frame_write(&lease, 1, 9)
	testing.expect(t, ok && discard_frame(&lease, id) && !submit_frame(&lease, id))
	testing.expect(t, collect_frame_release(&lease, id))
	next, ready := begin_frame_write(&lease, 1, 9)
	testing.expect(t, ready && !submit_frame(&lease, id) && submit_frame(&lease, next))
	for &readers in ([][2]int{{2,2}, {2,0}, {-1,3}}) {
		testing.expect(t, !accept_frame(&lease, next, readers[:]))
	}
	testing.expect(t, !accept_frame(&lease, next, nil) && !accept_frame(&lease, next, []int{1,2,3}))
	testing.expect(t, lease.phase == .Submitted && lease.readers == {} && !discard_frame(&lease, id))
	testing.expect(t, discard_frame(&lease, next) && !collect_frame_release(&lease, id))
	testing.expect(t, collect_frame_release(&lease, next))
}

@(test)
old_grant_and_sequence_cannot_release_rebound_storage :: proc(t: ^testing.T) {
	lease: Frame_Lease
	for pair in ([][2]u64{{0,1},{1,0}}) {
		_, ok := begin_frame_write(&lease, pair[0], pair[1])
		testing.expect(t, !ok)
	}
	old, ok := begin_frame_write(&lease, 3, 7)
	testing.expect(t, ok && discard_frame(&lease, old) && collect_frame_release(&lease, old))
	id, fresh := begin_frame_write(&lease, 4, 7)
	testing.expect(t, fresh && submit_frame(&lease, id) && accept_frame(&lease, id, []int{55}))
	for stale in ([]Frame_Id{old,{3,7,id.sequence},{4,7,old.sequence},{4,8,id.sequence}}) {
		testing.expect(t, !finish_frame_read(&lease, stale, 55) && lease.phase == .Reading)
	}
	testing.expect(t, finish_frame_read(&lease, id, 55) && collect_frame_release(&lease, id))
	_, stale := begin_frame_write(&lease, 3, 7)
	_, foreign_object := begin_frame_write(&lease, 4, 8)
	lease.id.sequence = max(u64)
	_, wrap := begin_frame_write(&lease, 4, 7)
	testing.expect(t, !stale && !foreign_object && !wrap && lease.phase == .Free)
}

@(test)
retained_source_survives_worker_replacement :: proc(t: ^testing.T) {
	lease: Frame_Lease
	id, ok := begin_frame_write(&lease, 1, 2)
	testing.expect(t, ok && submit_frame(&lease, id))
	testing.expect(t, !lend_frame(&lease, id, 7, 8))
	testing.expect(t, accept_frame(&lease, id, []int{7}))
	saved := lease
	testing.expect(t, !lend_frame(&lease, id, 7, 7) && !lend_frame(&lease, id, 0, 8))
	testing.expect(t, !lend_frame(&lease, id, 6, 8) && !lend_frame(&lease, id, 7, 0))
	testing.expect(t, !lend_frame(&lease, {1,2,2}, 7, 8) && lease == saved)
	testing.expect(t, lend_frame(&lease, id, 7, 8) && !lend_frame(&lease, id, 7, 9))
	testing.expect(t, finish_frame_read(&lease, id, 8) && !collect_frame_release(&lease, id))
	testing.expect(t, lend_frame(&lease, id, 7, 9) && !finish_frame_read(&lease, id, 8))
	testing.expect(t, finish_frame_read(&lease, id, 7) && !collect_frame_release(&lease, id))
	testing.expect(t, finish_frame_read(&lease, id, 9) && !lend_frame(&lease, id, 9, 10))
	testing.expect(t, collect_frame_release(&lease, id))
}
