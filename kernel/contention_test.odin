#+build !freestanding
package kernel

import "core:testing"
import "os:abi"

@(test)
dispatch_competing_deadlines :: proc(t: ^testing.T) {
	// Order matters. A newly runnable waiter must not jump past B.
	a, b, c: Peer
	peers := [5]Task{{state=.Ready}, {state=.Ready}, setup_peer(&a)^, setup_peer(&b)^, setup_peer(&c)^}
	source: Task
	for &p, i in peers[2:] {
		p.caps[2] = {kind=.Endpoint, target=&source}
		due := 3_000_000 if i < 2 else 5_000_000
		testing.expect_value(t, wait_any(&p, 4, due, 0, abi.WAIT_ABSOLUTE), 0)
	}
	first := 0
	begin_turn(&peers[0])
	charge(&peers[0], 0, 3_000_000)
	next, alarm := select_task(peers[:], 0, &first, 3_000_000)
	testing.expect(t, next == 1 && alarm == 5_000_000 && first == 1)
	testing.expect(t, peers[0].budget == Budget{7_000_000, true})
	for &p in peers[2:4] {
		testing.expect(t, p.state == .Ready && wait_result(&p).flags == abi.WAIT_EXPIRED)
	}
	// A rescan before resume cannot rotate again. B then gets an
	// independent opportunity, even though A already used its own.
	next, _ = select_task(peers[:], 0, &first, 3_000_001)
	testing.expect_value(t, next, 1)
	begin_turn(&peers[1])
	charge(&peers[1], 3_000_000, 5_000_000)
	next, alarm = select_task(peers[:], 1, &first, 5_000_000)
	testing.expect(t, next == 2 && alarm == abi.FOREVER && peers[4].state == .Ready)
	testing.expect(t, peers[1].budget == Budget{8_000_000, true})
	for &p in peers[2:] {
		testing.expect_value(t, wait_any(&p, 4, 6_000_000, 0, abi.WAIT_ABSOLUTE, 5_000_000), 0)
	}
	first = 0
	testing.expect_value(t, begin_turn(&peers[0]), 7_000_000)
	charge(&peers[0], 5_000_000, 6_000_000)
	next, _ = select_task(peers[:], 0, &first, 6_000_000)
	testing.expect(t, next == 0 && peers[4].state == .Ready)
	testing.expect(t, charge(&peers[0], 6_000_000, 12_000_000))
	first = 1
	next, _ = select_task(peers[:], 0, &first, 12_000_000)
	testing.expect(t, next == 1 && begin_turn(&peers[1]) == 8_000_000)
	testing.expect(t, peers[0].budget.remaining == 0 && peers[0].preemptions == 1)
}

@(test)
idle_cancel_and_stale_alarm :: proc(t: ^testing.T) {
	a, b: Peer
	peers := [3]Task{{state=.Ready}, setup_peer(&a)^, setup_peer(&b)^}
	source: Task
	for &p in peers[1:] { p.caps[2] = {kind=.Endpoint, target=&source} }
	begin_turn(&peers[0])
	first := 0
	testing.expect_value(t, wait_any(&peers[1], 4, 10, 0, abi.WAIT_ABSOLUTE, 10), 0)
	testing.expect_value(t, wait_result(&peers[1]).flags, abi.WAIT_EXPIRED)
	next, due := select_task(peers[:], 0, &first, 10)
	testing.expect(t, next == 0 && due == abi.FOREVER && !peers[0].budget.rotated)
	testing.expect_value(t, wait_any(&peers[1], 4, 60, 0, abi.WAIT_ABSOLUTE, 10), 0)
	testing.expect_value(t, wait_any(&peers[2], 4, 20, 0, abi.WAIT_ABSOLUTE, 10), 0)
	_, due = select_task(peers[:], 0, &first, 11)
	testing.expect(t, due == 20 && !reuse_alarm(11, 60, due, true))
	peers[2].caps[2] = {kind=.Closed}
	_, due = select_task(peers[:], 0, &first, 12)
	testing.expect(t, due == 60 && reuse_alarm(12, 20, due, true))
	testing.expect(t, wait_result(&peers[2]).closed == 4)
	// Repark, then exit the owner with its alarm still programmed.
	peers[2].caps[2] = {kind=.Endpoint, target=&source}
	testing.expect_value(t, wait_any(&peers[2], 4, 18, 0, abi.WAIT_ABSOLUTE, 13), 0)
	_, due = select_task(peers[:], 0, &first, 13)
	testing.expect_value(t, due, 18)
	notify_exit(&peers[2], {kind=.Exited}, peers[:])
	for now in ([2]int{18, 20}) {
		next, due = select_task(peers[:], 0, &first, now)
		testing.expect(t, next == 0 && due == 60 && !peers[0].budget.rotated)
	}
	peers[0].state = .Receiving
	first = 1
	next, due = select_task(peers[:], 0, &first, 59)
	testing.expect(t, next == -1 && due == 60 && !reuse_alarm(59, abi.FOREVER, due, false))
	next, due = select_task(peers[:], 0, &first, 60)
	testing.expect(t, next == 1 && due == abi.FOREVER && !peers[0].budget.rotated)
	testing.expect(t, !reuse_alarm(60, 61, due, false) && reuse_alarm(60, due, due, false))
}

