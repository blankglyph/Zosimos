package kernel

import "os:abi"

// Parent links point only into stable task tables. Each copy is a new branch.
// Moves preserve the branch, and closing an intermediate holder splices it out.
check_endpoint :: proc "contextless" (source: ^Cap) -> int {
	if source == nil { return abi.DENIED }
	if source.kind == .Closed { return abi.CLOSED }
	if source.kind != .Endpoint { return abi.DENIED }
	return 0
}

derive :: proc "contextless" (dest, source: ^Cap) {
	dest^ = source^
	dest.parent = source
}

duplicate :: proc "contextless" (task: ^Task, source: ^Cap) -> int {
	if rc := check_endpoint(source); rc != 0 { return rc }
	slot := empty_slot(task)
	if slot < 0 { return slot }
	derive(&task.caps[slot], source)
	return handle_at(task, u64(slot))
}

mint_endpoint :: proc "contextless" (task: ^Task, source: Cap, op, reply_cap: u64) -> int {
	if source.kind != .Receive || source.target != task { return abi.DENIED }
	if reply_cap > 1 { return abi.INVALID }
	slot := empty_slot(task)
	if slot < 0 { return slot }
	task.caps[slot] = Cap{kind=.Endpoint, target=task, op=op, reply_cap=reply_cap != 0}
	return handle_at(task, u64(slot))
}

// Check again at acceptance. A third party may revoke a pending offer.
pending_offer :: proc "contextless" (server: ^Task) -> (^Cap, int) {
	if server.abandoned { return nil, abi.CLOSED }
	client := server.caller
	if client == nil { return nil, abi.INVALID }
	if pending_request(client, server) != nil || client.offer_count == 0 { return nil, abi.NOT_FOUND }
	source := resolve(client, client.offers[0])
	return source, check_endpoint(source)
}

consume_offer :: proc "contextless" (client: ^Task) {
	client.offer_count -= 1
	for i in 0..<client.offer_count { client.offers[i] = client.offers[i+1] }
}

// A receiver may recognize its own methods without copying a capability
// or learning the identity of another service. The offer is proof only
// at acceptance. A method number in an ordinary message is never proof.
accept_local :: proc "contextless" (server: ^Task, expected: u64, method: ^u64) -> int {
	if expected != abi.REPLY_VALUE && expected != abi.REPLY_HANDLE { return abi.INVALID }
	source, rc := pending_offer(server)
	if rc != 0 { return rc }
	if source.target != server || source.reply_cap != (expected == abi.REPLY_HANDLE) { return abi.DENIED }
	method^ = source.op
	consume_offer(server.caller)
	return 0
}

accept_endpoint :: proc "contextless" (server: ^Task, op: u64 = 0, expected: u64 = 0) -> int {
	source, rc := pending_offer(server)
	if rc != 0 { return rc }
	// A typed acceptance checks both the method and reply kind without
	// calling the endpoint. A mismatch leaves the next offer untouched.
	if expected > abi.REPLY_HANDLE || (expected == 0 && op != 0) { return abi.INVALID }
	if expected != 0 {
		if source.op != op || source.reply_cap != (expected == abi.REPLY_HANDLE) { return abi.DENIED }
	}
	handle := duplicate(server, source)
	if handle >= 0 { consume_offer(server.caller) }
	return handle
}

reparent :: proc "contextless" (old, replacement: ^Cap, peers: []Task) {
	for &owner in peers {
		for &cap in owner.caps {
			if cap.parent == old { cap.parent = replacement }
		}
	}
}

has_descendants :: proc "contextless" (root: ^Cap, peers: []Task) -> bool {
	for &owner in peers {
		for &cap in owner.caps {
			if cap.parent == root { return true }
		}
	}
	return false
}

// Called only after validating the reply and its reserved destination.
move_reply :: proc "contextless" (server, client: ^Task, handle: u64, peers: []Task, slot: int = 0) -> int {
	source := resolve(server, handle)
	if source == nil { return abi.DENIED }
	if source.kind == .Closed { return abi.CLOSED }
	if source.kind != .Endpoint && source.kind != .Wait { return abi.DENIED }
	if source.kind == .Wait && (source.target == client || source.shell_stop) { return abi.DENIED }
	index := slot if slot != 0 else client.reply_slot
	dest := &client.caps[index]
	dest^ = source^
	if source.kind == .Endpoint { reparent(source, dest, peers) }
	clear_handle(server, abi.slot_of(handle))
	return handle_at(client, u64(index))
}

