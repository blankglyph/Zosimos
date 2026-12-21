package kernel

import "os:abi"

// Derive only from construction authority. A wait right can never be
// upgraded, and the target cannot exit before this allocation succeeds.
task_access :: proc "contextless" (owner: ^Task, source: Cap, rights: u64) -> int {
	if source.kind != .Control || source.target.state != .Building { return abi.DENIED }
	if rights == 0 || rights &~ u64(abi.INSPECT | abi.TERMINATE) != 0 { return abi.INVALID }
	slot := empty_slot(owner)
	if slot < 0 { return slot }
	owner.caps[slot] = Cap{kind=.Task_Access, target=source.target, op=rights}
	return handle_at(owner, u64(slot))
}

check_task_access :: proc "contextless" (cap: Cap, right: u64) -> int {
	if cap.kind == .Closed { return abi.CLOSED }
	if cap.kind != .Task_Access || cap.op & right == 0 { return abi.DENIED }
	if cap.target.critical || cap.target.state == .Building { return abi.DENIED }
	if cap.target.state == .Free || cap.target.state == .Exited { return abi.CLOSED }
	return 0
}

inspect_task :: proc "contextless" (cap: Cap) -> int {
	if rc := check_task_access(cap, abi.INSPECT); rc != 0 { return rc }
	return abi.RUNNABLE if cap.target.state == .Ready else abi.BLOCKED
}

can_terminate :: proc "contextless" (caller: ^Task, cap: Cap) -> int {
	if rc := check_task_access(cap, abi.TERMINATE); rc != 0 { return rc }
	if cap.target == caller { return abi.DENIED }
	when abi.BULK {
		// Prevent forced reclamation in the middle of an accepted loan.
		// Init supplies no termination grant for these synchronous senders.
		for &loan in loans {
			if loan.writer.space == &cap.target.space { return abi.BUSY }
		}
	}
	return 0
}
