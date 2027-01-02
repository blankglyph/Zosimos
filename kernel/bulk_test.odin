#+build !freestanding
package kernel

import "core:testing"
import "os:abi"

when abi.BULK {
	loan_peers: [2]Task

	@(test)
	loan_precedes_publication_to_waiting_reader :: proc(t: ^testing.T) {
		a, b: Peer
		owner, reader := request_pair(loan_peers[:], &a, &b)
		defer { loan_peers, bulk_store, loans = {}, {}, {} }
		owner_pd, reader_pd: Table
		owner.space.user_pd, reader.space.user_pd = u64(uintptr(&owner_pd)), u64(uintptr(&reader_pd))
		o := &bulk_store.objects[0]
		o^ = {owner=&owner.space, id=1, pages=1, first_pd=OBJECT_PD, leaves={0x1000,0,0,0}}
		bulk_store.last_id = 1
		testing.expect_value(t, map_object(&bulk_store, o.owner, 1, o.owner, abi.R|abi.W), 2)
		before := owner_pd

		// A busy slot must never turn an ordinary request into a loan.
		reader.state = .Receiving
		plain := submit(owner, 4, abi.REPLY_VALUE, 0)
		testing.expect(t, plain > 0 && reader.caller == owner)
		testing.expect_value(t, submit_buffer(owner, 4), abi.BUSY)
		testing.expect_value(t, read_buffer(reader, 1), abi.DENIED)
		testing.expect_value(t, reply(reader, 0, 0), 0)
		testing.expect_value(t, submit_buffer(owner, 4), abi.BUSY)
		testing.expect(t, owner_pd == before && loans[0] == {})
		testing.expect_value(t, collect_request(owner, u64(plain), 0), 0)

		// Pause after preparation. The writer is frozen but the reader
		// cannot discover or map the request until submission.
		reader.state = .Receiving
		testing.expect_value(t, begin_loan(owner, &owner.request), 0)
		testing.expect(t, loans[0].request == &owner.request && owner_pd == {})
		testing.expect(t, reader.caller == nil && pending_client(reader, loan_peers[:]) == nil)
		testing.expect_value(t, read_buffer(reader, 1), abi.DENIED)
		h := submit(owner, 4, abi.REPLY_VALUE, 0)
		testing.expect(t, h > 0 && reader.caller == owner && reader.state == .Ready)
		testing.expect_value(t, read_buffer(reader, 1), OBJECT_BASE)
		testing.expect(t, reader_pd[OBJECT_PD] == (o.leaves[0]|PRESENT|USER|NX) && owner_pd == {})
		testing.expect_value(t, reply(reader, 0, 0), 0)
		testing.expect(t, owner_pd == before && reader_pd == {} && loans[0] == {})
		testing.expect_value(t, collect_request(owner, u64(h), 0), 0)

		// The secondary request owns this loan. Collecting an unrelated
		// request must never restore write access or end the reader's grant.
		other: Task
		owner.caps[5] = {kind=.Endpoint,target=&other,op=55}
		message(owner).op = 55
		unrelated := submit(owner,5,abi.REPLY_VALUE,0)
		reader.state = .Receiving
		borrowed := submit_buffer(owner,4)
		testing.expect(t, unrelated > 0 && borrowed > 0 && owner.extra != nil && loans[0].request == owner.extra)
		testing.expect_value(t,read_buffer(reader,1),OBJECT_BASE)
		testing.expect_value(t,collect_request(owner,u64(unrelated),1),0)
		testing.expect(t, owner_pd == {} && reader_pd[OBJECT_PD] != 0)
		testing.expect_value(t,collect_request(owner,u64(borrowed),1),0)
		testing.expect(t, owner.extra == nil && loans[0].request == nil && owner_pd == {})
		testing.expect_value(t,reply(reader,0,0),abi.ABANDONED)
		testing.expect(t, owner_pd == before && reader_pd == {} && loans[0] == {})
	}

	@(test)
	request_buffer_withdrawal_and_abandonment :: proc(t: ^testing.T) {
		End :: enum { Withdraw, Pressure, Reply, Reader_Loss, Cancel, Owner_Loss }
		for prepaid in ([2]bool{false, true}) {
			for mode in End {
				a, b: Peer
				owner, reader := request_pair(loan_peers[:], &a, &b)
				owner_pd, reader_pd, leaves: Table
				reservation := Reservation{limit=2}
				owner.space.reservation = &reservation
				owner.space.user_pd, reader.space.user_pd = u64(uintptr(&owner_pd)), u64(uintptr(&reader_pd))
				o := &bulk_store.objects[0]
				o^ = {owner=&owner.space, id=1, pages=1, first_pd=OBJECT_PD, leaves={u64(uintptr(&leaves)),0,0,0}}
				bulk_store.last_id = 1
				old_free, old_held, old_entry := free_count, held_frames, free_list[3]
				defer {
					free_count, held_frames, free_list[3] = old_free, old_held, old_entry
					loan_peers, bulk_store, loans = {}, {}, {}
				}
				free_count, held_frames = 2, 0
				credit := Reservation{limit=2, held=2}
				if prepaid {
					reader.space.reservation = &credit
					held_frames = credit.held
					if mode == .Pressure { credit.held, held_frames = 1, 1 }
				}
				initial := held_frames
				testing.expect_value(t, map_object(&bulk_store, o.owner, 1, o.owner, abi.R|abi.W), 2)
				before := owner_pd
				testing.expect_value(t, submit_buffer(owner, 0), abi.DENIED)
				testing.expect(t, owner_pd == before && loans[0] == {})
				h := submit_buffer(owner, 4)
				testing.expect(t, h > 0 && owner.state == .Ready && owner_pd == {})
				testing.expect_value(t, submit_buffer(owner, 4), abi.BUSY)
				testing.expect_value(t, read_buffer(reader, 1), abi.DENIED)
				if mode != .Withdraw {
					testing.expect_value(t, deliver(reader, owner), 0)
					if mode == .Pressure {
						free_count = 1
						testing.expect_value(t, read_buffer(reader, 1), abi.NO_SPACE)
					} else {
						testing.expect_value(t, read_buffer(reader, 1), OBJECT_BASE)
						testing.expect(t, owner_pd == {} && reader_pd[OBJECT_PD]&WRITABLE == 0 && held_frames == 2)
						testing.expect_value(t, read_buffer(reader, 1), abi.BUSY)
						if prepaid { testing.expect_value(t, credit.held, 0) }
					}
				}
				switch mode {
				case .Withdraw:
					testing.expect_value(t, collect_request(owner, u64(h), 1), 0)
					testing.expect(t, request_result(owner).kind == .Rejected)
				case .Reply, .Pressure:
					testing.expect_value(t, reply(reader, 0, 0), 0)
					testing.expect_value(t, collect_request(owner, u64(h), 0), 0)
				case .Reader_Loss:
					detach_loans(reader)
					notify_exit(reader, {kind=.Exited}, loan_peers[:])
					testing.expect_value(t, collect_request(owner, u64(h), 0), 0)
					testing.expect(t, request_result(owner).kind == .Unknown)
				case .Cancel:
					testing.expect_value(t, collect_request(owner, u64(h), 1), 0)
					testing.expect(t, owner_pd == {} && reader_pd != {} && held_frames == 2)
					testing.expect_value(t, submit_buffer(owner, 4), abi.BUSY)
					testing.expect_value(t, reply(reader, 0, 0), abi.ABANDONED)
				case .Owner_Loss:
					detach_loans(owner)
					testing.expect(t, owned_buffer(&owner.space) == nil && held_frames == 2 && reservation.held == 2 && reader_pd != {})
					drop_request(owner, abi.slot_of(u64(h)))
					testing.expect_value(t, reply(reader, 0, 0), abi.ABANDONED)
					// The detached leaf returns both its frame and the data page.
					testing.expect(t, reader_pd == {} && o.owner == nil && free_count == 4)
				}
				if mode != .Owner_Loss { testing.expect(t, owner_pd == before && reader_pd == {}) }
				testing.expect_value(t, reservation.held, 2 if mode == .Owner_Loss else 0)
				testing.expect_value(t, held_frames, initial+reservation.held)
				if prepaid { testing.expect_value(t, credit.held, initial) }
			}
		}
	}

	@(test)
	retiring_reader_cannot_release_replacement_loan :: proc(t: ^testing.T) {
		for fault in ([2]bool{false, true}) {
			a, b, replacement, worker: Peer
			owner, reader := request_pair(loan_peers[:], &a, &b)
			old_pd, reader_pd, leaves, new_pd, worker_pd: Table
			old_free, old_entry := free_count, free_list[1]
			defer {
				free_count, free_list[1] = old_free, old_entry
				loan_peers, bulk_store, loans = {}, {}, {}
			}
			free_count = 0
			owner.space.user_pd, reader.space.user_pd = u64(uintptr(&old_pd)), u64(uintptr(&reader_pd))
			old := &bulk_store.objects[0]
			old^ = {owner=&owner.space, id=1, pages=1, first_pd=OBJECT_PD, leaves={u64(uintptr(&leaves)),0,0,0}}
			bulk_store.last_id = 1
			testing.expect_value(t, map_object(&bulk_store, old.owner, 1, old.owner, abi.R|abi.W), 2)
			reader.state = .Receiving
			h := submit_buffer(owner, 4)
			testing.expect(t, h > 0)
			testing.expect_value(t, read_buffer(reader, 1), OBJECT_BASE)

			// Follow retire_task ordering. The whole leaf stays charged
			// until the old reader stops using it.
			detach_loans(owner)
			detach_objects(&bulk_store, &owner.space)
			drop_request(owner, abi.slot_of(u64(h)))
			notify_exit(owner, {kind=.Faulted}, loan_peers[:])
			testing.expect(t, reader.abandoned && reader_pd != {} && free_count == 0)
			testing.expect(t, loans[0].request == nil && loans[0].writer == {} && old.owner == &loans[0].orphan)
			testing.expect_value(t, read_buffer(reader, 1), abi.DENIED)

			// Reuse the task, request address and numeric handle while
			// the old mapping remains live. Give this owner a new object.
			owner^ = setup_peer(&replacement)^
			server := setup_peer(&worker)
			owner.space.user_pd, server.space.user_pd = u64(uintptr(&new_pd)), u64(uintptr(&worker_pd))
			owner.caps[4] = Cap{kind=.Endpoint, target=server, op=55}
			message(owner).op = 55
			fresh := &bulk_store.objects[1]
			fresh^ = {owner=&owner.space, id=4, pages=1, first_pd=OBJECT_PD+OBJECT_TABLES, leaves={0x1000,0,0,0}}
			bulk_store.last_id = 4
			testing.expect_value(t, map_object(&bulk_store, fresh.owner, 4, fresh.owner, abi.R|abi.W), 5)
			before := new_pd
			server.state = .Receiving
			testing.expect_value(t, submit_buffer(owner, 4), h)
			testing.expect_value(t, read_buffer(server, 1), OBJECT_BASE+OBJECT_BYTES)
			mask := u64(1)<<uint(abi.slot_of(u64(h)))
			testing.expect_value(t, wait_any(owner, mask, abi.FOREVER), 0)
			if fault {
				detach_loans(reader)
				detach_objects(&bulk_store, &reader.space)
				notify_exit(reader, {kind=.Faulted}, loan_peers[:])
			} else {
				testing.expect_value(t, reply(reader, 0, 0), abi.ABANDONED)
				testing.expect_value(t, reply(reader, 0, 0), abi.INVALID)
			}
			check_events(owner)
			testing.expect(t, owner.state == .Watching && reader_pd == {} && free_count == 2)
			testing.expect(t, loans[0] == {} && old.owner == nil && new_pd == {} && worker_pd != {})
			testing.expect_value(t, reply(server, 42, 0), 0)
			check_events(owner)
			testing.expect(t, owner.state == .Ready && wait_result(owner).ready == mask)
			testing.expect(t, new_pd == before && worker_pd == {} && loans[1] == {} && free_count == 2)
			testing.expect_value(t, collect_request(owner, u64(h), 1), 0)
			testing.expect(t, request_result(owner)^ == abi.Request_Result{.Replied, 42})
			testing.expect_value(t, collect_request(owner, u64(h), 0), abi.DENIED)
		}
	}

	@(test)
	buffer_loan_ends_on_reply_or_reader_loss :: proc(t: ^testing.T) {
		// Supply synthetic directories. The test only installs and
		// withdraws their entries, it never accesses the leaf frames.
		defer { bulk_store, loans = {}, {} }
		owner_pd, reader_pd: Table
		owner, reader := &loan_peers[0], &loan_peers[1]
		defer { loan_peers = {} }
		owner.space.user_pd = u64(uintptr(&owner_pd))
		reader.space.user_pd = u64(uintptr(&reader_pd))
		o := &bulk_store.objects[0]
		o^ = {owner=&owner.space, id=1, pages=513, first_pd=OBJECT_PD, leaves={0x1000,0x2000,0,0}}
		bulk_store.last_id = 1
		testing.expect_value(t, map_object(&bulk_store, o.owner, 1, o.owner, abi.R|abi.W), 2)
		before := owner_pd
		owner.state, owner.peer = .Calling, reader
		stop := Cap{kind=.Task_Access,target=owner,op=abi.TERMINATE}
		testing.expect_value(t, read_buffer(reader, 513), abi.DENIED)
		reader.caller = owner
		testing.expect_value(t, read_buffer(reader, 513), abi.DENIED)
		owner.frame.rcx = abi.CALL_BUFFER
		testing.expect_value(t, read_buffer(reader, 512), abi.DENIED)
		testing.expect(t, owner_pd == before && reader_pd == {})
		for lost in ([2]bool{false,true}) {
			owner.state, owner.peer = .Calling, reader
			testing.expect_value(t, read_buffer(reader, 513), OBJECT_BASE)
			testing.expect_value(t, read_buffer(reader, 513), abi.BUSY)
			testing.expect_value(t, can_terminate(reader, stop), abi.BUSY)
			testing.expect(t, owner_pd == {})
			for i in 0..<2 {
				testing.expect(t, reader_pd[OBJECT_PD+i] == (o.leaves[i]|PRESENT|USER|NX))
			}
			// Reader teardown withdraws this mapping before waking the caller.
			if lost { remove_mapping(o, &o.mappings[0]) }
			wake(owner, abi.CLOSED if lost else 0)
			testing.expect(t, owner_pd == before && reader_pd == {} && o.mappings[0].id == 2)
			testing.expect_value(t, can_terminate(reader, stop), 0)
			testing.expect_value(t, read_buffer(reader, 513), abi.DENIED)
		}
		owner.state, owner.peer = .Calling, reader
		bulk_store.last_id = max(int)
		testing.expect_value(t, read_buffer(reader, 513), abi.NO_SPACE)
		testing.expect(t, owner_pd == before && reader_pd == {} && loans[0] == {})
	}
}

