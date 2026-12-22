package drivers

import "os:abi"

// Private user-space preparation for one elective shared reset. The caller
// supplies an authoritative, complete impact set and authenticated replies.
// This code cannot discover the scope or authorize a hardware operation.
Reset_Peer :: struct {
	function: abi.PCI_Lifetime,
	owner, grant: u64,
	failed: bool,
}
Reset_Scope :: struct {
	target: abi.PCI_Lifetime,
	method, revision: u64, // Changes to authority or dependencies invalidate the review.
	count: int,
	peers: [16]Reset_Peer,
}
Reset_Phase :: enum { Idle, Preparing, Cancelled, Issued, Retiring, Uncertain }
Reset_Review :: struct {
	scope: Reset_Scope,
	attempt: u64, // Monotonic within one supervisor session.
	started, deadline: int,
	held, settled: u16,
	phase: Reset_Phase,
}

begin_reset :: proc "contextless" (r: ^Reset_Review, scope: ^Reset_Scope, now, deadline: int) -> u64 {
	if r.phase != .Idle || r.attempt == max(u64) || now < 0 || deadline <= now ||
	   scope.target == 0 || scope.method == 0 || scope.revision == 0 ||
	   scope.count < 2 || scope.count > len(scope.peers) { return 0 }
	found := false
	for peer, i in scope.peers[:scope.count] {
		if peer.function == 0 || peer.owner == 0 || peer.grant == 0 { return 0 }
		for prior in scope.peers[:i] {
			if prior.function == peer.function { return 0 }
		}
		if peer.function == scope.target { found = true }
	}
	if !found { return 0 }
	r^ = {scope=scope^, attempt=r.attempt+1, started=now, deadline=deadline, phase=.Preparing}
	return r.attempt
}

// The supervisor drives this from its deadline even if no reply arrives.
// Cancellation keeps the list of holds for cleanup. A lost result after
// issuance cannot be turned into a clean cancellation.
expire_reset :: proc "contextless" (r: ^Reset_Review, now: int) {
	if now >= r.started && now < r.deadline { return }
	if r.phase == .Preparing { r.phase = .Cancelled }
	else if r.phase == .Issued { r.phase = .Uncertain }
}

cancel_reset :: proc "contextless" (r: ^Reset_Review, attempt: u64) {
	if r.attempt == attempt && r.phase == .Preparing { r.phase = .Cancelled }
}

Reset_Reply :: enum { Refused, Held, Unknown_Write }

// One hold covers the owner's dependent clients for this function. A
// failed driver can never attest to its own containment.
reset_reply :: proc "contextless" (r: ^Reset_Review, attempt: u64, who: Reset_Peer, reply: Reset_Reply, now: int) {
	if attempt != r.attempt || r.phase != .Preparing { return }
	expire_reset(r, now)
	if r.phase != .Preparing { return }
	for peer, i in r.scope.peers[:r.scope.count] {
		if peer != who || peer.failed { continue }
		if reply != .Held { r.phase = .Cancelled }
		else { r.held |= u16(1)<<uint(i) }
		return
	}
}

Reset_Check :: struct {
	held, contained: u16,
	effects_resolved: bool, // Containment cannot settle an uncertain write.
}

// The kernel must independently recheck the scope under an admission
// barrier. The two masks represent still-held services and independently
// contained failed functions, in the original impact order.
issue_reset :: proc "contextless" (r: ^Reset_Review, attempt: u64, current: ^Reset_Scope, check: Reset_Check, now: int) -> bool {
	if attempt != r.attempt || r.phase != .Preparing { return false }
	expire_reset(r, now)
	if r.phase != .Preparing { return false }
	if current^ != r.scope || check.held != r.held || !check.effects_resolved {
		r.phase = .Cancelled
		return false
	}
	for peer, i in r.scope.peers[:r.scope.count] {
		bit := u16(1)<<uint(i)
		if peer.failed {
			if check.contained & bit == 0 { return false }
		} else if check.held & bit == 0 { return false }
	}
	r.phase = .Issued
	return true
}

finish_reset :: proc "contextless" (r: ^Reset_Review, attempt: u64, confirmed: bool, now: int) {
	if attempt != r.attempt || r.phase != .Issued { return }
	expire_reset(r, now)
	if r.phase == .Issued { r.phase = .Retiring if confirmed else .Uncertain }
}

// The supervisor must account for every participant, even a late hold
// whose reply was lost. Report verified release or retirement per original
// binding. An uncertain operation needs separate containment.
settle_reset_peer :: proc "contextless" (r: ^Reset_Review, attempt: u64, peer: Reset_Peer) -> bool {
	if attempt != r.attempt || (r.phase != .Cancelled && r.phase != .Retiring) { return false }
	for participant, i in r.scope.peers[:r.scope.count] {
		if peer != participant { continue }
		r.settled |= u16(1)<<uint(i)
		if u32(r.settled) != (u32(1)<<uint(r.scope.count))-1 { return false }
		r^ = {attempt=attempt}
		return true
	}
	return false
}
