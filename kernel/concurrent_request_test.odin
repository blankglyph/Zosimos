#+build !freestanding
package kernel

import "core:testing"
import "os:abi"

// Exercise the shared pool serially within this test. The bulk build,
// which also exercises the pool and the global object store, runs serially.
@(test)
independent_request_lifetimes :: proc(t: ^testing.T) {
	for handles in ([2]bool{false,true}) {
		a, b, d: Peer
		peers: [3]Task
		c, slow := request_pair(peers[:], &a, &b, handles)
		fast := &peers[2]
		fast^ = setup_peer(&d)^
		c.caps[5] = {kind=.Endpoint,target=fast,op=56,reply_cap=handles}
		c.caps[6] = c.caps[5]
		contract := u64(abi.REPLY_HANDLE) if handles else u64(abi.REPLY_VALUE)
		first := u64(submit(c,4,contract,0))
		message(c).op = 56
		second := u64(submit(c,5,contract,0))
		testing.expect(t, int(first) > 0 && int(second) > 0 && first != second)
		testing.expect(t, submit(c,6,contract,0) == abi.BUSY && call(c,6) == abi.BUSY)
		testing.expect(t, pending_client(fast,peers[:]) == c && pending_client(slow,peers[:]) == c)
		testing.expect(t, deliver(fast,c) == 0 && message(fast).op == 56)
		testing.expect(t, deliver(slow,c) == 0 && message(slow).op == 55)
		bit := u64(1)<<uint(abi.slot_of(second))
		mask := bit | u64(1)<<uint(abi.slot_of(first))
		testing.expect(t, wait_any(c,mask,abi.FOREVER) == 0 && c.state == .Watching)
		message(fast).bytes[0] = 'f'
		dest: u64
		if handles {
			slow.caps[7] = {kind=.Endpoint,target=slow}
			fast.caps[7] = {kind=.Endpoint,target=fast}
			dest = u64(handle_at(c,u64(c.extra.reply_slot)))
			testing.expect(t, c.extra.reply_slot != c.request.reply_slot && reply(fast,0,7) == 0)
			testing.expect(t, resolve(c,dest) == nil && empty_slot(c) != c.request.reply_slot)
		} else { testing.expect_value(t,reply(fast,12,0),0) }
		check_events(c)
		testing.expect(t, c.state == .Ready && wait_result(c).ready == bit)
		testing.expect_value(t,collect_request(c,first,0),abi.WOULD_BLOCK)
		testing.expect_value(t,collect_request(c,second,1),0)
		testing.expect(t, request_result(c).kind == .Replied && message(c).bytes[0] == 'f')
		if handles { testing.expect(t, lookup(c,dest).target == fast) }
		else { testing.expect_value(t,request_result(c).value,12) }
		testing.expect(t, c.extra == nil && collect_request(c,second,1) == abi.DENIED)
		message(slow).bytes[0] = 's'
		if handles { testing.expect_value(t,reply(slow,0,7),0) }
		else { testing.expect_value(t,reply(slow,23,0),0) }
		testing.expect(t, collect_request(c,first,0) == 0 && message(c).bytes[0] == 's')
		if handles { testing.expect(t, lookup(c,u64(request_result(c).value)).target == slow) }
	}
	// Losing one guard must detach only the matching accepted request.
	// Reuse the same handle slot and pool record before its late reply.
	{
		a, b, d, e: Peer
		peers: [4]Task
		c, first := request_pair(peers[:],&a,&b)
		old, fresh := &peers[2], &peers[3]
		old^, fresh^ = setup_peer(&d)^, setup_peer(&e)^
		old.state, fresh.state = .Receiving, .Receiving
		c.caps[5] = {kind=.Endpoint,target=old,op=55}
		c.caps[6] = {kind=.Endpoint,target=fresh,op=55}
		c.caps[7] = c.caps[6]
		h := u64(submit(c,4,abi.REPLY_VALUE,0))
		gone := u64(submit(c,5,abi.REPLY_VALUE,7))
		release_slot(c,7)
		testing.expect(t, old.abandoned && c.request.peer == first)
		testing.expect(t, collect_request(c,gone,0) == 0 && request_result(c).kind == .Unknown)
		next := u64(submit(c,6,abi.REPLY_VALUE,0))
		testing.expect(t, next != gone && abi.slot_of(next) == abi.slot_of(gone))
		testing.expect_value(t,reply(old,9,0),abi.ABANDONED)
		testing.expect_value(t,collect_request(c,gone,1),abi.DENIED)
		testing.expect_value(t,collect_request(c,next,0),abi.WOULD_BLOCK)
		notify_exit(first,{kind=.Faulted},peers[:])
		testing.expect(t, collect_request(c,h,0) == 0 && request_result(c).kind == .Rejected)
		// A free primary can be reused while the borrowed request is live.
		c.caps[8] = c.caps[5]
		third := u64(submit(c,8,abi.REPLY_VALUE,0))
		testing.expect(t, int(third) > 0 && c.request.peer == old)
		notify_exit(fresh,{kind=.Faulted},peers[:])
		testing.expect(t, collect_request(c,next,0) == 0 && request_result(c).kind == .Unknown)
		drop_request(c,abi.slot_of(third))
		testing.expect(t, pending_client(old,peers[:]) == nil)
	}
	// Fill ordinary, then protected capacity. Primary requests and close
	// remain usable. No failure may leave a request or reply handle behind.
	{
		backing: [EXTRA_REQUESTS+1]Peer
		servers: [3]Task
		reservation: Reservation
		for &p, i in backing {
			c := setup_peer(&p)
			for &s, j in servers { c.caps[4+j] = {kind=.Endpoint,target=&s} }
			testing.expect(t, submit(c,4,abi.REPLY_VALUE,0) > 0)
			if i >= EXTRA_REQUESTS-PROTECTED_REQUESTS {
				testing.expect_value(t,submit(c,5,abi.REPLY_VALUE,0),abi.NO_SPACE)
				c.space.reservation = &reservation
			}
			if i < EXTRA_REQUESTS {
				testing.expect(t, submit(c,5,abi.REPLY_VALUE,0) > 0)
			}
			testing.expect_value(t,submit(c,6,abi.REPLY_VALUE,0),abi.NO_SPACE)
		}
		for &p in backing {
			for cap, i in p.task.caps {
				if cap.kind == .Request { drop_request(&p.task,u64(i)) }
			}
			testing.expect(t, p.task.extra == nil && !request_busy(&p.task.request))
		}
	}
	for &r in request_pool { testing.expect(t,!request_busy(&r)) }
}

@(test)
indefinite_pair_wait_allows_an_independent_escape :: proc(t: ^testing.T) {
	a, b, d: Peer
	client, first, second := setup_peer(&a), setup_peer(&b), setup_peer(&d)
	extra := Request{peer=second}
	client.extra, client.request.peer = &extra, first
	client.caps[2], client.caps[3] = {kind=.Request}, {kind=.Request,op=1}
	first.state, first.peer = .Calling, client
	second.state, second.peer = .Calling, client
	testing.expect_value(t,wait_any(client,12,abi.FOREVER),abi.DEADLOCK)
	testing.expect_value(t,wait_any(client,8,abi.FOREVER),abi.DEADLOCK)
	second.state, second.peer = .Ready, nil
	testing.expect_value(t,wait_any(client,12,abi.FOREVER),0)
	testing.expect(t, would_deadlock(second,client))
	client.events.due_ns = 42
	testing.expect(t, !would_deadlock(second,client))
}
