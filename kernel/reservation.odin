package kernel

import "os:abi"

// One non-delegable factory. A reservation outlives the contents of its task
// slot, including an uncollected exit. Never keep a pointer to an old task
// in a grant after teardown. Held frames are free but unavailable to others.
Reservation :: struct {
	key: u64,
	limit, held, slot: int,
}

reservations: [len(tasks)]Reservation
held_frames: int
// The same slot holds control, then the exit wait, across generations.
reserved_slots: u64

// Select a slot without modifying state. A busy role cannot be created again
// in a second slot, even if an earlier free slot exists.
admit :: proc "contextless" (peers: []Task, entries: []Reservation, key, pages: u64, available: int) -> int {
	if (key == 0) != (pages == 0) || pages > u64(len(free_list)) ||
	   (key != 0 && pages < abi.LAUNCH_FRAMES) { return abi.INVALID }
	slot := -1
	for r, i in entries {
		if key != 0 && r.key == key {
			if peers[i].state != .Free { return abi.BUSY }
			if int(pages) != r.limit { return abi.INVALID }
			return i
		}
		if slot < 0 && r.key == 0 && peers[i].state == .Free { slot = i }
	}
	if slot < 0 || available < max(abi.SPACE_TABLES, int(pages)) { return abi.NO_SPACE }
	return slot
}

retire_reservation :: proc "contextless" (cap: Cap, key: u64) -> int {
	if cap.kind != .Factory { return abi.DENIED }
	if key == 0 { return abi.INVALID }
	for &r, i in reservations {
		if r.key != key { continue }
		if tasks[i].state != .Free { return abi.BUSY }
		held_frames -= r.held
		reserved_slots &~= u64(1) << uint(r.slot)
		r = {}
		return 0
	}
	return abi.NOT_FOUND
}

available_frames :: proc "contextless" (s: ^Space) -> int {
	if s.reservation != nil { return s.reservation.held }
	return free_count - held_frames
}

private_frame :: proc "contextless" (s: ^Space) -> u64 {
	if r := s.reservation; r != nil {
		if r.held == 0 { return 0 }
		r.held -= 1
		held_frames -= 1
	}
	return alloc()
}
