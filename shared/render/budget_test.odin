#+build !freestanding
package render

import "core:testing"
import "os:abi"
import "os:protocol"

@(test)
buffer_cost_includes_each_leaf_table :: proc(t: ^testing.T) {
	testing.expect_value(t, buffer_frames(abi.LEAF_PAGES), abi.LEAF_PAGES+1)
	testing.expect_value(t, buffer_frames(abi.LEAF_PAGES+1), abi.LEAF_PAGES+3)
	testing.expect_value(t, buffer_frames(2025), 2029)
	entries: [4]Buffer_Account
	b := Buffer_Budget{{4,4096},{4,4096},{},2048}
	for n in ([]int{-1,0,2049,max(int)}) {
		testing.expect(t, !can_allocate(b, entries[:], 1, []int{1,n}, .Ordinary))
	}
	testing.expect(t, !can_allocate(b, entries[:], 1, nil, .Ordinary))
	testing.expect(t, !can_allocate(b, entries[:], 0, []int{1}, .Ordinary))
}

@(test)
buffer_admission_checks_each_limit_before_resizing :: proc(t: ^testing.T) {
	entries: [5]Buffer_Account
	entries[0] = {owner=1, object=8, pages=1}
	entries[1] = {owner=2, object=9, pages=2}
	request := []int{1,1}
	b := Buffer_Budget{{5,11},{3,6},{1,2},2048}
	before := entries
	testing.expect(t, can_allocate(b, entries[:], 1, request, .Ordinary))
	testing.expect(t, !can_allocate(b, entries[:], 2, request, .Ordinary))
	for tight in ([]Buffer_Budget{
		{{4,11},b.client,b.reserve,2048}, {{5,10},b.client,b.reserve,2048},
		{b.session,{2,6},b.reserve,2048}, {b.session,{3,5},b.reserve,2048},
	}) {
		testing.expect(t, !can_allocate(tight, entries[:], 1, request, .Ordinary))
	}
	testing.expect(t, !can_allocate(b, entries[:4], 1, request, .Ordinary))
	testing.expect(t, before == entries)
}

@(test)
buffer_recovery_reserve_survives_a_pinned_reader :: proc(t: ^testing.T) {
	entries: [2]Buffer_Account
	b := Buffer_Budget{{2,4},{2,4},{1,2},2048}
	entries[0] = {owner=1, object=8, pages=1}
	lease := &entries[0].lease
	id, ok := protocol.begin_frame_write(lease, 1, 8)
	testing.expect(t, ok && protocol.submit_frame(lease, id) && protocol.accept_frame(lease, id, []int{3}))
	testing.expect(t, !can_allocate(b, entries[:], 2, []int{1}, .Ordinary))
	testing.expect(t, can_allocate(b, entries[:], 2, []int{1}, .Recovery))
	testing.expect(t, !can_allocate(b, entries[:], 2, []int{1,1}, .Recovery))
	testing.expect(t, protocol.finish_frame_read(lease, id, 3) && protocol.collect_frame_release(lease, id))
	// Storage remains charged while the buffer is reusable.
	testing.expect(t, !can_allocate(b, entries[:], 2, []int{1}, .Ordinary))
	entries[0] = {}
	testing.expect(t, can_allocate(b, entries[:], 2, []int{1}, .Ordinary))
}
