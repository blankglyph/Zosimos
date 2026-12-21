#+build !freestanding
package kernel

import "core:testing"
import "os:abi"

// Either operation may arrive first. Reject only the second, even when
// the writer offers a grant and expects another handle in its reply.
@(test)
child_output_cycle_in_both_orders :: proc(t: ^testing.T) {
	for watch in 0..<2 {
		for first in 0..<2 {
			a, b: Peer
			parent, writer := setup_peer(&a), setup_peer(&b)
			parent.caps[2] = {kind=.Wait, target=writer}
			writer.caps[2] = {kind=.Endpoint, target=parent, op=2, reply_cap=true}
			message(writer).op = 2
			handle_list(parent)[0] = 2
			for step in 0..<2 {
				expected := abi.DEADLOCK if step == 1 else 0
				if first == step {
					testing.expect_value(t, call(writer, 2, []u64{2}), expected)
				} else if watch == 0 {
					completion_slot(parent).exit_code = 42
					testing.expect_value(t, wait_child(parent, 2), expected)
				} else {
					wait_result(parent).ready = 4
					testing.expect_value(t, wait_handles(parent, 1, abi.FOREVER, 0), expected)
				}
			}
			if first == 0 {
				testing.expect(t, parent.state == .Ready && parent.peer == nil && parent.events.mask == 0)
				testing.expect(t, lookup(parent, 2).kind == .Wait && parent.generations[2] == 0)
				testing.expect(t, completion_slot(parent)^ == {} && wait_result(parent)^ == {})
				testing.expect(t, writer.state == .Calling && writer.call_ticket == 1 && writer.offer_count == 1)
			} else {
				testing.expect(t, writer.state == .Ready && writer.peer == nil && writer.call_ticket == 0)
				testing.expect(t, writer.reply_slot == 0 && writer.call_slot == 0 && writer.offer_count == 0)
				testing.expect(t, parent.last_ticket == 0 && parent.caller == nil)
				if watch == 0 {
					testing.expect(t, parent.state == .Waiting && parent.peer == writer)
				} else {
					testing.expect(t, parent.state == .Watching && parent.events.mask == 4)
				}
			}
		}
	}
}

@(test)
nested_callback_preserves_replies :: proc(t: ^testing.T) {
	for depth in 2..=3 {
		backing: [3]Peer
		s: [3]^Task
		for i in 0..<depth { s[i] = setup_peer(&backing[i]) }
		for i in 0..<depth {
			target := s[(i+1)%depth]
			s[i].caps[2] = {kind=.Endpoint, target=target}
			if i+1 < depth { target.state = .Receiving }
			testing.expect_value(t, call(s[i], 2), abi.DEADLOCK if i+1 == depth else 0)
		}
		for j := depth-1; j > 0; j -= 1 {
			testing.expect(t, s[j].state == .Ready && s[j].caller == s[j-1])
			testing.expect_value(t, reply(s[j], 0, 0), 0)
		}
		testing.expect(t, s[0].state == .Ready)
	}
}

@(test)
waits_with_other_wake_sources_allow_calls :: proc(t: ^testing.T) {
	for mode in 0..<5 {
		a, b: Peer
		parent, child := setup_peer(&a), setup_peer(&b)
		sibling := Task{state=.Ready}
		parent.caps[4] = {kind=.Wait, target=&sibling}
		parent.caps[2] = {kind=.Wait, target=child}
		parent.caps[3] = {kind=.Endpoint, target=child}
		child.caps[2] = {kind=.Endpoint, target=parent}
		switch mode {
		case 0: testing.expect_value(t, wait_any(parent, 4, 0), 0)
		case 1: testing.expect_value(t, wait_any(parent, 4, 1), 0)
		case 2: testing.expect_value(t, wait_any(parent, 4, 8, 0, abi.WAIT_ABSOLUTE), 0)
		case 3: testing.expect_value(t, wait_any(parent, 4|16, abi.FOREVER), 0)
		case 4: testing.expect_value(t, wait_any(parent, 8, abi.FOREVER), 0)
		}
		testing.expect_value(t, call(child, 2), 0)
		testing.expect(t, child.state == .Calling)
		if mode == 1 || mode == 2 {
			check_events(parent, QUANTUM_NS)
			testing.expect(t, parent.state == .Ready && wait_result(parent).flags == abi.WAIT_EXPIRED)
		}
	}
}

