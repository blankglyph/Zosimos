package render

import "os:abi"
import "os:protocol"

// Private controller accounting for protected CPU images. The controller
// supplies a stable owner across that client's windows and chooses the
// admission class. Clients never supply their own allowance or class.
Buffer_Cost :: struct { objects, frames: int }
Buffer_Budget :: struct {
	session, client, reserve: Buffer_Cost,
	max_pages: int,
}
Buffer_Account :: struct {
	owner: u64,
	object, pages: int,
	lease: protocol.Frame_Lease,
}
Buffer_Class :: enum { Ordinary, Recovery }

// Match the object store's per-allocation rounding, including leaf tables.
// Check the bound before adding the rounding adjustment.
buffer_frames :: proc "contextless" (pages: int) -> int {
	if pages <= 0 || pages > abi.RAM_LIMIT/abi.PAGE { return 0 }
	return pages + abi.private_tables(pages)
}

spend :: proc "contextless" (left: ^Buffer_Cost, objects, frames: int) -> bool {
	if objects < 0 || frames < 0 || objects > left.objects || frames > left.frames { return false }
	left.objects -= objects
	left.frames -= frames
	return true
}

// Run under one controller owner before allocating any part of a new set.
// The ledger includes both generations until the last read is withdrawn
// and destruction succeeds. A timeout or a dead producer refunds nothing.
can_allocate :: proc "contextless" (budget: Buffer_Budget, accounts: []Buffer_Account, owner: u64,
                                   pages: []int, class: Buffer_Class) -> bool {
	if owner == 0 || len(pages) == 0 || budget.session.objects > len(accounts) { return false }
	session, client := budget.session, budget.client
	if !spend(&session, budget.reserve.objects, budget.reserve.frames) { return false }
	if class == .Recovery { session = budget.session }
	for a in accounts {
		if a.object == 0 { continue }
		cost := buffer_frames(a.pages)
		if cost == 0 || !spend(&session, 1, cost) { return false }
		if a.owner == owner && !spend(&client, 1, cost) { return false }
	}
	for n in pages {
		cost := buffer_frames(n)
		if cost == 0 || n > budget.max_pages ||
		   !spend(&session, 1, cost) || !spend(&client, 1, cost) { return false }
	}
	return true
}
