#+build !freestanding
package kernel

import "core:testing"
import "os:abi"

@(test)
separate_control_observation_and_termination :: proc(t: ^testing.T) {
	peers: [2]Task
	owner, child := &peers[0], &peers[1]
	child.state = .Building
	control := Cap{kind=.Control, target=child}
	wait := Cap{kind=.Wait, target=child}
	testing.expect_value(t, task_access(owner, wait, abi.TERMINATE), abi.DENIED)
	testing.expect_value(t, inspect_task(wait), abi.DENIED)
	testing.expect_value(t, can_terminate(owner, wait), abi.DENIED)
	testing.expect_value(t, task_access(owner, control, 0), abi.INVALID)
	testing.expect_value(t, task_access(owner, control, 4), abi.INVALID)
	view := u64(task_access(owner, control, abi.INSPECT))
	stop := u64(task_access(owner, control, abi.TERMINATE))
	testing.expect_value(t, inspect_task(lookup(owner, view)), abi.DENIED)
	testing.expect_value(t, can_terminate(owner, lookup(owner, stop)), abi.DENIED)
	child.state = .Ready
	testing.expect_value(t, task_access(owner, control, abi.INSPECT), abi.DENIED)
	testing.expect_value(t, inspect_task(lookup(owner, view)), abi.RUNNABLE)
	testing.expect_value(t, can_terminate(owner, lookup(owner, view)), abi.DENIED)
	testing.expect_value(t, inspect_task(lookup(owner, stop)), abi.DENIED)
	testing.expect_value(t, can_terminate(owner, lookup(owner, stop)), 0)
	testing.expect_value(t, can_terminate(child, lookup(owner, stop)), abi.DENIED)
	testing.expect_value(t, duplicate(owner, resolve(owner, stop)), abi.DENIED)
	testing.expect_value(t, move_reply(owner, child, stop, peers[:]), abi.DENIED)
	child.critical = true
	testing.expect_value(t, can_terminate(owner, lookup(owner, stop)), abi.DENIED)
	child.critical, child.state = false, .Receiving
	testing.expect_value(t, inspect_task(lookup(owner, view)), abi.BLOCKED)
	notify_exit(child, {kind=.Terminated}, peers[:])
	testing.expect(t, child.state == .Free)
	child.state = .Ready
	testing.expect_value(t, inspect_task(lookup(owner, view)), abi.CLOSED)
	testing.expect_value(t, can_terminate(owner, lookup(owner, stop)), abi.CLOSED)
}

@(test)
stop_queued_and_accepted_callers :: proc(t: ^testing.T) {
	a, b, c: Peer
	peers := [3]Task{setup_peer(&a)^, setup_peer(&b)^, setup_peer(&c)^}
	client, server, next := &peers[0], &peers[1], &peers[2]
	source := Cap{kind=.Receive, target=server}
	server.caps[abi.SELF] = source
	server.caps[4] = Cap{kind=.Endpoint, target=server, op=7}
	for accepted in ([2]bool{false, true}) {
		client^ = setup_peer(&a)^
		client.caps[3] = Cap{kind=.Endpoint, target=server, reply_cap=true}
		client.caps[4] = server.caps[4]
		if accepted { server.state = .Receiving }
		testing.expect_value(t, call(client, 3, []u64{4}, abi.REPLY_HANDLE), 0)
		next.caps[3] = Cap{kind=.Endpoint, target=server}
		testing.expect_value(t, call(next, 3), 0)
		notify_exit(client, {kind=.Terminated}, peers[:])
		testing.expect(t, client.state == .Free && server.caller == nil && server.abandoned == accepted)
		testing.expect(t, pending_client(server, peers[:]) == next)
		if accepted {
			testing.expect_value(t, receive(server, source, abi.RECEIVE_POLL), abi.BUSY)
			testing.expect_value(t, accept_endpoint(server), abi.CLOSED)
			testing.expect_value(t, reply(server, 0, 4), abi.ABANDONED)
			testing.expect(t, lookup(server, 4).kind == .Endpoint)
		}
		testing.expect_value(t, reply(server, 0, 0), abi.INVALID)
		testing.expect_value(t, deliver(server, next), 0)
		testing.expect_value(t, reply(server, 42, 0), 0)
		testing.expect(t, next.state == .Ready && next.frame.rax == 42)
	}
}

@(test)
stop_server_releases_accepted_and_queued_clients :: proc(t: ^testing.T) {
	a, b, c: Peer
	peers := [3]Task{setup_peer(&a)^, setup_peer(&b)^, setup_peer(&c)^}
	server := &peers[2]
	server.state = .Receiving
	for &p in peers[:2] {
		p.caps[3] = Cap{kind=.Endpoint, target=server}
		testing.expect_value(t, call(&p, 3), 0)
	}
	notify_exit(server, {kind=.Terminated}, peers[:])
	for p in peers[:2] {
		testing.expect(t, p.state == .Ready && int(p.frame.rax) == abi.CLOSED && p.caps[3].kind == .Closed)
	}
}
