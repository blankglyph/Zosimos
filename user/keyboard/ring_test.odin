#+build !freestanding
package keyboard

import "core:testing"
import "os:protocol"
import "os:virtio"

Event :: virtio.Input_Event
put :: virtio.put

// Feed the same volatile accesses used for DMA from a host-backed ring.
Fixture :: struct {
	used: [1+2*COUNT]u32,
	available: [2+COUNT]u16,
	events: [COUNT]Event,
	notify: u16,
}

fixture :: proc(f: ^Fixture, seen: u16) -> Ring {
	return {used=uintptr(&f.used), avail=uintptr(&f.available), data=uintptr(&f.events),
	        notify=uintptr(&f.notify), seen=seen}
}

@(test)
full_ring_after_prefetch_wraps_once :: proc(t: ^testing.T) {
	f: Fixture
	r := fixture(&f, max(u16)-2)
	batch: protocol.Key_Batch
	for i in 0..<COUNT {
		slot := (int(r.seen)+i)%COUNT
		id := COUNT-1-i
		f.used[1+2*slot], f.used[2+2*slot] = u32(id), size_of(Event)
		f.events[id] = {1, u16(i), 1}
	}
	put(r.used+2, r.seen+COUNT)
	testing.expect_value(t, read_keys(&r, batch.keys[:1]), 1)
	// The prefetched descriptor is posted again. A release fills its
	// place while the other COUNT-1 completions remain unread.
	f.events[COUNT-1] = {1, 14, 0}
	put(r.used+2, r.seen+COUNT)
	testing.expect_value(t, read_keys(&r, batch.keys[1:]), COUNT)
	for key, i in batch.keys[:COUNT] {
		testing.expect(t, key.code == u16(i) && key.value == 1)
	}
	testing.expect(t, batch.keys[COUNT] == protocol.Key{14, 0})
	// Start at 65533 and consume one prefetched key plus one full ring.
	when #config(SHORT_INPUT_RING, false) {
		#assert(COUNT == 32)
		testing.expect(t, r.seen == 30 && f.available[1] == r.seen+COUNT)
	} else {
		#assert(COUNT == 64)
		testing.expect(t, r.seen == 62 && f.available[1] == r.seen+COUNT)
	}
	testing.expect_value(t, read_keys(&r, batch.keys[:]), 0)
}

@(test)
ring_discard_and_invalid_completions :: proc(t: ^testing.T) {
	f: Fixture
	r := fixture(&f, 0)
	keys: [2]protocol.Key
	put(r.used+2, u16(COUNT+1))
	testing.expect_value(t, read_keys(&r, keys[:]), -1)
	put(r.used+2, u16(2))
	f.used[1], f.used[2] = COUNT, size_of(Event)
	testing.expect_value(t, read_keys(&r, keys[:]), -1)
	f.used[1], f.used[2] = 0, 7
	testing.expect_value(t, read_keys(&r, keys[:]), -1)
	testing.expect_value(t, r.seen, 0)
	f.used[2], f.used[3], f.used[4] = size_of(Event), 1, size_of(Event)
	f.events[1] = {1, 14, 0}
	testing.expect_value(t, read_keys(&r, nil), 0)
	testing.expect(t, r.seen == 2 && f.available[1] == COUNT+2)
	testing.expect_value(t, read_keys(&r, keys[:]), 0)
}

@(test)
retry_requires_a_new_f12_press_and_release :: proc(t: ^testing.T) {
	pressed := false
	for k in ([]protocol.Key{{88,0}, {88,2}, {30,1}, {30,0}, {88,0}}) {
		testing.expect(t, !retry_edge(&pressed, k))
	}
	testing.expect(t, !pressed)
	testing.expect(t, !retry_edge(&pressed, {88,1}))
	testing.expect(t, !retry_edge(&pressed, {88,2}))
	testing.expect(t, !retry_edge(&pressed, {88,1}))
	testing.expect(t, !retry_edge(&pressed, {30,0}))
	testing.expect(t, retry_edge(&pressed, {88,0}))
	testing.expect(t, !retry_edge(&pressed, {88,0}) && !pressed)
}

@(test)
local_retry_needs_distinct_fresh_edges_at_both_prompts :: proc(t: ^testing.T) {
	f: Fixture
	r := fixture(&f,0)
	state: Local_Retry
	// A press in a discarded snapshot is still down at the first prompt.
	f.used[1], f.used[2] = 0, size_of(Event)
	f.events[0] = {1,88,1}
	put(r.used+2,u16(1))
	testing.expect(t,read_keys(&r,nil,&state) == 0 && state.f12)
	for key in ([?]protocol.Key{{88,1},{88,2},{88,0},{87,1},{88,1},{88,2}}) {
		testing.expect(t,!local_edge(&state,key,.Ask))
	}
	testing.expect(t,local_edge(&state,{88,0},.Ask))
	state.requested = true
	// No release, repeat, held confirmation, or second F12 can restore.
	for key in ([?]protocol.Key{{87,1},{87,2},{87,0},{88,1},{87,1},{88,0},{87,0},{28,1}}) {
		testing.expect(t,!local_edge(&state,key,.Accept))
	}
	testing.expect(t,local_edge(&state,{87,1},.Accept))
	testing.expect(t,!local_edge(&state,{87,1},.Accept))
	state = {}
	testing.expect(t,!local_edge(&state,{87,1},.Accept))
}