when abi.BULK {
	@(test)
	frame_and_save_keep_the_last_pair :: proc(t: ^testing.T) {
		// Model every other task using its full pair, including services.
		busy := new([len(tasks)-1]Peer)
		defer free(busy)
		servers: [2]Task
		defer {
			for &p in busy^ {
				for cap,i in p.task.caps {
					if cap.kind == .Request { drop_request(&p.task,u64(i)) }
				}
			}
			loan_peers,bulk_store,loans = {},{},{}
		}
		for &p in busy^ {
			c := setup_peer(&p)
			for &server,i in servers {
				c.caps[4+i] = {kind=.Endpoint,target=&server}
				testing.expect(t,submit(c,4+u64(i),abi.REPLY_VALUE,0) > 0)
			}
		}
		a,b,file: Peer
		owner,reader := request_pair(loan_peers[:],&a,&b)
		writer_pd,reader_pd: Table
		owner.space.user_pd,reader.space.user_pd = u64(uintptr(&writer_pd)),u64(uintptr(&reader_pd))
		o := &bulk_store.objects[0]
		o^ = {owner=&owner.space,id=1,pages=1,first_pd=OBJECT_PD,leaves={0x1000,0,0,0}}
		bulk_store.last_id = 1
		testing.expect_value(t,map_object(&bulk_store,o.owner,1,o.owner,abi.R|abi.W),2)
		before := writer_pd
		storage := setup_peer(&file)
		owner.caps[5] = {kind=.Endpoint,target=storage,op=55}
		// One slot cannot cover both tickets. Refusal must leave the writer
		// mapped. With exactly two free slots, no third handle is needed.
		for &cap in owner.caps[6:] { cap.kind = .Closed }
		owner.caps[3].kind = .Closed
		storage.state = .Receiving
		save := submit(owner,5,abi.REPLY_VALUE,5)
		testing.expect(t,save > 0 && storage.caller == owner)
		reader.state = .Receiving
		testing.expect_value(t,submit_buffer(owner,4),abi.NO_SPACE)
		testing.expect(t,writer_pd == before && loans[0] == {} && reader.caller == nil)
		owner.caps[3] = {}
		for _ in 0..<2 {
			message(owner).op = 55
			frame := submit_buffer(owner,4)
			testing.expect(t,frame > 0 && reader.caller == owner && writer_pd == {})
			testing.expect_value(t,read_buffer(reader,1),OBJECT_BASE)
			testing.expect_value(t,reply(reader,0,0),0)
			testing.expect_value(t,collect_request(owner,u64(frame),0),0)
			testing.expect(t,writer_pd == before && owner.extra == nil && loans[0] == {})
			testing.expect(t,owner.request.peer == storage && owner.request.result.kind == .None)
			reader.state = .Receiving
		}
		testing.expect_value(t,reply(storage,17,0),0)
		testing.expect_value(t,collect_request(owner,u64(save),0),0)
		testing.expect(t,request_result(owner)^ == abi.Request_Result{.Replied,17})
	}
}
