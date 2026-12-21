#+build !freestanding
package kernel

import "core:testing"
import "os:abi"

@(test)
endpoint_exchange :: proc(t: ^testing.T) {
	a, b: Peer
	client, server := setup_peer(&a), setup_peer(&b)
	client.caps[2].kind, client.caps[3].kind = .Port, .Port
	self := Cap{kind=.Receive, target=client}
	operation := u64(0x8000_0000_0000_0000)
	testing.expect_value(t, mint_endpoint(client, self, operation, 2), abi.INVALID)
	testing.expect_value(t, mint_endpoint(server, self, operation, 1), abi.DENIED)
	testing.expect_value(t, mint_endpoint(client, self, operation, 1), 4)
	original := client.caps[4]
	testing.expect_value(t, mint_endpoint(client, original, 0, 0), abi.DENIED)
	message(client).op = operation
	testing.expect_value(t, call(client, 4), abi.DENIED)
	message(client).op = 0
	testing.expect_value(t, accept_endpoint(server), abi.INVALID)
	client.caps[3] = Cap{kind=.Endpoint, target=server, reply_cap=true}
	server.state = .Receiving
	testing.expect_value(t, call(client, 3, []u64{4}), 0)
	for &slot in server.caps[2:] { slot.kind = .Port }
	testing.expect_value(t, duplicate(server, &client.caps[4]), abi.NO_SPACE)
	testing.expect_value(t, accept_endpoint(server), abi.NO_SPACE)
	testing.expect(t, client.offer_count == 1 && client.offers[0] == 4 && client.caps[4] == original)
	server.caps[10] = {}
	testing.expect_value(t, accept_endpoint(server), 10)
	testing.expect_value(t, accept_endpoint(server), abi.NOT_FOUND)
	derived := original
	derived.parent = &client.caps[4]
	testing.expect(t, client.caps[4] == original && server.caps[10] == derived)
	testing.expect_value(t, reply(server, abi.DENIED, 10), abi.INVALID)
	testing.expect(t, server.caps[10] == derived && server.caller == client)
	testing.expect_value(t, reply(server, 0, 10), 0)
	testing.expect(t, client.frame.rax == 5 && client.caps[5] == derived && server.caps[10].kind == .Empty)
	child: Task
	testing.expect_value(t, grant_copy(&child, 2, &client.caps[4]), 0)
	testing.expect_value(t, grant_copy(&child, 2, &client.caps[3]), abi.INVALID)
	testing.expect(t, child.caps[2] == derived)
	testing.expect_value(t, grant_copy(&child, abi.SELF, &client.caps[4]), abi.INVALID)
	testing.expect_value(t, grant_copy(&child, abi.HANDLE_COUNT, &client.caps[4]), abi.INVALID)
}

@(test)
transfer_rejects_private_authority :: proc(t: ^testing.T) {
	a, b: Peer
	client, server := setup_peer(&a), setup_peer(&b)
	client.caps[3] = Cap{kind=.Endpoint, target=server, reply_cap=true}
	server.state = .Receiving
	for kind in ([]Kind{.Empty, .Receive, .Factory, .Delegate_Port, .Port, .Control, .Frame_Stats, .Wait}) {
		cap := Cap{kind=kind, target=client}
		client.caps[2] = cap
		testing.expect_value(t, call(client, 3, []u64{2}), abi.DENIED)
		testing.expect_value(t, duplicate(client, &cap), abi.DENIED)
		testing.expect_value(t, grant_copy(server, 4, &cap), abi.DENIED)
		testing.expect(t, client.state == .Ready && server.state == .Receiving && client.reply_slot == 0)
	}
	testing.expect_value(t, call(client, 3, []u64{abi.HANDLE_COUNT}), abi.DENIED)
	testing.expect_value(t, call(client, 3), 0)
	for kind in ([]Kind{.Receive, .Factory, .Delegate_Port, .Port, .Control, .Frame_Stats, .Wait}) {
		// The last case attempts to hand the client its own wait right.
		cap := Cap{kind=kind, target=client}
		server.caps[4] = cap
		testing.expect_value(t, reply(server, 0, 4), abi.DENIED)
		testing.expect(t, server.caller == client && server.caps[4] == cap)
	}
	testing.expect_value(t, reply(server, abi.INVALID, 0), 0)
}

