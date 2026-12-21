#+build !freestanding
package kernel

import "core:testing"
import "os:abi"

@(test)
wait_requires_started_ordinary_child :: proc(t: ^testing.T) {
	p: Peer
	parent := setup_peer(&p)
	child: Task
	parent.caps[4] = Cap{kind=.Control, target=&child}
	child.state = .Building
	testing.expect_value(t, make_wait(parent, 4), abi.DENIED)
	child.state = .Ready
	child.critical = true
	testing.expect_value(t, make_wait(parent, 4), abi.DENIED)
	child.critical = false
	child.state = .Exited
	child.completion.kind = .Exited
	wait := make_wait(parent, 4)
	testing.expect(t, wait > 0 && wait != 4)
	testing.expect_value(t, make_wait(parent, 4), abi.DENIED)
	testing.expect_value(t, wait_child(parent, 4), abi.DENIED)
	testing.expect_value(t, wait_child(parent, u64(wait)), 0)
	testing.expect_value(t, wait_child(parent, 4), abi.DENIED)
}

// Use real kernel message lookup with a single host-backed, aligned leaf.
Peer :: struct #align(4096) {
	page: Page,
	leaves: Table,
	task: Task,
}

setup_peer :: proc(p: ^Peer) -> ^Task {
	p.leaves[(abi.BUFFER-abi.USER_BASE)>>12] = u64(uintptr(&p.page))
	p.task.space.leaves = u64(uintptr(&p.leaves))
	p.task.state = .Ready
	return &p.task
}

@(test)
operation_is_an_opaque_word :: proc(t: ^testing.T) {
	a, b: Peer
	client, server := setup_peer(&a), setup_peer(&b)
	source := Cap{kind=.Receive, target=server}
	// A full table must not prevent an ordinary reply, even for method 3.
	for &entry in client.caps[3:] { entry.kind = .Port }
	ops := [3]u64{0, 3, 0x8000_0000_0000_0003}
	for op in ops {
		client.caps[2] = {}
		testing.expect_value(t, grant(client, 2, source, op, false), 0)
		server.state = .Receiving
		message(client).op = op ~ (u64(1)<<63)
		testing.expect_value(t, call(client, 2), abi.DENIED)
		testing.expect(t, server.state == .Receiving && server.caller == nil)
		message(client).op = op
		testing.expect_value(t, call(client, 2), 0)
		testing.expect(t, server.caller == client && message(server).op == op)
		server.caps[4] = Cap{kind=.Wait}
		testing.expect_value(t, reply(server, 0, 4), abi.DENIED)
		testing.expect(t, server.caps[4].kind == .Wait && server.caller == client)
		testing.expect_value(t, reply(server, 7, 0), 0)
		testing.expect(t, client.state == .Ready && client.frame.rax == 7)
	}
}

@(test)
reply_reservation_and_transfer :: proc(t: ^testing.T) {
	a, b: Peer
	client, server := setup_peer(&a), setup_peer(&b)
	child: Task
	source := Cap{kind=.Control, target=server}
	testing.expect_value(t, grant(client, 2, source, 99, true), 0)
	message(client).op = 99
	server.state = .Receiving
	for &entry in client.caps[3:] { entry.kind = .Port }
	testing.expect_value(t, call(client, 2), abi.NO_SPACE)
	testing.expect(t, client.state == .Ready && server.state == .Receiving && server.caller == nil)

	client.caps[9] = {}
	testing.expect_value(t, call(client, 2), 0)
	testing.expect_value(t, client.reply_slot, 9)
	testing.expect_value(t, reply(server, abi.INVALID, 0), 0)
	testing.expect(t, client.reply_slot == 0 && client.caps[9].kind == .Empty)

	server.state = .Receiving
	testing.expect_value(t, call(client, 2), 0)
	child.state = .Ready
	server.caps[5] = Cap{kind=.Control, target=&child}
	testing.expect_value(t, reply(server, 0, 5), abi.DENIED)
	wait := u64(make_wait(server, 5))
	testing.expect_value(t, reply(server, 0, 5), abi.DENIED)
	testing.expect_value(t, reply(server, 9, 0), abi.INVALID)
	testing.expect_value(t, reply(server, abi.INVALID, wait), abi.INVALID)
	message(server).length = len(abi.Payload)+1
	testing.expect_value(t, reply(server, 0, wait), abi.INVALID)
	testing.expect(t, server.caller == client && server.caps[5].kind == .Wait)
	testing.expect(t, client.state == .Calling && client.caps[9].kind == .Empty)
	message(server).length = 0
	testing.expect_value(t, reply(server, 0, wait), 0)
	testing.expect(t, server.caps[5].kind == .Empty && server.caller == nil)
	testing.expect(t, client.reply_slot == 0 && client.frame.rax == 9)
	testing.expect(t, client.caps[9].kind == .Wait && client.caps[9].target == &child)
	testing.expect_value(t, reply(server, 0, 0), abi.INVALID)
}