@(test)
edit_spans_two_turns_after_blocking :: proc(t: ^testing.T) {
	for path in 0..<3 {
		a, b: Peer
		peers := [3]Task{setup_peer(&a)^, {state=.Ready}, setup_peer(&b)^}
		editor, worker, service := &peers[0], &peers[1], &peers[2]
		editor.caps[2] = {kind=.Endpoint, target=service}
		begin_turn(editor)
		begin_turn(worker)
		begin_turn(service)
		testing.expect(t, early_rotation(editor, true))
		charge(editor, 0, 8_000_000)
		resumed := 9_000_000
		if path == 0 {
			service.state = .Receiving
			testing.expect_value(t, call(editor, 2), 0)
			charge(editor, 8_000_000, resumed)
			testing.expect(t, editor.state == .Calling)
			testing.expect_value(t, reply(service, 0, 0), 0)
			charge(service, resumed, resumed+10_000)
			resumed += 10_000
			testing.expect_value(t, service.budget.remaining, 9_990_000)
		} else if path == 1 {
			testing.expect_value(t, wait_any(editor, 4, abi.FOREVER), 0)
			charge(editor, 8_000_000, resumed)
			worker.state, service.state = .Receiving, .Receiving
			first := 1
			next, due := select_task(peers[:], 0, &first, resumed)
			testing.expect(t, next == -1 && due == abi.FOREVER)
			resumed += 5_000_000_000
			testing.expect_value(t, set_ready(service, {kind=.Receive, target=service}, 0, 1), 0)
			next, _ = select_task(peers[:], 0, &first, resumed)
			testing.expect(t, next == 0 && wait_result(editor).ready == 4)
			worker.state = .Ready
		} else {
			charge(editor, 8_000_000, resumed)
			charge(worker, resumed, resumed+3_000_000)
			resumed += 3_000_000
		}
		testing.expect(t, begin_turn(editor) == 1_000_000 && editor.budget.rotated)
		testing.expect(t, charge(editor, resumed, resumed+1_000_000))
		first := 1
		next, _ := select_task(peers[:], 0, &first, resumed+1_000_000)
		testing.expect(t, next == 1 && editor.budget.remaining == 0)
		service.state = .Receiving
		resumed += 1_000_000 + begin_turn(worker)
		testing.expect(t, charge(worker, resumed-worker.budget.remaining, resumed))
		first = 2
		next, _ = select_task(peers[:], 1, &first, resumed)
		testing.expect(t, next == 0 && begin_turn(editor) == QUANTUM_NS && !editor.budget.rotated)
		charge(editor, resumed, resumed+1_000_000)
		testing.expect(t, editor.budget.remaining == 9_000_000 && worker.preemptions == 1)
	}
}

@(test)
immediate_and_parked_exhaustion :: proc(t: ^testing.T) {
	a, b: Peer
	peers := [3]Task{setup_peer(&a)^, {state=.Ready}, setup_peer(&b)^}
	client, other, server := &peers[0], &peers[1], &peers[2]
	client.caps[2] = {kind=.Endpoint, target=server}
	begin_turn(client)
	begin_turn(other)
	begin_turn(server)
	testing.expect(t, early_rotation(client, true))
	for i in 0..<100 {
		server.state = .Receiving
		testing.expect_value(t, call(client, 2), 0)
		testing.expect(t, !charge(client, 0, 25_000))
		testing.expect_value(t, reply(server, 0, 0), 0)
		testing.expect(t, !charge(server, 0, 10_000))
		testing.expect_value(t, begin_turn(client), QUANTUM_NS-i*100_000-25_000)
		testing.expect_value(t, wait_any(client, 4, 0), 0)
		testing.expect(t, wait_result(client).ready == 0 && !charge(client, 0, 25_000))
		server.events.methods[0], server.events.count = 0, 1
		testing.expect_value(t, wait_any(client, 4, abi.FOREVER), 0)
		testing.expect(t, wait_result(client).ready == 4 && !charge(client, 0, 25_000))
		server.events.count = 0
		testing.expect_value(t, call(client, 3), abi.DENIED)
		testing.expect_value(t, charge(client, 0, 25_000), i == 99)
		testing.expect(t, client.state == .Ready && client.budget.rotated)
	}
	testing.expect(t, client.preemptions == 1 && server.budget.remaining == 9_000_000)
	first := 1
	next, _ := select_task(peers[:], 0, &first, 0)
	testing.expect(t, next == 1 && client.budget.remaining == 0 && !early_rotation(client, true))
	testing.expect(t, charge(other, 0, begin_turn(other)))
	server.state = .Receiving
	first = 2
	next, _ = select_task(peers[:], 1, &first, QUANTUM_NS)
	testing.expect(t, next == 0 && begin_turn(client) == QUANTUM_NS && !client.budget.rotated)
	testing.expect_value(t, call(client, 2), 0)
	testing.expect(t, charge(client, 0, QUANTUM_NS) && client.state == .Calling)
	first = 1
	next, _ = select_task(peers[:], 0, &first, 2*QUANTUM_NS)
	testing.expect(t, next == 1 && client.budget.remaining == 0)
	testing.expect_value(t, reply(server, 0, 0), 0)
	testing.expect(t, client.budget.remaining == 0 && client.preemptions == 2)
	testing.expect(t, begin_turn(client) == QUANTUM_NS && early_rotation(client, true))
	charge(client, 0, 9_000_000)
	notify_exit(client, {kind=.Exited}, peers[:])
	testing.expect(t, client.state == .Free && client.budget == Budget{})
	testing.expect(t, begin_turn(client) == QUANTUM_NS && !client.budget.rotated && client.preemptions == 0)
}

