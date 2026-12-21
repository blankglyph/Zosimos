#+build !freestanding
package kernel

import "core:testing"
import "os:abi"

@(test)
readiness_is_level_triggered :: proc(t: ^testing.T) {
	p: Peer
	client := setup_peer(&p)
	service, child: Task
	client.state, service.state, child.state = .Ready, .Ready, .Ready
	self := Cap{kind=.Receive, target=&service}
	op := u64(0x8000_0000_0000_0000)
	// Publishing before grant and before sleep must also work.
	testing.expect_value(t, set_ready(&service, self, op, 1), 0)
	testing.expect_value(t, set_ready(&service, self, op, 1), 0)
	testing.expect_value(t, service.events.count, 1)
	testing.expect_value(t, grant(client, 2, self, op, false), 0)
	testing.expect_value(t, grant(client, 3, self, 0, false), 0)
	client.caps[4] = Cap{kind=.Wait, target=&child}
	all := u64(1<<2 | 1<<3 | 1<<4)
	testing.expect_value(t, wait_any(client, all, abi.FOREVER), 0)
	testing.expect_value(t, wait_result(client).ready, 1<<2)
	testing.expect_value(t, wait_any(client, all, 0), 0)
	testing.expect_value(t, wait_result(client).ready, 1<<2)
	testing.expect_value(t, set_ready(&service, self, op, 0), 0)
	testing.expect_value(t, wait_any(client, all, 0), 0)
	testing.expect(t, client.state == .Ready)
	testing.expect_value(t, wait_any(client, all, abi.FOREVER), 0)
	check_events(client)
	testing.expect(t, client.state == .Watching)
	testing.expect_value(t, set_ready(&service, self, 0, 1), 0)
	child.state = .Exited
	child.completion = abi.Completion{kind=.Exited, exit_code=42}
	check_events(client)
	testing.expect(t, client.state == .Ready && client.frame.rax == 0 && wait_result(client).ready == (1<<3 | 1<<4))
	testing.expect_value(t, wait_any(client, all, 0), 0)
	testing.expect_value(t, wait_result(client).ready, 1<<3 | 1<<4)
	testing.expect_value(t, wait_child(client, 4), 0)
	testing.expect_value(t, completion_slot(client).exit_code, 42)
	testing.expect_value(t, wait_child(client, 4), abi.DENIED)
}

@(test)
watch_validation_and_closure :: proc(t: ^testing.T) {
	peer: Peer
	client := setup_peer(&peer)
	service: Task
	client.state = .Ready
	client.caps[2] = Cap{kind=.Endpoint, target=&service}
	client.caps[3].kind = .Port
	self := Cap{kind=.Receive, target=&service}
	testing.expect_value(t, wait_any(client, 0, 0), abi.INVALID)
	testing.expect_value(t, wait_any(client, 1, 0), abi.INVALID)
	testing.expect_value(t, wait_any(client, 1<<abi.HANDLE_COUNT, 0), abi.INVALID)
	testing.expect_value(t, wait_any(client, 4, -2), abi.INVALID)
	testing.expect_value(t, set_ready(client, client.caps[2], 0, 1), abi.DENIED)
	testing.expect_value(t, set_ready(client, self, 0, 1), abi.DENIED)
	testing.expect_value(t, set_ready(&service, self, 0, 2), abi.INVALID)
	testing.expect_value(t, set_ready(&service, self, 0, 1), 0)
	testing.expect_value(t, wait_any(client, 4|8, 1), abi.DENIED)
	testing.expect_value(t, set_ready(&service, self, 0, 0), 0)
	testing.expect_value(t, wait_any(client, 4, 11), 0)
	testing.expect(t, client.state == .Watching && client.events.due_ns == 2*QUANTUM_NS)
	invalidate(client, &service, 0, true)
	check_events(client)
	testing.expect(t, client.state == .Ready && client.frame.rax == 0 && wait_result(client).closed == 4)
	testing.expect_value(t, wait_any(client, 4, 0), 0)
	testing.expect_value(t, wait_result(client).closed, 4)
}