@(test)
revocation_reaches_copies_and_pending_offers :: proc(t: ^testing.T) {
	a, b: Peer
	peers := [1]Task{setup_peer(&a)^}
	client, server := &peers[0], setup_peer(&b)
	client.caps[2].kind, client.caps[3].kind = .Port, .Port
	service: Task
	self := Cap{kind=.Receive, target=&service}
	cap := Cap{kind=.Endpoint, target=&service, op=7}
	testing.expect_value(t, duplicate(client, &cap), 4)
	testing.expect_value(t, duplicate(client, &cap), 5)
	client.caps[6] = Cap{kind=.Endpoint, target=&service, op=8}
	server.state = .Receiving
	client.caps[2] = Cap{kind=.Endpoint, target=server}
	testing.expect_value(t, call(client, 2, []u64{4}), 0)
	testing.expect_value(t, revoke(&service, cap, 7, peers[:]), abi.DENIED)
	testing.expect_value(t, set_ready(&service, self, 7, 1), 0)
	testing.expect_value(t, revoke(&service, self, 7, peers[:]), 0)
	testing.expect(t, client.caps[4].kind == .Closed && client.caps[5].kind == .Closed)
	testing.expect(t, client.caps[6].kind == .Endpoint && service.events.count == 0)
	testing.expect_value(t, empty_slot(client), 7)
	testing.expect_value(t, accept_endpoint(server), abi.CLOSED)
	testing.expect_value(t, reply(server, abi.CLOSED, 0), 0)
	testing.expect(t, client.offer_count == 0 && int(client.frame.rax) == abi.CLOSED)
	testing.expect_value(t, call(client, 4), abi.CLOSED)
	// Revoking a method cannot retract an accepted request. Ignoring its
	// offer must leave no pending transfer for the next call.
	client.caps[7] = Cap{kind=.Endpoint, target=server}
	server.state = .Receiving
	testing.expect_value(t, call(client, 7, []u64{6}), 0)
	receiver := Cap{kind=.Receive, target=server}
	testing.expect_value(t, revoke(server, receiver, 0, peers[:]), 0)
	testing.expect(t, client.state == .Calling && server.caller == client && client.caps[7].kind == .Closed)
	testing.expect_value(t, reply(server, 12, 0), 0)
	testing.expect(t, client.offer_count == 0 && client.frame.rax == 12 && client.caps[6].kind == .Endpoint)
	// A queued call to the revoked method must release its reservation.
	client.caps[8] = cap
	client.caps[8].reply_cap = true
	message(client).op = 7
	testing.expect_value(t, call(client, 8, []u64{6}), 0)
	testing.expect_value(t, revoke(&service, self, 7, peers[:]), 0)
	testing.expect(t, client.state == .Ready && client.reply_slot == 0 && client.offer_count == 0 &&
	                  int(client.frame.rax) == abi.CLOSED)
}

@(test)
retain_status_only_for_an_owner :: proc(t: ^testing.T) {
	p: Peer
	peers := [2]Task{setup_peer(&p)^, {}}
	owner, child := &peers[0], &peers[1]
	owner.caps[4] = Cap{kind=.Control, target=child}
	notify_exit(child, abi.Completion{kind=.Exited, exit_code=15}, peers[:])
	testing.expect(t, child.state == .Exited)
	wait := make_wait(owner, 4)
	testing.expect(t, wait > 0 && wait != 4)
	testing.expect_value(t, wait_child(owner, u64(wait)), 0)
	testing.expect_value(t, completion_slot(owner).exit_code, 15)
	testing.expect(t, child.state == .Free)
	child.state = .Ready
	owner.caps[4] = Cap{kind=.Wait, target=child}
	testing.expect_value(t, wait_child(owner, u64(handle_at(owner, 4))), 0)
	notify_exit(child, abi.Completion{kind=.Exited, exit_code=23}, peers[:])
	testing.expect(t, child.state == .Free && owner.state == .Ready && owner.frame.rax == 0)
	testing.expect_value(t, completion_slot(owner).exit_code, 23)
	child.state = .Ready
	owner.caps[4] = Cap{kind=.Endpoint, target=child}
	owner.state, owner.peer, owner.offer_count, owner.reply_slot = .Calling, child, 4, 5
	notify_exit(child, abi.Completion{kind=.Faulted}, peers[:])
	testing.expect(t, child.state == .Free && owner.caps[4].kind == .Closed &&
	                  owner.peer == nil && owner.offer_count == 0 && owner.reply_slot == 0 &&
	                  int(owner.frame.rax) == abi.CLOSED)
}

