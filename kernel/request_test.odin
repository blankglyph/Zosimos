#+build !freestanding
package kernel

import "core:testing"
import "os:abi"

request_pair :: proc(peers: []Task, a, b: ^Peer, handle := false) -> (^Task, ^Task) {
	peers[0], peers[1] = setup_peer(a)^, setup_peer(b)^
	client, server := &peers[0], &peers[1]
	client.caps[4] = Cap{kind=.Endpoint, target=server, op=55, reply_cap=handle}
	message(client)^ = abi.Message{op=55, length=1}
	message(client).bytes[0] = 'a'
	return client, server
}

@(test)
submission_and_collection_own_their_messages :: proc(t: ^testing.T) {
	a, b: Peer
	peers: [2]Task
	c, s := request_pair(peers[:], &a, &b)
	h := u64(submit(c, 4, abi.REPLY_VALUE, 0))
	testing.expect(t, int(h) > 0 && c.state == .Ready)
	testing.expect_value(t, submit(c, 4, abi.REPLY_VALUE, 0), abi.BUSY)
	testing.expect_value(t, call(c, 4), abi.BUSY)
	testing.expect_value(t, collect_request(c, h, 0), abi.WOULD_BLOCK)
	message(c)^ = abi.Message{op=777}
	testing.expect(t, pending_client(s, peers[:]) == c)
	testing.expect_value(t, deliver(s, c), 0)
	testing.expect(t, message(s).bytes[0] == 'a' && message(s).op == 55)
	testing.expect_value(t, accept_endpoint(s), abi.NOT_FOUND)
	mask := u64(1)<<uint(abi.slot_of(h))
	testing.expect_value(t, wait_any(c, mask, abi.FOREVER), 0)
	testing.expect(t, c.state == .Watching && would_deadlock(s, c))
	message(s).bytes[0] = 'b'
	testing.expect_value(t, reply(s, 19, 0), 0)
	message(s)^ = {}
	check_events(c)
	testing.expect(t, c.state == .Ready && wait_result(c).ready == mask && message(c).op == 777)
	testing.expect_value(t, collect_request(c, h, 1), 0)
	testing.expect(t, request_result(c)^ == abi.Request_Result{.Replied, 19} && message(c).bytes[0] == 'b')
	testing.expect_value(t, collect_request(c, h, 0), abi.DENIED)
}

@(test)
guard_withdrawal_fences_acceptance_and_late_replies :: proc(t: ^testing.T) {
	// Revocation may happen on either side of the atomic check and park.
	for scenario in ([4]struct {accepted, parked: bool}{{false,false}, {false,true}, {true,false}, {true,true}}) {
		accepted := scenario.accepted
		a, b: Peer
		peers: [3]Task
		c, s := request_pair(peers[:], &a, &b, true)
		root := &peers[2]
		root.caps[5] = Cap{kind=.Endpoint, target=root}
		derive(&c.caps[6], &root.caps[5])
		if accepted { s.state = .Receiving }
		h := u64(submit(c, 4, abi.REPLY_HANDLE, 6))
		testing.expect(t, int(h) > 0 && (s.caller == c) == accepted)
		mask := u64(1)<<uint(abi.slot_of(h))
		if scenario.parked {
			testing.expect_value(t, wait_any(c, mask, abi.FOREVER), 0)
			testing.expect(t, c.state == .Watching)
		}
		testing.expect_value(t, revoke_descendants(root, 5, peers[:]), 0)
		if scenario.parked {
			check_events(c)
		} else {
			testing.expect_value(t, wait_any(c, mask, abi.FOREVER), 0)
		}
		testing.expect(t, c.state == .Ready && wait_result(c).ready == mask)
		testing.expect(t, pending_client(s, peers[:]) == nil && s.caller == nil && s.abandoned == accepted)
		testing.expect_value(t, collect_request(c, h, 0), 0)
		kind := abi.Request_Kind.Unknown if accepted else abi.Request_Kind.Rejected
		testing.expect(t, request_result(c)^ == abi.Request_Result{kind, abi.CANCELLED})
		testing.expect_value(t, submit(c, 4, abi.REPLY_HANDLE, 6), abi.CANCELLED)
		next := u64(submit(c, 4, abi.REPLY_HANDLE, 0))
		testing.expect(t, next != h && abi.slot_of(next) == abi.slot_of(h))
		testing.expect_value(t, collect_request(c, h, 1), abi.DENIED)
		if accepted {
			s.caps[7] = Cap{kind=.Endpoint, target=s}
			testing.expect_value(t, reply(s, 0, 7), abi.ABANDONED)
			testing.expect(t, s.caps[7].kind == .Endpoint && c.request.result.kind == .None)
		}
		testing.expect_value(t, collect_request(c, next, 1), 0)
		testing.expect(t, request_result(c).kind == .Rejected && pending_client(s, peers[:]) == nil)
	}
}