@(test)
tickets_are_local_to_one_receiver_and_survive_wrap :: proc(t: ^testing.T) {
	// An accepted caller can still be blocked, and the server can itself
	// be queued on another service. Neither is a pending call to this server.
	server, other: Task
	peers: [7]Task
	server.last_ticket = max(u64)-1
	server.peer, server.state, server.call_ticket = &other, .Calling, 11
	peers[0] = {state=.Calling, peer=&server, call_ticket=next_ticket(&server, peers[:])}
	testing.expect(t, peers[0].call_ticket == max(u64) && pending_client(&server, peers[:]) == &peers[0])
	peers[1] = {state=.Calling, peer=&other, call_ticket=4}
	peers[2] = {state=.Calling, peer=&server}
	server.caller = &peers[2]
	peers[3] = {state=.Exited, peer=&server, call_ticket=2}
	peers[4] = {state=.Calling, peer=&server, call_ticket=97}
	peers[5] = {state=.Calling, peer=&server, call_ticket=7}
	peers[6] = {state=.Calling, peer=&server, call_ticket=next_ticket(&server, peers[:])}
	testing.expect(t, server.last_ticket == 4 && server.call_ticket == 11)
	testing.expect(t, peers[1].call_ticket == 4 && pending_client(&other, peers[:]) == &peers[1])
	testing.expect(t, peers[2].call_ticket == 0 && server.caller == &peers[2])
	for index, i in ([4]int{5, 4, 0, 6}) {
		testing.expect(t, peers[index].call_ticket == u64(i+1))
		testing.expect(t, pending_client(&server, peers[:]) == &peers[index])
		wake(&peers[index], abi.CLOSED)
		testing.expect(t, peers[index].call_ticket == 0)
	}
	testing.expect(t, pending_client(&server, peers[:]) == nil)
	server.last_ticket = max(u64)
	testing.expect_value(t, next_ticket(&server, peers[:]), u64(1))
}

@(test)
queue_cancellation_exit_and_slot_reuse :: proc(t: ^testing.T) {
	a, b, c: Peer
	peers := [3]Task{setup_peer(&a)^, setup_peer(&b)^, setup_peer(&c)^}
	first, second, server := &peers[0], &peers[1], &peers[2]
	self := Cap{kind=.Receive, target=server}
	for &p, i in peers[:2] {
		p.caps[2] = {kind=.Endpoint, target=server, op=u64(i+1), reply_cap=true}
		message(&p).op = u64(i+1)
		testing.expect_value(t, call(&p, 2), 0)
	}
	testing.expect(t, pending_client(server, peers[:]) == first)
	testing.expect_value(t, revoke(server, self, 1, peers[:]), 0)
	testing.expect(t, first.call_ticket == 0 && first.reply_slot == 0 && int(first.frame.rax) == abi.CLOSED)
	testing.expect(t, pending_client(server, peers[:]) == second)
	// A reused slot cannot recover the former occupant's place.
	notify_exit(first, {}, peers[:])
	testing.expect(t, first.state == .Free)
	first^ = setup_peer(&a)^
	first.caps[2] = {kind=.Endpoint, target=server, op=3}
	message(first).op = 3
	testing.expect_value(t, call(first, 2), 0)
	testing.expect(t, pending_client(server, peers[:]) == second)
	notify_exit(second, {}, peers[:])
	testing.expect(t, pending_client(server, peers[:]) == first)
	notify_exit(server, {}, peers[:])
	testing.expect(t, first.state == .Ready && first.call_ticket == 0 && int(first.frame.rax) == abi.CLOSED)
	testing.expect(t, server.state == .Free && server.last_ticket == 0)
}

@(test)
only_valid_queued_calls_take_tickets :: proc(t: ^testing.T) {
	a, b: Peer
	client, service := setup_peer(&a), setup_peer(&b)
	client.caps[2] = {kind=.Endpoint, target=service, op=7, reply_cap=true}
	service.last_ticket = 9
	testing.expect_value(t, call(client, 2), abi.DENIED)
	message(client).op = 7
	testing.expect_value(t, call(client, 2, nil, abi.REPLY_VALUE), abi.DENIED)
	testing.expect_value(t, call(client, 2, []u64{5}), abi.DENIED)
	for &cap in client.caps[3:] { cap.kind = .Port }
	testing.expect_value(t, call(client, 2), abi.NO_SPACE)
	testing.expect(t, service.last_ticket == 9 && client.call_ticket == 0 && client.state == .Ready)
	client.caps[3] = {}
	service.state = .Receiving
	testing.expect_value(t, call(client, 2), 0)
	testing.expect(t, service.caller == client && service.last_ticket == 9 && client.call_ticket == 0)
	testing.expect_value(t, reply(service, abi.INVALID, 0), 0)
	message(client).op = 7
	testing.expect_value(t, call(client, 2), 0)
	testing.expect(t, service.last_ticket == 10 && client.call_ticket == 10)
}