@(test)
receive_and_exit_ready_together :: proc(t: ^testing.T) {
	a, b: Peer
	servers := [1]Task{setup_peer(&a)^}
	server := &servers[0]
	// The pending-client scan walks the kernel task table.
	client := &tasks[0]
	client^ = setup_peer(&b)^
	defer client^ = {}
	child := Task{state=.Exited, completion={kind=.Exited, exit_code=42}}
	self := Cap{kind=.Receive, target=server}
	server.caps[abi.SELF] = self
	server.caps[2] = Cap{kind=.Wait, target=&child}
	client.caps[2] = Cap{kind=.Endpoint, target=server, op=7}
	// A different method on the same server queued earlier in a higher
	// slot. The handoff hint must agree with the eventual RECEIVE.
	c: Peer
	older := &tasks[1]
	older^ = setup_peer(&c)^
	defer older^ = {}
	older.caps[2] = Cap{kind=.Endpoint, target=server, op=8}
	message(older).op = 8
	older.budget.remaining, client.budget.remaining = 1, 1
	inbox := u64(1<<abi.SELF)
	testing.expect_value(t, wait_any(server, inbox, abi.FOREVER), 0)
	testing.expect(t, server.state == .Watching)
	testing.expect_value(t, call(older, 2), 0)
	change := wait_change(older, abi.SYS_CALL, nil)
	testing.expect(t, change.limited && change.observer == server)
	scan_waits(servers[:], 1, change)
	testing.expect(t, server.state == .Ready && wait_result(server).ready == inbox)
	message(client).op = 7
	testing.expect_value(t, call(client, 2), 0)
	both := u64(1<<abi.SELF | 1<<2)
	for _ in 0..<3 {
		testing.expect_value(t, wait_any(server, both, abi.FOREVER), 0)
		testing.expect_value(t, wait_result(server).ready, both)
		testing.expect(t, partner(older, abi.SYS_CALL, nil) == server && partner(client, abi.SYS_CALL, nil) == nil)
		testing.expect(t, server.caller == nil && older.call_ticket == 1 && client.call_ticket == 2)
	}
	testing.expect_value(t, wait_child(server, 2), 0)
	testing.expect(t, child.state == .Free && completion_slot(server).exit_code == 42)
	testing.expect_value(t, wait_child(server, 2), abi.DENIED)
	testing.expect_value(t, receive(server, self), 0)
	testing.expect(t, server.caller == older && message(server).op == 8 && older.call_ticket == 0)
	testing.expect_value(t, receive(server, self, abi.RECEIVE_POLL), abi.BUSY)
	testing.expect(t, partner(client, abi.SYS_CALL, nil) == nil)
	testing.expect_value(t, reply(server, 0, 0), 0)
	testing.expect(t, partner(client, abi.SYS_CALL, nil) == server)
	testing.expect_value(t, receive(server, self, abi.RECEIVE_POLL), 0)
	testing.expect(t, server.caller == client && message(server).op == 7)
	testing.expect_value(t, reply(server, 0, 0), 0)

	// A queued call may instead disappear between observation and receive.
	testing.expect_value(t, call(client, 2), 0)
	testing.expect_value(t, wait_any(server, 1<<abi.SELF, 0), 0)
	testing.expect_value(t, wait_result(server).ready, 1<<abi.SELF)
	client.caps[2] = Cap{kind=.Closed}
	cancel_revoked_call(client)
	testing.expect_value(t, receive(server, self, 2), abi.INVALID)
	testing.expect_value(t, receive(server, self, abi.RECEIVE_POLL), abi.WOULD_BLOCK)
	testing.expect(t, server.state == .Ready && server.caller == nil)
	testing.expect_value(t, receive(server, self), 0)
	testing.expect(t, server.state == .Receiving)
}

