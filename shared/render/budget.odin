package render

import "os:abi"
import "os:protocol"

// Private session policy. Keep charges with different retirement events
// separate, even for one owner. Only the trusted controller chooses a
// protected class. Neither window names nor clients select allowances.
Resource :: enum { Records, Windows, Sessions, Tasks, Routes, Handles, Requests, Builds, Grants, Objects, Frames }
Resources :: [Resource]int
Capacity_Class :: enum { Ordinary, Control, Restore, Recovery }
Limits :: struct {
	session, client: Resources,
	control, restore, recovery: Resources,
}
// Local to one ledger lifetime. Never accept receipts from clients.
Receipt :: struct { owner, serial: u64 }
Charge :: struct {
	receipt: Receipt,
	class: Capacity_Class,
	cost: Resources,
}
Capacity :: struct {
	limits: Limits,
	charges: []Charge,
	last: u64,
}
Refusal_Scope :: enum { None, Invalid, Session, Client, Protected, Exhausted }
Refusal :: struct {
	scope: Refusal_Scope,
	resource: Resource,
}

// Subtract rather than summing untrusted sizes. All intermediate balances
// are private to the admission check until the entire set fits.
debit :: proc "contextless" (left: ^Resources, cost: Resources, scope: Refusal_Scope) -> Refusal {
	for i in 0..<len(cost) {
		r := Resource(i)
		if cost[r] < 0 || left[r] < 0 { return {.Invalid,r} }
		if cost[r] > left[r] { return {scope,r} }
		left[r] -= cost[r]
	}
	return {}
}

// One controller serializes admission, outside input and paint dispatch.
// Reserve bookkeeping space too. A fully occupied ordinary pool must
// still leave slots for input, session return and service replacement.
reserve_capacity :: proc "contextless" (c: ^Capacity, owner: u64, class: Capacity_Class,
                                        costs: []Resources, receipts: []Receipt) -> Refusal {
	n := len(costs)
	if owner == 0 || class < .Ordinary || class > .Recovery || n == 0 || n != len(receipts) ||
	   c.limits.session[.Records] > len(c.charges) { return {.Invalid,.Records} }
	if u64(n) > max(u64)-c.last { return {.Exhausted,.Records} }
	left, client := c.limits.session, c.limits.client
	for minimum in ([3]Resources{c.limits.control,c.limits.restore,c.limits.recovery}) {
		if err := debit(&left,minimum,.Invalid); err != {} { return err }
	}
	// Protected operations spend only their own pre-funded allowance.
	// Ordinary work shares the surplus within a stable owner's limits.
	scope := Refusal_Scope.Session
	switch class {
	case .Ordinary:
	case .Control: left, scope = c.limits.control, .Protected
	case .Restore: left, scope = c.limits.restore, .Protected
	case .Recovery: left, scope = c.limits.recovery, .Protected
	}
	free := 0
	for &a in c.charges {
		if a.receipt == {} { free += 1; continue }
		if a.class != class { continue }
		if err := debit(&left,a.cost,scope); err != {} { return err }
		if class == .Ordinary && a.receipt.owner == owner {
			if err := debit(&client,a.cost,.Client); err != {} { return err }
		}
	}
	for cost in costs {
		if cost == {} || cost[.Records] != 0 { return {.Invalid,.Records} }
		need := cost
		need[.Records] = 1
		if err := debit(&left,need,scope); err != {} { return err }
		if class == .Ordinary {
			if err := debit(&client,need,.Client); err != {} { return err }
		}
	}
	if free < n { return {.Invalid,.Records} }
	at := 0
	for &a in c.charges {
		if a.receipt != {} { continue }
		c.last += 1
		a = {{owner,c.last},class,costs[at]}
		a.cost[.Records] = 1
		receipts[at] = a.receipt
		at += 1
		if at == n { break }
	}
	return {}
}

// Call only after cancellation of a provisional hold or confirmed resource
// retirement. An old receipt cannot refund a replacement in the same slot.
release_capacity :: proc "contextless" (c: ^Capacity, receipt: Receipt) -> bool {
	if receipt.owner == 0 || receipt.serial == 0 { return false }
	for &a in c.charges {
		if a.receipt == receipt {
			a = {}
			return true
		}
	}
	return false
}

Buffer_Account :: struct {
	charge: Receipt,
	object, pages: int,
	lease: protocol.Frame_Lease,
}

// Match the object store's per-allocation rounding, including leaf tables.
buffer_frames :: proc "contextless" (pages: int) -> int {
	if pages <= 0 || pages > abi.RAM_LIMIT/abi.PAGE { return 0 }
	return pages + abi.private_tables(pages)
}

// Fill one independently refundable charge per image. A caller can
// include other costs in the same reserve_capacity transaction.
buffer_costs :: proc "contextless" (pages: []int, max_pages: int, costs: []Resources) -> bool {
	if len(pages) == 0 || len(pages) != len(costs) { return false }
	for n, i in pages {
		frames := buffer_frames(n)
		if n > max_pages || frames == 0 { return false }
		costs[i] = #partial Resources{.Objects=1,.Frames=frames}
	}
	return true
}
