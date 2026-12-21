package native

import "os:abi"

// Keep the original tokens, not a reference to the wait list or the scratch
// page. A new occupant of the same slot must never inherit an observation.
Events :: struct {
	expired: bool,
	result: abi.Wait_Result,
	handles: [abi.HANDLE_COUNT]int,
}

monotonic_ns :: proc "contextless" () -> int {
	return invoke(abi.SYS_MONOTONIC_NS)
}

observed :: proc "contextless" (events: ^Events, handle: int, mask: u64) -> bool {
	if handle <= 0 { return false }
	slot := abi.slot_of(u64(handle))
	return events.handles[slot] == handle && mask & (u64(1) << uint(slot)) != 0
}

is_ready :: proc "contextless" (events: ^Events, handle: int) -> bool {
	return observed(events, handle, events.result.ready)
}

is_closed :: proc "contextless" (events: ^Events, handle: int) -> bool {
	return observed(events, handle, events.result.closed)
}

wait_snapshot :: proc "contextless" (handles, released: []int, time, mode: int) -> (Events, int) {
	list := handle_list()
	if len(handles) > len(list) || len(released) > len(list)-len(handles) { return {}, abi.INVALID }
	events: Events
	n := 0
	for group in ([2][]int{handles, released}) {
		for handle in group {
			if handle <= 0 { return {}, abi.INVALID }
			events.handles[abi.slot_of(u64(handle))] = handle
			list[n] = u64(handle)
			n += 1
		}
	}
	rc := invoke(abi.SYS_WAIT_ANY, n, time, len(released), mode)
	if rc != 0 { return {}, rc }
	events.result = (cast(^abi.Wait_Result)uintptr(abi.BUFFER + abi.WAIT_RESULT_OFFSET))^
	events.expired = events.result.flags & abi.WAIT_EXPIRED != 0
	return events, 0
}

// Reuse due_ns across unrelated wakeups. Expiry can accompany ready or
// closed endpoints. A release watch observes the last descendant going away.
wait_until :: proc "contextless" (handles: []int, due_ns: int, released: []int = nil) -> (Events, int) {
	return wait_snapshot(handles, released, due_ns, abi.WAIT_ABSOLUTE)
}

wait_events :: proc "contextless" (handles: []int, timeout_ms: int = abi.FOREVER, released: []int = nil) -> (Events, int) {
	return wait_snapshot(handles, released, timeout_ms, abi.WAIT_RELATIVE)
}

// Convenience for clients that treat a closure as failure of the whole set.
// Use wait_events or wait_until if independent bindings can survive a loss.
wait_any :: proc "contextless" (handles: []int, timeout_ms: int = abi.FOREVER, released: []int = nil) -> int {
	events, rc := wait_events(handles, timeout_ms, released)
	if rc != 0 { return rc }
	if events.result.closed != 0 { return abi.CLOSED }
	return int(events.result.ready)
}

// Test only handles from the wait set that produced this mask.
ready :: proc "contextless" (events, handle: int) -> bool {
	return events > 0 && handle > 0 && events & (1 << uint(abi.slot_of(u64(handle)))) != 0
}

set_ready :: proc "contextless" (op: u64, level: bool) -> int {
	return invoke(abi.SYS_SET_READY, abi.SELF, int(op), int(level))
}