@(test)
uncollected_transfer_is_hidden_and_revocable :: proc(t: ^testing.T) {
	for discard in ([2]bool{true, false}) {
		a, b: Peer
		peers: [2]Task
		c, s := request_pair(peers[:], &a, &b, true)
		s.state = .Receiving
		s.caps[5] = Cap{kind=.Endpoint, target=s}
		derive(&s.caps[6], &s.caps[5])
		h := u64(submit(c, 4, abi.REPLY_HANDLE, 0))
		slot := u64(c.request.reply_slot)
		dest := u64(handle_at(c, slot))
		testing.expect(t, slot > 0 && u64(empty_slot(c)) != slot)
		testing.expect_value(t, reply(s, 0, 0), abi.INVALID)
		testing.expect_value(t, reply(s, 0, 6), 0)
		testing.expect(t, resolve(c, dest) == nil && has_descendants(&s.caps[5], peers[:]))
		if discard {
			drop_request(c, abi.slot_of(h))
			testing.expect(t, c.caps[slot].kind == .Empty && !has_descendants(&s.caps[5], peers[:]))
		} else {
			testing.expect_value(t, revoke_descendants(s, 5, peers[:]), 0)
			testing.expect_value(t, collect_request(c, h, 0), 0)
			testing.expect(t, request_result(c).value == int(dest) && lookup(c, dest).kind == .Closed)
		}
	}
}

@(test)
submission_fails_before_delivery_at_capacity_or_on_mismatch :: proc(t: ^testing.T) {
	a, b: Peer
	peers: [2]Task
	c, s := request_pair(peers[:], &a, &b, true)
	s.state = .Receiving
	testing.expect_value(t, submit(c, 4, abi.REPLY_VALUE, 0), abi.DENIED)
	testing.expect_value(t, submit(c, 4, abi.REPLY_HANDLE, 15), abi.DENIED)
	message(c).op = 100
	testing.expect_value(t, submit(c, 4, abi.REPLY_HANDLE, 0), abi.DENIED)
	message(c).op = 55
	for &cap in c.caps[3:] { if cap.kind == .Empty { cap.kind = .Port } }
	testing.expect_value(t, submit(c, 4, abi.REPLY_HANDLE, 0), abi.NO_SPACE)
	testing.expect(t, c.caps[2].kind == .Empty && s.state == .Receiving && s.caller == nil)
}

@(test)
provider_death_distinguishes_pending_and_accepted_requests :: proc(t: ^testing.T) {
	for accepted in ([2]bool{false, true}) {
		a, b: Peer
		peers: [2]Task
		c, s := request_pair(peers[:], &a, &b)
		if accepted { s.state = .Receiving }
		h := u64(submit(c, 4, abi.REPLY_VALUE, 0))
		notify_exit(s, {kind=.Faulted}, peers[:])
		s.state = .Ready
		testing.expect_value(t, collect_request(c, h, 0), 0)
		kind := abi.Request_Kind.Unknown if accepted else abi.Request_Kind.Rejected
		testing.expect(t, request_result(c)^ == abi.Request_Result{kind, abi.CLOSED})
	}
}

@(test)
submissions_and_calls_share_receiver_order :: proc(t: ^testing.T) {
	a, b, other: Peer
	peers: [3]Task
	c, s := request_pair(peers[:], &a, &b)
	p := &peers[2]
	p^ = setup_peer(&other)^
	p.caps[4] = c.caps[4]
	message(p).op = 55
	s.last_ticket = max(u64)-2
	h := u64(submit(c, 4, abi.REPLY_VALUE, 0))
	testing.expect_value(t, call(p, 4), 0)
	testing.expect_value(t, next_ticket(s, peers[:]), 3)
	testing.expect(t, pending_client(s, peers[:]) == c)
	drop_request(c, abi.slot_of(h))
	testing.expect(t, pending_client(s, peers[:]) == p)
}
