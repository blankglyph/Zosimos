#+build !freestanding
package kernel

import "core:testing"
import "os:abi"

@(test)
branch_survives_intermediate_close_and_move :: proc(t: ^testing.T) {
	peers: [4]Task
	service, middle, owner, holder := &peers[0], &peers[1], &peers[2], &peers[3]
	root := &service.caps[2]
	root^ = Cap{kind=.Endpoint, target=service, op=19}
	self := Cap{kind=.Receive, target=service}
	testing.expect_value(t, mint_endpoint(service, self, 19, 0), 3)
	testing.expect_value(t, duplicate(owner, &service.caps[3]), 2)
	testing.expect_value(t, duplicate(middle, root), 2)
	testing.expect_value(t, grant_copy(owner, 4, &middle.caps[2]), 0)
	testing.expect_value(t, duplicate(holder, &owner.caps[4]), 2)
	testing.expect_value(t, duplicate(holder, root), 3)
	// Simulate init dropping its temporary copy after a launch.
	reparent(&middle.caps[2], middle.caps[2].parent, peers[:])
	clear_handle(middle, 2)
	testing.expect(t, owner.caps[4].parent == root)
	// Move into that reused slot. The source's descendants must follow it.
	middle.reply_slot = 2
	moved := move_reply(owner, middle, 4, peers[:])
	testing.expect_value(t, moved, abi.HANDLE_COUNT+2)
	testing.expect(t, holder.caps[2].parent == &middle.caps[2] && middle.caps[2].parent == root)
	testing.expect_value(t, revoke_descendants(middle, 2, peers[:]), abi.DENIED)
	testing.expect_value(t, revoke_descendants(owner, 4, peers[:]), abi.DENIED)
	testing.expect(t, has_descendants(&middle.caps[2], peers[:]))
	testing.expect_value(t, revoke_descendants(middle, u64(moved), peers[:]), 0)
	testing.expect(t, holder.caps[2].kind == .Closed && holder.caps[3].kind == .Endpoint)
	testing.expect(t, !has_descendants(&middle.caps[2], peers[:]) && has_descendants(root, peers[:]))
	testing.expect_value(t, revoke_descendants(service, 2, peers[:]), 0)
	testing.expect(t, !has_descendants(root, peers[:]) && root.kind == .Endpoint)
	testing.expect(t, holder.caps[3].kind == .Closed && middle.caps[2].kind == .Closed)
	testing.expect(t, owner.caps[2].kind == .Endpoint && owner.caps[2].parent == &service.caps[3])
	testing.expect_value(t, revoke_descendants(holder, 3, peers[:]), abi.CLOSED)
	testing.expect_value(t, revoke(service, self, 19, peers[:]), 0)
	testing.expect(t, root.kind == .Closed && owner.caps[2].kind == .Closed)
}

@(test)
branch_revocation_preserves_accepted_calls_and_readiness :: proc(t: ^testing.T) {
	a, b, c, d: Peer
	peers := [4]Task{setup_peer(&a)^, setup_peer(&b)^, setup_peer(&c)^, setup_peer(&d)^}
	server, caller, recipient, watcher := &peers[0], &peers[1], &peers[2], &peers[3]
	root := &server.caps[2]
	root^ = Cap{kind=.Endpoint, target=server, reply_cap=true}
	self := Cap{kind=.Receive, target=server}
	testing.expect_value(t, duplicate(caller, root), 2)
	testing.expect_value(t, duplicate(recipient, &caller.caps[2]), 2)
	testing.expect_value(t, duplicate(watcher, &recipient.caps[2]), 2)
	testing.expect_value(t, duplicate(watcher, root), 3)
	testing.expect_value(t, wait_any(watcher, 1<<2, abi.FOREVER), 0)
	testing.expect_value(t, set_ready(server, self, 0, 1), 0)
	// The caller has an accepted request. Its descendant has a queued
	// request on the same method, with a pending offer and a reserved reply.
	server.state = .Receiving
	testing.expect_value(t, call(caller, 2, []u64{2}), 0)
	testing.expect_value(t, call(recipient, 2, []u64{2}), 0)
	testing.expect(t, recipient.reply_slot != 0 && recipient.offer_count == 1)
	testing.expect_value(t, revoke_descendants(server, 2, peers[:]), 0)
	testing.expect(t, server.caller == caller && caller.state == .Calling)
	testing.expect_value(t, accept_endpoint(server), abi.CLOSED)
	testing.expect_value(t, reply(server, abi.NO_SPACE, 0), 0)
	testing.expect(t, int(caller.frame.rax) == abi.NO_SPACE && caller.state == .Ready)
	testing.expect(t, recipient.state == .Ready && int(recipient.frame.rax) == abi.CLOSED &&
	                  recipient.reply_slot == 0 && recipient.offer_count == 0)
	check_events(watcher)
	testing.expect(t, watcher.state == .Ready && watcher.frame.rax == 0 && wait_result(watcher).closed == 1<<2)
	testing.expect_value(t, duplicate(watcher, root), 4)
	testing.expect_value(t, wait_any(watcher, 1<<4, 0), 0)
	testing.expect_value(t, wait_result(watcher).ready, 1<<4)
}