@(test)
cycle_check_follows_at_most_the_task_table :: proc(t: ^testing.T) {
	peers: [len(tasks)]Task
	for &p, i in peers[:len(peers)-1] {
		next := &peers[i+1]
		switch i%3 {
		case 0: p = {state=.Calling, peer=next, call_ticket=1}
		case 1: p = {state=.Waiting, peer=next}
		case 2:
			p.state = .Watching
			p.events = {mask=1<<31, due_ns=abi.FOREVER}
			p.caps[31] = {kind=.Wait, target=next}
		}
	}
	last := &peers[len(peers)-1]
	testing.expect(t, would_deadlock(last, &peers[0]))
	peers[2].events.due_ns = 100
	testing.expect(t, !would_deadlock(last, &peers[0]))
	// A malformed unrelated loop must terminate without implicating last.
	peers[1].peer = &peers[0]
	testing.expect(t, !would_deadlock(last, &peers[0]))
}

@(test)
authority_and_capacity_checked_before_dependency :: proc(t: ^testing.T) {
	a, b: Peer
	client, server := setup_peer(&a), setup_peer(&b)
	server.state, server.peer = .Calling, client
	client.caps[2] = {kind=.Endpoint, target=server, op=1, reply_cap=true}
	testing.expect_value(t, call(client, 2), abi.DENIED)
	message(client).op = 1
	testing.expect_value(t, call(client, 2, nil, abi.REPLY_VALUE), abi.DENIED)
	testing.expect_value(t, call(client, 2, []u64{3}), abi.DENIED)
	testing.expect_value(t, call(client, 2+abi.HANDLE_COUNT), abi.DENIED)
	message(client).length = len(message(client).bytes)+1
	testing.expect_value(t, call(client, 2), abi.INVALID)
	message(client).length = 0
	for &cap in client.caps[3:] { cap.kind = .Port }
	testing.expect_value(t, call(client, 2), abi.NO_SPACE)
	testing.expect_value(t, wait_child(client, 2), abi.DENIED)
	client.caps[3] = {kind=.Wait, target=server}
	testing.expect_value(t, wait_any(client, 8, abi.FOREVER, 8), abi.DENIED)
	testing.expect_value(t, wait_any(client, 8, abi.FOREVER, 0, abi.WAIT_ABSOLUTE), abi.INVALID)
	testing.expect(t, client.state == .Ready && client.peer == nil && client.call_ticket == 0)
}

@(test)
refused_wait_survives_external_revocation :: proc(t: ^testing.T) {
	a, b, c: Peer
	peers := [3]Task{setup_peer(&a)^, setup_peer(&b)^, setup_peer(&c)^}
	parent, writer, issuer := &peers[0], &peers[1], &peers[2]
	parent.caps[2] = {kind=.Wait, target=writer}
	issuer.caps[2] = {kind=.Endpoint, target=parent}
	writer.caps[2] = {kind=.Endpoint, target=parent, parent=&issuer.caps[2]}
	testing.expect_value(t, call(writer, 2), 0)
	testing.expect_value(t, wait_child(parent, 2), abi.DEADLOCK)
	testing.expect_value(t, revoke_descendants(issuer, 2, peers[:]), 0)
	testing.expect(t, writer.state == .Ready && int(writer.frame.rax) == abi.CLOSED)
	notify_exit(writer, {kind=.Exited, exit_code=1}, peers[:])
	testing.expect_value(t, wait_child(parent, 2), 0)
	testing.expect(t, completion_slot(parent).exit_code == 1 && writer.state == .Free)
}
