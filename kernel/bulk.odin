package kernel

import "os:abi"

// The host reads this bounded log with QMP only after the workload.
// Keep formatting, serial I/O and host clocks out of the timed path.
when abi.PRESENT_TRACE {
	frame_log: struct {
		count, overflow: int,
		records: [120000][5]int, // Three records per update for ten minutes at 60 Hz plus setup.
	}
}

// Reuse the protected object store. Init provisions a bounded object
// while constructing a sender. No graphics types or device mappings.
when abi.BULK {
	bulk_store: Object_Store
	// Each object slot owns one handoff. A synchronous call only saves
	// the writer. An asynchronous loan can outlive both the request and
	// its owner. Keep these transitions serialized with IPC and teardown.
	Buffer_Loan :: struct {
		writer: Object_Mapping,
		request: ^Request,
		reader: ^Task,
		reserve: int,
		reader_credit: int,
		orphan: Space,
	}
	loans: [OBJECT_SLOTS]Buffer_Loan

	owned_buffer :: proc "contextless" (s: ^Space) -> ^Memory_Object {
		for &o in bulk_store.objects { if o.owner == s && o.pending == 0 { return &o } }
		return nil
	}

	init_buffer :: proc "contextless" (task: ^Task, cap: Cap, pages, ticket: u64) -> int {
		if task != &tasks[0] || cap.kind != .Control || cap.target.state != .Building { return abi.DENIED }
		s := &cap.target.space
		if ticket == 0 {
			for &o in bulk_store.objects { if o.owner == s { return abi.BUSY } }
			return reserve_object(&bulk_store, s, pages, true)
		}
		o := object_ticket(&bulk_store, s, int(ticket))
		if o == nil || o.pending == 0 || u64(o.pages) != pages { return abi.DENIED }
		if rc := prepare_object(o); rc != 0 { return rc }
		// The unstarted child has no other buffer. Publish all entries
		// and the pre-reserved writer grant in this final trap.
		entries := table(s.user_pd)[o.first_pd:][:abi.private_tables(o.pages)]
		for entry in entries {
			if entry != 0 { destroy_object(o); return abi.BUSY }
		}
		for &entry, i in entries { entry = o.leaves[i]|BRANCH|NX }
		o.mappings[0] = {s, o.id+1, true}
		return 0
	}

	buffer_address :: proc "contextless" (o: ^Memory_Object) -> int {
		return abi.USER_BASE+(o.first_pd<<21)
	}

	buffer_slot :: proc "contextless" (o: ^Memory_Object) -> int {
		return (o.first_pd-OBJECT_PD)/OBJECT_TABLES
	}

	freeze_writer :: proc "contextless" (o: ^Memory_Object) -> bool {
		writer := &o.mappings[0]
		if writer.space != o.owner || !writer.write { return false }
		loans[buffer_slot(o)].writer = writer^
		remove_mapping(o, writer)
		return true
	}

	// Bind only an idle request slot. Submit can wake a waiting reader
	// immediately. Keep preparation, publication and rollback serialized
	// with cancellation and exit (currently one CPU with interrupts masked).
	begin_loan :: proc "contextless" (client: ^Task, r: ^Request) -> int {
		o := owned_buffer(&client.space)
		if o == nil { return abi.DENIED }
		if request_busy(r) || !freeze_writer(o) { return abi.BUSY }
		slot := buffer_slot(o)
		loans[slot].request = r
		return slot
	}

	submit_buffer :: proc "contextless" (client: ^Task, endpoint: u64) -> int {
		return submit_request(client, endpoint, abi.REPLY_VALUE, 0, true)
	}

	// Only the accepted recipient can map. An asynchronous owner can
	// keep serving unrelated calls but has no access to the object.
	read_buffer :: proc "contextless" (server: ^Task, pages: u64) -> int {
		client := server.caller
		if client == nil { return abi.DENIED }
		o := owned_buffer(&client.space)
		if o == nil || pages != u64(o.pages) { return abi.DENIED }
		loan := &loans[buffer_slot(o)]
		if r := pending_request(client, server); r != nil {
			if loan.request != r || r.ticket != 0 { return abi.DENIED }
			if loan.reader != nil { return abi.BUSY }
			// If the owner dies, its full restart budget must be available
			// even while this reader finishes. Hold capacity, never a copy.
			if o.owner.reservation != nil {
				cost := object_cost(pages)
				// A running reader can commit its own unused role credit.
				// It stays globally held until the read ends or the owner's
				// restart consumes it. No second allocation during repaint.
				if credit := server.space.reservation; credit != nil && credit.held >= cost {
					credit.held -= cost
					loan.reader_credit = cost
				} else {
					if free_count-held_frames < cost { return abi.NO_SPACE }
					held_frames += cost
					loan.reserve = cost
				}
			}
			loan.reader = server
		} else {
			if client.state != .Calling || client.peer != server || client.frame.rcx != abi.CALL_BUFFER { return abi.DENIED }
			if !freeze_writer(o) { return abi.BUSY }
		}
		rc := map_object(&bulk_store, o.owner, o.id, &server.space, abi.R)
		if rc < 0 {
			end_loan(buffer_slot(o))
			return rc
		}
		return buffer_address(o)
	}

	// A synchronous call can finish without the server ever mapping.
	restore_buffer :: proc "contextless" (client: ^Task) {
		o := owned_buffer(&client.space)
		if o == nil { return }
		slot := buffer_slot(o)
		if loans[slot].writer.space != nil { end_loan(slot) }
	}

	// Rollback, reply and reader exit converge here. Revoke the reader
	// before restoring write access or reclaiming storage. On one CPU
	// remove_mapping completes that barrier before returning. Concurrent
	// entry would require remote invalidation and lifetime revalidation.
	end_loan :: proc "contextless" (slot: int) {
		o, loan := &bulk_store.objects[slot], &loans[slot]
		if o.owner == &loan.orphan {
			destroy_object(o)
			// The replacement used the overlap. The orphan's actual
			// retirement restores it before the reader can take more work.
			held_frames += loan.reader_credit
		} else {
			m := &o.mappings[0]
			if m.space != nil { remove_mapping(o, m) }
			// Restore the saved grant even at identity exhaustion.
			for &entry, i in table(o.owner.user_pd)[o.first_pd:][:abi.private_tables(o.pages)] {
				entry = o.leaves[i]|BRANCH|NX
			}
			m^ = loan.writer
		}
		if loan.reader_credit != 0 {
			// release_reader runs before the reader loses its address space.
			loan.reader.space.reservation.held += loan.reader_credit
		}
		held_frames -= loan.reserve
		loan^ = {}
	}

	// Cancellation can drop the reply obligation, never a live read.
	// The abandoned server must still reply or exit before reuse.
	finish_loan :: proc "contextless" (r: ^Request, kind: abi.Request_Kind) {
		for &loan, i in loans {
			if loan.request != r { continue }
			loan.request = nil
			if kind != .Unknown || loan.reader == nil { end_loan(i) }
			return
		}
	}

	release_reader :: proc "contextless" (server: ^Task) {
		for &loan, i in loans { if loan.reader == server { end_loan(i) } }
	}

	detach_loans :: proc "contextless" (task: ^Task) {
		release_reader(task)
		o := owned_buffer(&task.space)
		if o == nil { return }
		slot := buffer_slot(o)
		loan := &loans[slot]
		if loan.reader != nil {
			// Transfer the overlap to the producer's restart reservation
			// before private cleanup can yield. It is already in held_frames.
			// destroy_space will restore only the remaining difference.
			// Keep reader_credit until the last read releases the old pages.
			if restart := task.space.reservation; restart != nil {
				restart.held += loan.reserve + loan.reader_credit
			}
			o.owner = &loan.orphan
			loan.writer, loan.request, loan.reserve = {}, nil, 0
		} else { loan^ = {} }
	}
}
