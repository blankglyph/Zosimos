package shell

import "os:abi"
import rt "os:native"
import "os:protocol"
import fs "os:storage"

when #config(CONTENTION_TEST, false) {
	// A diagnostic owner with one live draft. Worker requests arrive on
	// SELF while the independent save occupies the outgoing request slot.
	layout_event :: proc "contextless" (expected, worker, save: int, edit: []u8 = nil) {
		due := rt.monotonic_ns()+10_000_000_000
		for {
			events, rc := rt.wait_until([]int{abi.SELF, worker, save, keyboard}, due)
			if rc != 0 || events.expired || events.result.closed != 0 || rt.is_ready(&events, save) { rt.exit(1) }
			if expected != keyboard && rt.is_ready(&events, expected) { return }
			// READ readiness may still be asserted just after taking the
			// only byte. Retry the read, preserving the original deadline.
			if !rt.is_ready(&events, keyboard) { rt.exit(1) }
			key: [1]u8
			n, status := rt.try_read(keyboard, key[:])
			if status == abi.WOULD_BLOCK { continue }
			if status != 0 || n != 1 || expected != keyboard || len(edit) != 1 { rt.exit(1) }
			edit[0] = key[0]
			return
		}
	}

	layout_pull :: proc "contextless" (q: ^protocol.Layout_Work, worker, save: int,
	                                    expected: protocol.Layout_Disposition = .Invalid) {
		layout_event(abi.SELF, worker, save)
		m, offers := rt.receive_offers(true)
		if m == nil || offers != 0 || m.op != protocol.LAYOUT_PULL { rt.exit(1) }
		if q.active == {} {
			if m.length != 0 || expected != .Invalid { rt.exit(1) }
			return
		}
		id: protocol.Layout_Job
		N :: size_of(protocol.Layout_Job)
		if m.length != N+1 { rt.exit(1) }
		copy((cast(^[N]u8)&id)[:], m.bytes[:N])
		if expected == .Invalid || protocol.finish_layout(q, id) != expected { rt.exit(1) }
		if expected == .Apply && (id.columns != 2 || m.bytes[N] != 3) { rt.exit(1) }
	}

	send_layout :: proc "contextless" (q: ^protocol.Layout_Work, draft: string) {
		id, ok := protocol.take_layout(q)
		if !ok || len(draft) == 0 || len(draft) > 255 || id.columns > 255 { rt.exit(1) }
		m := rt.message()
		m.length = u64(size_of(id)+len(draft))
		copy(m.bytes[:size_of(id)], (cast(^[size_of(id)]u8)&id)[:])
		copy(m.bytes[size_of(id):], transmute([]u8)draft)
		rt.reply(1)
	}

	measure_layout :: proc "contextless" () {
		// Use a fresh, fixed name in the disposable RAM guest. Keep the
		// saved snapshot distinct from edits made before acknowledgement.
		snapshot :: "draft"
		doc := fs.prepare_create(current.dir, "snapshot", false)
		gate := rt.mint_endpoint(1)
		if doc <= 0 || gate <= 0 { rt.exit(1) }
		provider := rt.launch_on(launcher, []rt.Grant{{"gate", gate}, {"document", doc}}, "save-probe")
		if provider <= 0 { rt.exit(1) }
		m, offers := rt.receive_offers()
		if m.op != 1 || offers != 1 { rt.exit(1) }
		service := rt.accept_endpoint(2, abi.REPLY_VALUE)
		if service <= 0 { rt.exit(1) }
		rt.reply(0)
		tx := fs.start_replace(service, 0, snapshot, 0)
		for tx.request > 0 {
			state := rt.wait_any([]int{tx.request, service})
			if rt.ready(state, service) { break }
			if !rt.ready(state, tx.request) { rt.exit(1) }
			fs.advance_replace(&tx)
		}
		if tx.request <= 0 || tx.packet.action != .Commit { rt.exit(1) }

		draft: [6]u8
		copy(draft[:], transmute([]u8)string(snapshot))
		q: protocol.Layout_Work
		link := rt.mint_endpoint(protocol.LAYOUT_PULL)
		grants := [1]rt.Grant{{"layout", link}}
		worker := rt.launch_on(launcher, grants[:], "layout-probe", "fault")
		if worker <= 0 || !protocol.request_layout(&q, 1, 1, 8) { rt.exit(1) }
		layout_pull(&q, worker, tx.request)
		send_layout(&q, string(draft[:5]))
		print("Save pending. Type z to edit.\r\n")
		layout_event(keyboard, worker, tx.request, draft[5:])
		if draft[5] != 'z' { rt.exit(1) }
		protocol.cancel_layout(&q)
		// Two rapid width changes for the same revision. Only the most
		// recent calculation may be dispatched after the late result.
		if !protocol.request_layout(&q, 1, 2, 5) || !protocol.request_layout(&q, 1, 2, 2) ||
		   rt.set_ready(protocol.LAYOUT_PULL, true) != 0 { rt.exit(1) }
		layout_pull(&q, worker, tx.request, .Discard)
		send_layout(&q, string(draft[:]))
		layout_pull(&q, worker, tx.request, .Apply)
		if q.last != 3 || !protocol.request_layout(&q, 1, 2, 2) { rt.exit(1) }
		send_layout(&q, string(draft[:]))
		layout_event(worker, worker, tx.request)
		fault, status := rt.wait(worker)
		if status != 0 || fault.kind != .Faulted || fault.fault.vector != 6 { rt.exit(1) }
		protocol.layout_worker_exited(&q)
		if rt.set_ready(protocol.LAYOUT_PULL, false) != 0 || rt.close(link) != 0 { rt.exit(1) }

		// Replace only after collecting the old worker, with a fresh grant.
		link = rt.mint_endpoint(protocol.LAYOUT_PULL)
		worker = rt.launch_on(launcher, []rt.Grant{{"layout", link}}, "layout-probe")
		if worker <= 0 || !protocol.request_layout(&q, 1, 2, 2) { rt.exit(1) }
		layout_pull(&q, worker, tx.request)
		send_layout(&q, string(draft[:]))
		layout_pull(&q, worker, tx.request, .Apply)
		rt.reply(0)
		layout_event(worker, worker, tx.request)
		done, exit_rc := rt.wait(worker)
		if exit_rc != 0 || done.kind != .Exited || done.exit_code != 0 || rt.close(link) != 0 { rt.exit(1) }
		if _, rc := rt.collect(tx.request); rc != abi.WOULD_BLOCK { rt.exit(1) }
		print("Worker recovered with ")
		print(string(draft[:]))
		print("\r\n")
		if rt.set_ready(1, true) != 0 || !rt.ready(rt.wait_any([]int{tx.request}), tx.request) { rt.exit(1) }
		fs.advance_replace(&tx)
		if tx.request != 0 || tx.status != 0 || tx.info.revision != 1 || tx.info.durable != 0 { rt.exit(1) }
		completed, provider_rc := rt.wait(provider)
		if provider_rc != 0 || completed.kind != .Exited || completed.exit_code != 0 { rt.exit(1) }
		if rt.set_ready(1, false) != 0 || rt.close(gate) != 0 { rt.exit(1) }
		if rt.close(service) != 0 || rt.close(doc) != 0 { rt.exit(1) }
		print("Saved original snapshot in RAM.\r\n")
	}
}