grant_slot_available :: proc "contextless" (child: ^Task, slot: u64) -> bool {
	return slot > abi.SELF && slot < len(child.caps) && slot != u64(child.irq_slot) && child.caps[slot].kind == .Empty
}

grant_copy :: proc "contextless" (child: ^Task, slot: u64, source: ^Cap) -> int {
	if !grant_slot_available(child, slot) { return abi.INVALID }
	if rc := check_endpoint(source); rc != 0 { return rc }
	derive(&child.caps[slot], source)
	return 0
}

// Method revocation and server death invalidate complete trees. No live
// descendants can remain attached to a slot invalidated this way.
invalidate :: proc "contextless" (owner, server: ^Task, op: u64, all: bool) {
	for &cap in owner.caps {
		if cap.target == server && ((cap.kind == .Endpoint && (all || cap.op == op)) || (all && cap.kind == .Task_Access)) {
			cap = Cap{kind=.Closed}
		}
	}
}

// Only the exact slot used to queue a call matters. Once accepted, a call
// still belongs to the server, which must reply even after revocation.
cancel_revoked_call :: proc "contextless" (task: ^Task) {
	check_request(task)
	if task.state == .Calling && task.peer.caller != task && task.caps[task.call_slot].kind == .Closed {
		wake(task, abi.CLOSED)
	}
}

revoke :: proc "contextless" (task: ^Task, source: Cap, op: u64, peers: []Task) -> int {
	if source.kind != .Receive || source.target != task { return abi.DENIED }
	for &other in peers {
		invalidate(&other, task, op, false)
		cancel_revoked_call(&other)
	}
	return set_ready(task, source, op, 0)
}

revoke_descendants :: proc "contextless" (task: ^Task, handle: u64, peers: []Task) -> int {
	root := resolve(task, handle)
	if rc := check_endpoint(root); rc != 0 { return rc }
	// Discover the whole subtree before breaking any links. Each parent
	// predates its child, and the live forest is bounded by the task tables.
	remove: [len(tasks)]u64
	for &owner, i in peers {
		for &cap, j in owner.caps {
			for ancestor := cap.parent; ancestor != nil; ancestor = ancestor.parent {
				if ancestor == root {
					remove[i] |= u64(1) << uint(j)
					break
				}
			}
		}
	}
	for &owner, i in peers {
		if remove[i] == 0 { continue }
		for &cap, j in owner.caps {
			if remove[i] & (u64(1) << uint(j)) != 0 { cap = Cap{kind=.Closed} }
		}
		cancel_revoked_call(&owner)
	}
	return 0
}

// A read-only startup label must never resolve to a later occupant.
startup_handle :: proc "contextless" (task: ^Task, slot: u64) -> int {
	// Revoked endpoints still have a slot the holder needs to close.
	if slot >= len(task.caps) || task.startup_slots & (u64(1) << uint(slot)) == 0 { return abi.CLOSED }
	return handle_at(task, slot)
}

clear_handle :: proc "contextless" (task: ^Task, slot: u64) {
	task.startup_slots &~= u64(1) << uint(slot)
	task.caps[slot] = {}
	// empty_slot permanently skips a slot past its last positive generation.
	task.generations[slot] += 1
	check_request(task)
}

close_handle :: proc "contextless" (task: ^Task, handle: u64) -> int {
	cap := resolve(task, handle)
	if cap == nil || cap.kind == .Empty || cap.kind == .Receive { return abi.DENIED }
	if cap.kind == .Request { drop_request(task, abi.slot_of(handle)); return 0 }
	if cap.kind == .Device_IRQ { disable_irq(&devices[cap.op]) }
	if cap.kind == .Interrupt {
		serial_mask(true)
		serial_pending = false
	}
	// Only an unstarted child needs its address space torn down here.
	if cap.kind == .Control && cap.target.state == .Building {
		child := cap.target
		when ODIN_OS == .Freestanding { detach(child) }
		for &peer in tasks { invalidate(&peer, child, 0, true) }
		destroy_space(&child.space)
		child^ = {}
	}
	release_slot(task, abi.slot_of(handle))
	return 0
}

// Closing Control or Wait abandons the completion. A running child
// continues independently. Uncollected replies also use this path.
release_slot :: proc "contextless" (task: ^Task, slot: u64) {
	cap := &task.caps[slot]
	if cap.kind == .Endpoint { reparent(cap, cap.parent, tasks[:]) }
	if (cap.kind == .Wait || cap.kind == .Control) && cap.target.state == .Exited {
		cap.target^ = {}
	}
	clear_handle(task, slot)
}
