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
	// An exclusive owner grant is suspended until the exact use ends.
	suspended: [OBJECT_SLOTS]Object_Mapping
	loans: [OBJECT_SLOTS]struct {
		request: ^Request,
		reader: ^Task,
		reserve: int,
		orphan: Space,
	}

	owned_buffer :: proc "contextless" (s: ^Space) -> ^Memory_Object {
		for &o in bulk_store.objects { if o.owner == s { return &o } }
		return nil
	}

	init_buffer :: proc "contextless" (task: ^Task, cap: Cap, pages: u64) -> int {
		if task != &tasks[0] || cap.kind != .Control || cap.target.state != .Building { return abi.DENIED }
		s := &cap.target.space
		if owned_buffer(s) != nil { return abi.BUSY }
		id := create_object(&bulk_store, s, pages)
		if id < 0 { return id }
		rc := map_object(&bulk_store, s, id, s, abi.R|abi.W)
		if rc < 0 { destroy_object(owned_buffer(s)); return rc }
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
		suspended[buffer_slot(o)] = writer^
		remove_mapping(o, writer)
		return true
	}

	// Bind only an idle request slot. Submit can wake a waiting reader
	// immediately. Keep preparation, publication and rollback serialized
	// with cancellation and exit (currently one CPU with interrupts masked).
	begin_loan :: proc "contextless" (client: ^Task) -> int {
		o := owned_buffer(&client.space)
		if o == nil { return abi.DENIED }
		if request_busy(&client.request) || !freeze_writer(o) { return abi.BUSY }
		slot := buffer_slot(o)
		loans[slot].request = &client.request
		return slot
	}

	submit_buffer :: proc "contextless" (client: ^Task, endpoint: u64) -> int {
		slot := begin_loan(client)
		if slot < 0 { return slot }
		h := submit(client, endpoint, abi.REPLY_VALUE, 0)
		if h < 0 { end_loan(slot) }
		return h
	}

	// Only the accepted recipient can map. An asynchronous owner can
	// keep serving unrelated calls but has no access to the object.
	read_buffer :: proc "contextless" (server: ^Task, pages: u64) -> int {
		client := server.caller
		if client == nil { return abi.DENIED }
		o := owned_buffer(&client.space)
		if o == nil || pages != u64(o.pages) { return abi.DENIED }
		loan := &loans[buffer_slot(o)]
		async := client.request.peer == server
		if async {
			if loan.request != &client.request || client.request.ticket != 0 { return abi.DENIED }
			if loan.reader != nil { return abi.BUSY }
			// If the owner dies, its full restart budget must be available
			// even while this reader finishes. Hold capacity, never a copy.
			if o.owner.reservation != nil {
				cost := object_cost(pages)
				if free_count-held_frames < cost { return abi.NO_SPACE }
				held_frames += cost
				loan.reserve = cost
			}
			loan.reader = server
		} else {
			if client.state != .Calling || client.peer != server || client.frame.rcx != abi.CALL_BUFFER { return abi.DENIED }
			if !freeze_writer(o) { return abi.BUSY }
		}
		rc := map_object(&bulk_store, o.owner, o.id, &server.space, abi.R)
		if rc < 0 {
			if async { end_loan(buffer_slot(o)) } else { restore_buffer(client) }
			return rc
		}
		return buffer_address(o)
	}

	// REPLY, rejection and server exit all pass through wake. An exited
	// reader has already lost its mappings. Restoring the original owner
	// needs no allocation or new grant ID, even at identity exhaustion.
	restore_buffer :: proc "contextless" (client: ^Task) {
		o := owned_buffer(&client.space)
		if o == nil { return }
		restore_writer(o)
	}

	restore_writer :: proc "contextless" (o: ^Memory_Object) {
		saved := &suspended[buffer_slot(o)]
		if saved.space == nil { return }
		m := &o.mappings[0]
		if m.space != nil { remove_mapping(o, m) }
		for &entry, i in table(o.owner.user_pd)[o.first_pd:][:abi.private_tables(o.pages)] {
			entry = o.leaves[i]|BRANCH|NX
		}
		m^, saved^ = saved^, {}
	}

	end_loan :: proc "contextless" (slot: int) {
		o, loan := &bulk_store.objects[slot], &loans[slot]
		held_frames -= loan.reserve
		if o.owner == &loan.orphan { destroy_object(o) }
		else { restore_writer(o) }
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
		for loan, i in loans { if loan.reader == server { end_loan(i) } }
	}

	detach_loans :: proc "contextless" (task: ^Task) {
		release_reader(task)
		o := owned_buffer(&task.space)
		if o == nil { return }
		slot := buffer_slot(o)
		loan := &loans[slot]
		if loan.reader != nil {
			// No stale task pointers. The held capacity now covers the
			// owner's replacement, while the old pages stay allocated.
			o.owner = &loan.orphan
			held_frames -= loan.reserve
			loan.request, loan.reserve = nil, 0
		} else { loan^ = {} }
		suspended[slot] = {}
	}
}
