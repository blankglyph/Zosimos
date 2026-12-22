package drivers

import "os:abi"

// A group, its current owner session and each driver's instance have
// independent lifetimes. These names are observations, never capabilities.
Binding :: struct {
	group, owner, driver: u64,
	device: abi.PCI_Lifetime,
}
Observation :: struct {
	binding: Binding,
	grant: abi.PCI_Grant_State,
	ready: bool, // The service also completed its protocol check.
}
Driver_Watch :: struct {
	binding: Binding,
	exit: abi.Completion_Kind,
	acknowledged, owner_lost: bool,
}
Coordinator :: struct {
	session, serial: u64,
	online: bool,
	pending: Review,
}
Review :: struct {
	session, serial: u64,
	observation: Observation,
	exit: abi.Completion_Kind,
}
Disposition :: enum int { Hold, Keep, Offline }
#assert(size_of(Review) <= size_of(abi.Payload))
#assert(offset_of(abi.Message, bytes)%align_of(Review) == 0)

// The caller retains the one-use control/wait capabilities and the full
// completion. A coordinator receives only the facts needed for review.
start_coordinator :: proc "contextless" (c: ^Coordinator, max_starts: u64) -> bool {
	if c.online || c.session >= max_starts { return false }
	c.session += 1
	c.serial, c.online, c.pending = 0, true, {}
	return true
}

lose_coordinator :: proc "contextless" (c: ^Coordinator, session: u64) {
	if session == c.session { c.online, c.pending = false, {} }
}

// Block reconciliation for all grants under this owner session, including
// several groups sharing a supervised lifetime. Never clear pending exits.
lose_owner :: proc "contextless" (watches: []Driver_Watch, owner: u64) {
	for &w in watches {
		if owner != 0 && w.binding.owner == owner { w.owner_lost = true }
	}
}

retain_exit :: proc "contextless" (w: ^Driver_Watch, binding: Binding, kind: abi.Completion_Kind) -> bool {
	if binding != w.binding || !valid_binding(binding) || w.exit != .None || kind == .None { return false }
	w.exit = kind
	return true
}

valid_binding :: proc "contextless" (b: Binding) -> bool {
	return b.group != 0 && b.owner != 0 && b.driver != 0 && b.device != 0
}

// One reconciliation at a time, independent of ordinary device traffic.
// Observe again after any change. No reply can grant or reset hardware.
begin_review :: proc "contextless" (c: ^Coordinator, w: ^Driver_Watch, observed: Observation) -> Review {
	c.pending = {}
	if !c.online || c.serial == max(u64) || !valid_binding(w.binding) ||
	   w.owner_lost || w.acknowledged || w.binding != observed.binding { return {} }
	c.serial += 1
	c.pending = {c.session, c.serial, observed, w.exit}
	return c.pending
}

reconcile :: proc "contextless" (r: Review) -> Disposition {
	o := r.observation
	if r.session == 0 || r.serial == 0 || !valid_binding(o.binding) { return .Hold }
	if o.grant == .Active && o.ready && r.exit == .None { return .Keep }
	if o.grant == .Quarantined && !o.ready &&
	   (r.exit == .Terminated || r.exit == .Faulted || r.exit == .Exited) { return .Offline }
	return .Hold
}

// Consume a result only through the reply to the private request that
// supplied r. A repeated, raced or stale result cannot retire a completion.
finish_review :: proc "contextless" (c: ^Coordinator, w: ^Driver_Watch, r: Review,
                                    current: Observation, answer: Disposition) -> bool {
	if !c.online || r.serial == 0 || c.pending != r { return false }
	c.pending = {}
	if w.owner_lost || w.acknowledged || w.binding != current.binding ||
	   r.observation != current || r.exit != w.exit || answer == .Hold || answer != reconcile(r) { return false }
	if answer == .Offline { w.acknowledged = true }
	return true
}

// Test-only private methods. Only the coordinator receives REVIEW.
REVIEW :: 0x534701
PROBE_PROGRESS :: 0x534702
PROBE_RECOVERED :: 0x534703
