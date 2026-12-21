package kernel

import "os:abi"

MEMORY_TEST :: #config(MEMORY_TEST, false)

// Only the diagnostic kernel interrupts a private allocation. Take the
// snapshot on entry to teardown, while the mappings are still inspectable.
when MEMORY_TEST {
	private_attempts: int
	Reclaim :: struct {
		role: ^Reservation,
		before, frames: int,
		tables: [PRIVATE_TABLES]u64,
	}

	audit_private :: proc "contextless" (s: ^Space) -> Reclaim {
		if table(s.user_pd)[PRIVATE_PD] & PRESENT == 0 { return {} }
		r := Reclaim{role=s.reservation, before=free_count, frames=abi.SPACE_TABLES}
		for entry in table(s.leaves)^ { if entry & PRESENT != 0 { r.frames += 1 } }
		pages, count := 0, 0
		for entry, i in table(s.user_pd)[PRIVATE_PD:PRIVATE_PD+PRIVATE_TABLES] {
			if entry & PRESENT == 0 { continue }
			r.tables[i] = entry & ADDRESS
			count += 1
			for slot in table(r.tables[i])^ { if slot & PRESENT != 0 { pages += 1 } }
		}
		r.frames += count+pages
		if r.role == nil || count != 2 || pages != (529 if private_attempts == 2 else 666) ||
		   r.role.limit-r.role.held != r.frames { panic_kernel("private mapping count") }
		return r
	}

	verify_reclaim :: proc "contextless" (r: Reclaim) {
		if r.role == nil { return }
		if free_count != r.before+r.frames || r.role.held != r.role.limit { panic_kernel("frame leak") }
		for pt in r.tables {
			found := 0
			for frame in free_list[r.before:free_count] { if u64(frame) == pt { found += 1 } }
			if found != 1 { panic_kernel("private table leak") }
		}
	}
}