@(test)
deadline_crosses_interrupt_handler :: proc(t: ^testing.T) {
	p: Peer
	peers := [2]Task{{state=.Ready}, setup_peer(&p)^}
	source: Task
	peers[1].caps[2] = {kind=.Endpoint, target=&source}
	testing.expect_value(t, wait_any(&peers[1], 4, 8_500_000, 0, abi.WAIT_ABSOLUTE), 0)
	client := &peers[0]
	begin_turn(client)
	// Six ms in user mode, two in a call. A one ms handler spans
	// the deadline and advances time without charging the current task.
	testing.expect(t, !charge(client, 0, 8_000_000))
	first := 0
	next, alarm := select_task(peers[:], 0, &first, 9_000_000)
	testing.expect(t, next == 1 && alarm == abi.FOREVER && wait_result(&peers[1]).flags == abi.WAIT_EXPIRED)
	testing.expect(t, client.budget == Budget{2_000_000, true})
	// Another interrupt arrives with one ns remaining. A stale wakeup
	// after a long handler cannot exhaust or renew that final ns.
	testing.expect(t, !charge(client, 9_000_000, 10_999_999))
	first = 0
	next, _ = select_task(peers[:], 0, &first, 12_000_000)
	testing.expect(t, next == 0 && begin_turn(client) == 1 && client.preemptions == 0)
	testing.expect(t, charge(client, 12_000_000, 12_000_001) && client.preemptions == 1)
}

@(test)
handoffs_share_a_limit_and_resume_the_skipped_worker :: proc(t: ^testing.T) {
	peers := [4]Task{{state=.Calling}, {state=.Ready}, {state=.Ready}, {state=.Ready}}
	for &p in peers { p.budget = {remaining=70, rotated=true} }
	active: Handoff
	first := 1
	next, end := select_task(peers[:], 0, &first, 20, &active, &peers[2])
	testing.expect(t, next == 2 && end == 20+Q35_HANDOFF_NS && active.ordinary == 1)
	peers[2].state = .Calling
	first = 3
	due: int
	next, due = select_task(peers[:], 2, &first, 30, &active, &peers[3])
	testing.expect(t, next == 3 && due == end)
	// A spinning server cannot bypass the worker after the chain limit.
	next, due = select_task(peers[:], 3, &first, end, &active)
	testing.expect(t, next == 1 && due == abi.FOREVER && active == {})
	for p in peers { testing.expect(t, p.budget == Budget{70, true}) }
}

@(test)
handoff_requires_time_and_no_expired_wait :: proc(t: ^testing.T) {
	a: Peer
	peers := [4]Task{{state=.Calling}, {state=.Ready}, {state=.Ready}, setup_peer(&a)^}
	active: Handoff
	first := 1
	next, _ := select_task(peers[:], 0, &first, 1, &active, &peers[2])
	testing.expect(t, next == 1 && active == {})
	peers[2].budget.remaining = 50
	peers[3].caps[2] = {kind=.Endpoint, target=&peers[0]}
	testing.expect_value(t, wait_any(&peers[3], 4, 5, 0, abi.WAIT_ABSOLUTE), 0)
	due: int
	next, due = select_task(peers[:], 0, &first, 2, &active, &peers[2])
	testing.expect(t, next == 2 && due == 5 && active.until > due)
	first = 2
	next, _ = select_task(peers[:], 2, &first, 5, &active)
	testing.expect(t, next == 1 && active == {} && peers[2].budget.rotated)
}