@(test)
generation_checks_cover_full_width_handles :: proc(t: ^testing.T) {
	p: Peer
	task := setup_peer(&p)
	server: Task
	task.caps[2] = Cap{kind=.Endpoint, target=&server}
	task.caps[3] = Cap{kind=.Endpoint, target=&server}
	task.generations[3] = 1<<48
	fresh := u64(handle_at(task, 3))
	testing.expect(t, resolve(task, 3) == nil && resolve(task, fresh) == &task.caps[3])
	testing.expect(t, resolve(task, fresh | (u64(1)<<63)) == nil)
	testing.expect_value(t, call(task, 3), abi.DENIED)
	testing.expect_value(t, call(task, 2, []u64{3}), abi.DENIED)
	testing.expect_value(t, grant_copy(&server, 2, resolve(task, 3)), abi.DENIED)
	testing.expect_value(t, move_reply(task, &server, 3, nil), abi.DENIED)
	testing.expect_value(t, wait_handles(task, abi.HANDLE_COUNT+1, 0, 0), abi.INVALID)
	testing.expect_value(t, wait_handles(task, 1, 0, 2), abi.INVALID)
	list := handle_list(task)
	list[0] = 3
	testing.expect_value(t, wait_handles(task, 1, 0, 0), abi.DENIED)
	list[0], list[1] = fresh, fresh
	testing.expect_value(t, wait_handles(task, 2, 0, 1), abi.INVALID)
	testing.expect_value(t, wait_handles(task, 1, 0, 0), 0)
	testing.expect_value(t, wait_handles(task, 1, 0, 1), 0)
	testing.expect_value(t, wait_result(task).ready, 1<<3)
	task.generations[3] = MAX_GENERATION
	clear_handle(task, 3)
	testing.expect_value(t, empty_slot(task), 4)
	testing.expect(t, resolve(task, 3) == nil && resolve(task, fresh) == nil)

	// Reducing control in place must also retire the old handle.
	server.state = .Ready
	task.caps[4] = Cap{kind=.Control, target=&server}
	wait := make_wait(task, 4)
	testing.expect_value(t, wait, abi.HANDLE_COUNT+4)
	testing.expect(t, resolve(task, 4) == nil)
	testing.expect_value(t, wait_child(task, 4), abi.DENIED)
	list[0] = u64(wait)
	testing.expect_value(t, wait_handles(task, 1, 0, 1), abi.DENIED)
	testing.expect_value(t, revoke_descendants(task, u64(wait), tasks[:]), abi.DENIED)
	clear_handle(task, 4)
	task.generations[4] = MAX_GENERATION
	testing.expect_value(t, empty_slot(task), 4)
	testing.expect_value(t, empty_slot(task, for_wait=true), 5)
	for i in 5..<len(task.caps) { task.generations[i] = MAX_GENERATION }
	testing.expect_value(t, empty_slot(task, for_wait=true), abi.NO_SPACE)
	task.caps[4] = Cap{kind=.Control, target=&server}
	last := u64(handle_at(task, 4))
	testing.expect_value(t, make_wait(task, last), abi.NO_SPACE)
	testing.expect(t, lookup(task, last).kind == .Control)
}