@(test)
ordered_endpoint_offers :: proc(t: ^testing.T) {
	a, b: Peer
	client, server := setup_peer(&a), setup_peer(&b)
	client.caps[2] = Cap{kind=.Endpoint, target=server, op=2}
	client.caps[3] = Cap{kind=.Endpoint, target=server, op=3}
	client.caps[4].kind = .Port
	client.caps[5] = Cap{kind=.Endpoint, target=server}
	server.state = .Receiving
	testing.expect_value(t, call(client, 5, []u64{3,4}), abi.DENIED)
	testing.expect_value(t, call(client, 5, []u64{3,0,2}), abi.DENIED)
	testing.expect_value(t, call(client, 5, []u64{3,2}, abi.REPLY_HANDLE), abi.DENIED)
	testing.expect(t, client.state == .Ready && server.caller == nil && client.offer_count == 0)
	testing.expect_value(t, call(client, 5, []u64{3,2}, abi.REPLY_VALUE), 0)
	testing.expect_value(t, server.frame.rax, u64(2))
	testing.expect_value(t, accept_endpoint(server), 2)
	testing.expect_value(t, accept_endpoint(server), 3)
	testing.expect(t, server.caps[2].parent == &client.caps[3] && server.caps[3].parent == &client.caps[2])
	testing.expect_value(t, accept_endpoint(server), abi.NOT_FOUND)
	testing.expect_value(t, reply(server, 0, 0), 0)
}

@(test)
startup_slot_reuse :: proc(t: ^testing.T) {
	task, service: Task
	task.startup_slots = 1<<2
	task.caps[2] = Cap{kind=.Endpoint, target=&service}
	invalidate(&task, &service, 0, true)
	testing.expect_value(t, startup_handle(&task, 2), 2)
	testing.expect(t, task.caps[2].kind == .Closed)
	clear_handle(&task, 2)
	replacement := Cap{kind=.Endpoint, target=&service}
	testing.expect_value(t, duplicate(&task, &replacement), abi.HANDLE_COUNT+2)
	testing.expect_value(t, startup_handle(&task, 2), abi.CLOSED)
	testing.expect_value(t, startup_handle(&task, abi.HANDLE_COUNT), abi.CLOSED)
}

@(test)
accept_requires_matching_contract :: proc(t: ^testing.T) {
	client, server: Task
	op := u64(0x8000_0000_0000_0002)
	client.caps[2] = Cap{kind=.Endpoint, target=&client, op=op, reply_cap=true}
	client.offers[0], client.offer_count = 2, 1
	server.caller = &client
	testing.expect_value(t, accept_endpoint(&server, op, 3), abi.INVALID)
	testing.expect_value(t, accept_endpoint(&server, op, 0), abi.INVALID)
	testing.expect_value(t, accept_endpoint(&server, 2, abi.REPLY_HANDLE), abi.DENIED)
	testing.expect_value(t, accept_endpoint(&server, op, abi.REPLY_VALUE), abi.DENIED)
	testing.expect(t, client.offer_count == 1 && empty_slot(&server) == 2)
	testing.expect_value(t, accept_endpoint(&server, op, abi.REPLY_HANDLE), 2)
	testing.expect(t, server.caps[2].parent == &client.caps[2] && client.offer_count == 0)
}

@(test)
accept_local_authenticates_receiver_without_allocating :: proc(t: ^testing.T) {
	client, server, other: Task
	op := u64(0x8000_0000_0000_0002)
	for &slot in server.caps { slot = {kind=.Receive, target=&server} }
	client.caps[2] = {kind=.Endpoint, target=&other, op=op}
	client.caps[3] = {kind=.Endpoint, target=&server, op=123, reply_cap=true}
	client.offers[0], client.offers[1], client.offer_count = 2, 3, 2
	server.caller = &client
	method := u64(99)
	testing.expect_value(t, accept_local(&server, 0, &method), abi.INVALID)
	testing.expect_value(t, accept_local(&server, abi.REPLY_VALUE, &method), abi.DENIED)
	client.caps[2].target = &server
	testing.expect_value(t, accept_local(&server, abi.REPLY_HANDLE, &method), abi.DENIED)
	testing.expect(t, method == 99 && client.offer_count == 2 && client.offers[0] == 2)
	testing.expect_value(t, accept_local(&server, abi.REPLY_VALUE, &method), 0)
	testing.expect(t, method == op && client.offer_count == 1 && client.offers[0] == 3 && client.caps[2].kind == .Endpoint)
	client.caps[3].kind = .Closed
	testing.expect_value(t, accept_local(&server, abi.REPLY_HANDLE, &method), abi.CLOSED)
	testing.expect(t, method == op && client.offer_count == 1)
	server.abandoned = true
	testing.expect_value(t, accept_local(&server, abi.REPLY_HANDLE, &method), abi.CLOSED)
}