@(test)
early_rotation_and_selection_admit_the_same_states :: proc(t: ^testing.T) {
	// Park for later than any scan below, so that no state changes by itself.
	enter :: proc(t: ^testing.T, p: ^Peer, source: ^Task, state: State, due: int) -> Task {
		task := setup_peer(p)
		task.budget = {remaining=70}
		task.caps[2] = {kind=.Endpoint, target=source}
		if state == .Watching {
			testing.expect_value(t, wait_any(task, 4, due, 0, abi.WAIT_ABSOLUTE), 0)
		} else {
			task.state, task.events.due_ns = state, due
		}
		return task^
	}
	checked := 0
	for state in State {
		a, b: Peer
		source: Task
		peers := [3]Task{enter(t, &a, &source, state, 100), {state=.Ready}, enter(t, &b, &source, .Watching, 10)}
		runs := state == .Ready || state == .Draining
		first := 0
		next, _ := select_task(peers[:], 0, &first, 9)
		testing.expectf(t, next == (0 if runs else 1) && first == 0, "%v selected %v", state, next)
		next, _ = select_task(peers[:], 0, &first, 10)
		testing.expectf(t, next == 1 && peers[2].state == .Ready, "%v selected %v on expiry", state, next)
		testing.expectf(t, first == (1 if runs else 0) && peers[0].budget == Budget{70, runs}, "%v: %v", state, peers[0].budget)
		// Cleanup spends turns but cannot serve a call. Only a Ready
		// service may skip the ordinary order.
		peers[0] = {state=.Calling}
		peers[2] = enter(t, &b, &source, state, 100)
		active: Handoff
		first = 1
		next, _ = select_task(peers[:], 0, &first, 11, &active, &peers[2])
		testing.expectf(t, next == (2 if state == .Ready else 1), "%v took handoff to %v", state, next)
		testing.expect_value(t, active != {}, state == .Ready)
		checked += 1
	}
	testing.expect_value(t, checked, len(State))
}

@(test)
limited_wait_scan_keeps_every_deadline :: proc(t: ^testing.T) {
	a, b: Peer
	peers := [3]Task{setup_peer(&a)^, setup_peer(&b)^, {state=.Sleeping}}
	peers[2].events.due_ns = 90
	service: Task
	for &p, i in peers[:2] {
		p.caps[2] = {kind=.Endpoint, target=&service}
		testing.expect_value(t, wait_any(&p, 4, 50+i*20, 0, abi.WAIT_ABSOLUTE), 0)
	}
	change := wait_change(&service, abi.SYS_RECEIVE, nil)
	testing.expect(t, change.limited && change.observer == nil)
	due, expired := scan_waits(peers[:], 49, change)
	testing.expect(t, !expired && due == 50 && peers[0].state == .Watching)
	// A rescan can cross another deadline without a fresh trap.
	due, expired = scan_waits(peers[:], 50, change)
	testing.expect(t, expired && due == 70 && peers[1].state == .Watching)
	testing.expect(t, peers[0].state == .Ready && wait_result(&peers[0]).flags == abi.WAIT_EXPIRED)
	due, expired = scan_waits(peers[:], 70, change)
	testing.expect(t, expired && due == 90 && peers[1].state == .Ready)
	due, expired = scan_waits(peers[:], 90, change)
	testing.expect(t, !expired && due == abi.FOREVER && peers[2].state == .Ready)
}

@(test)
value_reply_wakes_request_and_transfers_require_full_scan :: proc(t: ^testing.T) {
	a, b: Peer
	peers: [2]Task
	client, server := request_pair(peers[:], &a, &b)
	server.state = .Receiving
	h := submit(client, 4, abi.REPLY_VALUE, 0)
	testing.expect(t, h > 0 && server.caller == client)
	mask := u64(1)<<uint(abi.slot_of(u64(h)))
	testing.expect_value(t, wait_any(client, mask, abi.FOREVER), 0)
	caller := server.caller
	testing.expect_value(t, reply(server, 19, 0), 0)
	change := wait_change(server, abi.SYS_REPLY, caller)
	testing.expect(t, change.limited && change.observer == client)
	scan_waits(peers[:], 1, change)
	testing.expect(t, client.state == .Ready && wait_result(client).ready == mask)
	server.frame.rsi = 4
	testing.expect(t, !wait_change(server, abi.SYS_REPLY, caller).limited)
	for op in ([]u64{abi.SYS_SET_READY, abi.SYS_SUBMIT, abi.SYS_REVOKE, abi.SYS_CLOSE, abi.SYS_TERMINATE, max(u64)}) {
		testing.expect(t, !wait_change(server, op, nil).limited)
	}
}