@(test)
mixed_wait_survives_parking_and_slot_order :: proc(t: ^testing.T) {
	for ready in 2..=4 {
		for closed in 2..=4 {
			if ready == closed { continue }
			a, b: Peer
			peers := [2]Task{setup_peer(&a)^, setup_peer(&b)^}
			client, service := &peers[0], &peers[1]
			self := Cap{kind=.Receive, target=service}
			list := handle_list(client)
			for i in 2..=4 {
				testing.expect_value(t, grant(client, u64(i), self, u64(i), false), 0)
				list[i-2] = u64(i)
			}
			due :: 25_000_000
			testing.expect_value(t, wait_handles(client, 3, due, 0, abi.WAIT_ABSOLUTE, 10), 0)
			testing.expect(t, client.state == .Watching && !check_events(client, due-1))
			testing.expect_value(t, set_ready(service, self, u64(ready), 1), 0)
			testing.expect_value(t, revoke(service, self, u64(closed), peers[:]), 0)
			testing.expect(t, check_events(client, due))
			expected := abi.Wait_Result{1 << uint(ready), 1 << uint(closed), abi.WAIT_EXPIRED}
			testing.expect(t, client.state == .Ready && client.frame.rax == 0 && wait_result(client)^ == expected)
			testing.expect_value(t, wait_handles(client, 3, due, 0, abi.WAIT_ABSOLUTE, due+1), 0)
			testing.expect(t, wait_result(client)^ == expected)
			// Closing a second grant must not mask the first. A release
			// watch on a closed slot is closed, never a successful release.
			quiet := 9-ready-closed
			testing.expect_value(t, revoke(service, self, u64(quiet), peers[:]), 0)
			list[0], list[1], list[2] = u64(ready), u64(closed), u64(quiet)
			testing.expect_value(t, wait_handles(client, 3, abi.FOREVER, 1), 0)
			expected.closed |= 1 << uint(quiet)
			expected.flags = 0
			testing.expect(t, wait_result(client)^ == expected)
			clear_handle(client, u64(quiet))
			testing.expect_value(t, grant(client, u64(quiet), self, 7, false), 0)
			testing.expect_value(t, wait_handles(client, 3, 0, 0), abi.DENIED)
			testing.expect(t, wait_result(client)^ == (abi.Wait_Result{}))
			list[2] = list[1]
			testing.expect_value(t, wait_handles(client, 3, 0, 0), abi.INVALID)
			client.caps[quiet].kind = .Port
			list[2] = u64(handle_at(client, u64(quiet)))
			testing.expect_value(t, wait_handles(client, 3, 0, 0), abi.DENIED)
			testing.expect(t, wait_result(client)^ == (abi.Wait_Result{}))
		}
	}
}

@(test)
wait_result_storage_and_boundaries :: proc(t: ^testing.T) {
	a, b: Peer
	client, service := setup_peer(&a), setup_peer(&b)
	before := abi.Message{op=7, length=10}
	message(client)^ = before
	completion_slot(client)^ = {kind=.Exited, exit_code=-11}
	self := Cap{kind=.Receive, target=service}
	list := handle_list(client)
	for i in 2..<abi.HANDLE_COUNT {
		list[i-2] = u64(i)
		testing.expect_value(t, grant(client, u64(i), self, 77, false), 0)
	}
	saved := list^
	testing.expect_value(t, set_ready(service, self, 77, 1), 0)
	testing.expect_value(t, wait_handles(client, abi.HANDLE_COUNT-2, 0, 0, abi.WAIT_ABSOLUTE, 0), 0)
	testing.expect(t, wait_result(client)^ == abi.Wait_Result{0xffff_fffc, 0, abi.WAIT_EXPIRED})
	testing.expect(t, list^ == saved && message(client)^ == before && completion_slot(client).exit_code == -11)
	testing.expect_value(t, wait_handles(client, 1, -1, 0, abi.WAIT_ABSOLUTE), abi.INVALID)
	testing.expect_value(t, wait_handles(client, 1, 0, 0, 2), abi.INVALID)
	testing.expect(t, wait_result(client)^ == (abi.Wait_Result{}))
	testing.expect_value(t, set_ready(service, self, 77, 0), 0)
	testing.expect_value(t, wait_handles(client, 1, max(int), 0, abi.WAIT_ABSOLUTE, max(int)-1), 0)
	testing.expect(t, client.state == .Watching && check_events(client, max(int)))
	testing.expect(t, wait_result(client)^ == abi.Wait_Result{flags=abi.WAIT_EXPIRED})
}

@(test)
control_observes_only_started_noncritical_children :: proc(t: ^testing.T) {
	p: Peer
	parent := setup_peer(&p)
	child := Task{state=.Building}
	parent.caps[2] = Cap{kind=.Control, target=&child}
	testing.expect_value(t, wait_any(parent, 4, 0), abi.DENIED)
	child.state, child.critical = .Ready, true
	testing.expect_value(t, wait_any(parent, 4, 0), abi.DENIED)
	child.critical = false
	child.state, child.peer = .Calling, parent
	testing.expect_value(t, wait_any(parent, 4, abi.FOREVER), abi.DEADLOCK)
	child.state, child.peer = .Ready, nil
	testing.expect_value(t, wait_any(parent, 4, abi.FOREVER), 0)
	child.state = .Exited
	child.completion = {kind=.Exited, exit_code=73}
	check_events(parent)
	testing.expect(t, parent.state == .Ready && wait_result(parent).ready == 4)
	testing.expect_value(t, wait_child(parent, 2), abi.DENIED)
	watch := make_wait(parent, 2)
	testing.expect(t, watch > 0)
	testing.expect_value(t, wait_child(parent, u64(watch)), 0)
	testing.expect_value(t, completion_slot(parent).exit_code, 73)
	testing.expect_value(t, wait_child(parent, u64(watch)), abi.DENIED)
}
