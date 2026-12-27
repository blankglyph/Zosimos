#+build !freestanding
package kernel

import "core:testing"
import "os:abi"

@(test)
only_init_can_keep_a_private_shell_stop_through_wait :: proc(t: ^testing.T) {
	for early in ([2]bool{false, true}) {
		a, b, c: Peer
		peers := [3]Task{setup_peer(&a)^, setup_peer(&b)^, setup_peer(&c)^}
		init, shell, other := &peers[0], &peers[1], &peers[2]
		shell.state = .Building
		init.caps[4] = Cap{kind=.Control, target=shell}
		testing.expect_value(t, retain_shell_stop(init, init, 4), abi.DENIED)
		r := Reservation{key=abi.FIRST_SHELL+abi.SHELL_COUNT, slot=4}
		shell.space.reservation = &r
		testing.expect_value(t, retain_shell_stop(init, init, 4), abi.DENIED)
		r.key, r.slot = abi.FIRST_SHELL, 5
		testing.expect_value(t, retain_shell_stop(init, init, 4), abi.DENIED)
		r.slot = 4
		testing.expect_value(t, retain_shell_stop(init, other, 4), abi.DENIED)
		testing.expect_value(t, retain_shell_stop(init, init, 4), 0)
		testing.expect_value(t, retain_shell_stop(init, init, 4), abi.DENIED)
		shell.state = .Ready
		if early { notify_exit(shell, {kind=.Exited, exit_code=42}, peers[:]) }
		w := u64(make_wait(init, 4))
		testing.expect(t, w != 4 && abi.slot_of(w) == 4)
		testing.expect_value(t, retain_shell_stop(init, init, w), abi.DENIED)
		testing.expect_value(t, duplicate(init, resolve(init, w)), abi.DENIED)
		testing.expect_value(t, move_reply(init, other, w, peers[:]), abi.DENIED)
		testing.expect_value(t, inspect_task(lookup(init, w)), abi.DENIED)
		if !early {
			testing.expect_value(t, can_terminate(init, lookup(init, w)), 0)
			notify_exit(shell, {kind=.Terminated}, peers[:])
		}
		testing.expect_value(t, can_terminate(init, lookup(init, w)), abi.CLOSED)
		testing.expect_value(t, wait_child(init, w), 0)
		if early {
			testing.expect(t, completion_slot(init)^ == abi.Completion{kind=.Exited, exit_code=42})
		} else {
			testing.expect(t, completion_slot(init).kind == .Terminated)
		}
		testing.expect(t, shell.state == .Free)
		shell.state = .Ready
		init.caps[4] = Cap{kind=.Control, target=shell}
		next := u64(handle_at(init, 4))
		testing.expect_value(t, retain_shell_stop(init, init, next), abi.DENIED)
		plain := u64(make_wait(init, next))
		testing.expect_value(t, can_terminate(init, lookup(init, plain)), abi.DENIED)
		testing.expect_value(t, can_terminate(init, lookup(init, w)), abi.DENIED)
		testing.expect_value(t, wait_child(init, w), abi.DENIED)
	}
}

@(test)
both_shells_keep_their_own_watch_with_no_free_handles :: proc(t: ^testing.T) {
	parent: Peer
	peers := [3]Task{setup_peer(&parent)^, {}, {}}
	init := &peers[0]
	for &entry in init.caps[abi.SELF+1:] { entry.kind = .Port }
	// A separate stop right cannot fit. Only the two reserved controls can
	// become waits, in place, even if the second shell exits during startup.
	holds := [2]Reservation{{key=abi.FIRST_SHELL, slot=4}, {key=abi.FIRST_SHELL+1, slot=5}}
	watches: [2]u64
	for &r,i in holds {
		shell := &peers[1+i]
		shell.state = .Building
		shell.space.reservation = &r
		init.caps[r.slot] = Cap{kind=.Control, target=shell}
		control := u64(handle_at(init, u64(r.slot)))
		testing.expect_value(t, task_access(init, lookup(init, control), abi.TERMINATE), abi.NO_SPACE)
		testing.expect_value(t, retain_shell_stop(init, init, control), 0)
		shell.state = .Ready
		if i == 1 { notify_exit(shell, {kind=.Exited, exit_code=42}, peers[:]) }
		watches[i] = u64(make_wait(init, control))
		testing.expect(t, watches[i] != control && abi.slot_of(watches[i]) == u64(r.slot))
		testing.expect_value(t, empty_slot(init), abi.NO_SPACE)
	}

	left, right := watches[0], watches[1]
	testing.expect_value(t, can_terminate(init, lookup(init, left)), 0)
	testing.expect_value(t, can_terminate(init, lookup(init, right)), abi.CLOSED)
	testing.expect_value(t, wait_child(init, right), 0)
	testing.expect(t, completion_slot(init)^ == abi.Completion{kind=.Exited, exit_code=42})
	testing.expect(t, peers[2].state == .Free && peers[1].state == .Ready)
	testing.expect_value(t, wait_child(init, right), abi.DENIED)
	testing.expect_value(t, can_terminate(init, lookup(init, left)), 0)
	notify_exit(&peers[1], {kind=.Terminated}, peers[:])
	testing.expect_value(t, wait_child(init, left), 0)
	testing.expect(t, completion_slot(init).kind == .Terminated && peers[1].state == .Free)
	for entry,i in init.caps {
		if i <= abi.SELF { continue }
		if i == holds[0].slot || i == holds[1].slot { testing.expect(t, entry.kind == .Empty) }
		else { testing.expect(t, entry.kind == .Port) }
	}
}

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
