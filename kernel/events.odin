package kernel

import "os:abi"
import "base:intrinsics"

// A service publishes levels by full-width method ID. Keep them on the
// service so a grant made after publication sees the same level.
Events :: struct {
	methods: [abi.HANDLE_COUNT]u64,
	count: int,
	mask, releases: u64,
	due_ns: int, // FOREVER or an absolute time, including rounded legacy timeouts
	absolute: bool,
}

set_ready :: proc "contextless" (task: ^Task, cap: Cap, op, level: u64) -> int {
	if cap.kind != .Receive || cap.target != task { return abi.DENIED }
	if level > 1 { return abi.INVALID }
	e := &task.events
	for method, i in e.methods[:e.count] {
		if method != op { continue }
		if level == 0 {
			e.count -= 1
			e.methods[i] = e.methods[e.count]
		}
		return 0
	}
	if level == 0 { return 0 }
	if e.count == len(e.methods) { return abi.NO_SPACE }
	e.methods[e.count] = op
	e.count += 1
	return 0
}

// An accepted caller remains blocked until REPLY but has no queue ticket.
queued_for :: proc "contextless" (client, server: ^Task) -> bool {
	return client.state == .Calling && client.peer == server && client.call_ticket != 0
}

// CALL and SUBMIT share one receiver order. A second synchronous call
// from the same client to this peer is refused until submission finishes.
queue_ticket :: proc "contextless" (client, server: ^Task) -> ^u64 {
	if queued_for(client, server) { return &client.call_ticket }
	if r := pending_request(client, server); r != nil && r.ticket != 0 { return &r.ticket }
	return nil
}

// RECEIVE, receive readiness and handoff eligibility share this read-only scan.
pending_client :: proc "contextless" (server: ^Task, peers: []Task) -> ^Task {
	oldest: ^Task
	first: u64
	for &client in peers {
		ticket := queue_ticket(&client, server)
		if ticket != nil && (oldest == nil || ticket^ < first) {
			oldest, first = &client, ticket^
		}
	}
	return oldest
}

// Only a validated CALL that needs to queue advances the receiver's counter.
// Before wrap, compact the live tickets in order. The scratch array is
// bounded by the task table and never retained across a scheduling boundary.
next_ticket :: proc "contextless" (server: ^Task, peers: []Task) -> u64 {
	if server.last_ticket == max(u64) {
		ordered: [len(tasks)]^u64
		n := 0
		for &client in peers {
			ticket := queue_ticket(&client, server)
			if ticket == nil { continue }
			i := n
			for i > 0 && ordered[i-1]^ > ticket^ {
				ordered[i] = ordered[i-1]
				i -= 1
			}
			ordered[i] = ticket
			n += 1
		}
		for ticket, i in ordered[:n] { ticket^ = u64(i+1) }
		server.last_ticket = u64(n)
	}
	server.last_ticket += 1
	return server.last_ticket
}

// Indefinite single-child and single-request watches are explicit
// dependencies. A validated watch cannot change slots while parked.
watched_child :: proc "contextless" (task: ^Task, mask: u64, due: int) -> ^Task {
	if due != abi.FOREVER || mask == 0 || mask & (mask-1) != 0 { return nil }
	cap := &task.caps[intrinsics.count_trailing_zeros(mask)]
	if cap.kind == .Wait || cap.kind == .Control { return cap.target }
	if cap.kind == .Request {
		r := request_record(task, cap^)
		if r.result.kind == .None { return r.peer }
	}
	return nil
}

// Either request may break an indefinite two-request wait. A deadline,
// completed result or unrelated event source remains an escape path.
request_pair_wait :: proc "contextless" (task: ^Task, mask: u64, due: int) -> (^Task, ^Task) {
	if task.extra == nil || due != abi.FOREVER || intrinsics.count_ones(mask) != 2 { return nil, nil }
	a := task.caps[intrinsics.count_trailing_zeros(mask)]
	b := task.caps[intrinsics.count_trailing_zeros(mask & (mask-1))]
	if a.kind != .Request || b.kind != .Request { return nil, nil }
	if task.request.result.kind != .None || task.extra.result.kind != .None { return nil, nil }
	return task.request.peer, task.extra.peer
}

// Only branch for a pair of pending requests. Visit each reachable task
// once. A path to a runnable owner suffices for the whole wait to progress.
blocked_pair :: proc "contextless" (task, a, b: ^Task) -> bool {
	work: [len(tasks)]^Task
	work[0], work[1] = a, b
	n := 2
	reaches := false
	for i := 0; i < n; i += 1 {
		p := work[i]
		if p == task { reaches = true; continue }
		left, right: ^Task
		#partial switch p.state {
		case .Calling, .Waiting: left = p.peer
		case .Watching:
			left = watched_child(p, p.events.mask, p.events.due_ns)
			if left == nil { left, right = request_pair_wait(p, p.events.mask, p.events.due_ns) }
		}
		if left == nil { return false }
		for child in ([2]^Task{left,right}) {
			if child == nil { continue }
			seen := false
			for prior in work[:n] { if prior == child { seen = true; break } }
			if !seen && n < len(work) { work[n] = child; n += 1 }
		}
	}
	return reaches
}

// Check the proposed edge before changing either task. On this single CPU
// all links are stable until admission completes. A queued CALL counts even
// if a third party could later revoke it. Do not follow incoming reply links.
would_deadlock :: proc "contextless" (task, target: ^Task) -> bool {
	next := target
	for _ in 0..<len(tasks) {
		if next == nil { return false }
		if next == task { return true }
		#partial switch next.state {
		case .Calling, .Waiting:
			next = next.peer
		case .Watching:
			watch := next
			next = watched_child(watch, watch.events.mask, watch.events.due_ns)
			if next == nil {
				a, b := request_pair_wait(watch, watch.events.mask, watch.events.due_ns)
				if a != nil && b != nil { return blocked_pair(task,a,b) }
			}
		case:
			return false
		}
	}
	return false
}

// Return all ready bits without accepting calls, consuming data or reaping
// children. Validate the entire set even when the first bit is ready.
observe :: proc "contextless" (task: ^Task, mask, releases: u64) -> (abi.Wait_Result, int) {
	if mask == 0 || mask & 1 != 0 || mask >> len(task.caps) != 0 || releases &~ mask != 0 {
		return {}, abi.INVALID
	}
	result: abi.Wait_Result
	for &cap, i in task.caps {
		bit := u64(1) << uint(i)
		if mask & bit == 0 { continue }
		if cap.kind == .Closed {
			result.closed |= bit
			continue
		}
		if releases & bit != 0 {
			if cap.kind != .Endpoint { return {}, abi.DENIED }
			if !has_descendants(&cap, tasks[:]) { result.ready |= bit }
			continue
		}
		#partial switch cap.kind {
		case .Device_IRQ:
			if devices[cap.op].pending { result.ready |= bit }
		case .Interrupt:
			if serial_pending { result.ready |= bit }
		case .Host_Notice:
			when abi.OFFLINE_KIT {
				if !owns_notice(&notices, task, cap.op) { return {}, abi.DENIED }
				if notices.pending { result.ready |= bit }
			} else { return {},abi.DENIED }
		case .Receive:
			if task.caller != nil || task.abandoned { return {}, abi.BUSY }
			if pending_client(task, tasks[:]) != nil { result.ready |= bit }
		case .Request:
			if request_record(task, cap).result.kind != .None { result.ready |= bit }
		case .Control, .Wait:
			// The factory may still need to issue grants while watching
			// an exact child. Observation never consumes its completion.
			if cap.kind == .Control && (cap.target.state == .Building || cap.target.critical) { return {}, abi.DENIED }
			if cap.target.state == .Exited { result.ready |= bit }
		case .Endpoint:
			e := &cap.target.events
			for method in e.methods[:e.count] {
				if method == cap.op { result.ready |= bit; break }
			}
		case:
			return {}, abi.DENIED
		}
	}
	return result, 0
}

wait_result :: proc "contextless" (task: ^Task) -> ^abi.Wait_Result {
	return cast(^abi.Wait_Result)uintptr(buffer(task) + abi.WAIT_RESULT_OFFSET)
}

// The caller cannot recycle slots while parked. Revocation leaves a closed
// endpoint in place. Only a fully validated set can publish a result.
wait_handles :: proc "contextless" (task: ^Task, count: u64, time: int, release_count: u64, mode: u64 = abi.WAIT_RELATIVE, now: int = 0) -> int {
	wait_result(task)^ = {}
	if count == 0 || count > abi.HANDLE_COUNT || release_count > count { return abi.INVALID }
	mask, releases: u64
	for handle, i in handle_list(task)[:count] {
		if lookup(task, handle).kind == .Empty { return abi.DENIED }
		bit := u64(1) << uint(abi.slot_of(handle))
		if mask & bit != 0 { return abi.INVALID }
		mask |= bit
		if u64(i) >= count-release_count { releases |= bit }
	}
	return wait_any(task, mask, time, releases, mode, now)
}

wait_any :: proc "contextless" (task: ^Task, mask: u64, time: int, releases: u64 = 0, mode: u64 = abi.WAIT_RELATIVE, now: int = 0) -> int {
	absolute := mode == abi.WAIT_ABSOLUTE
	due := time
	if absolute {
		if time < 0 { return abi.INVALID }
	} else {
		if mode != abi.WAIT_RELATIVE || time < abi.FOREVER { return abi.INVALID }
		if time > 0 { due = tick_deadline(now, time) }
		if time == 0 { due = abi.FOREVER } // A poll has no deadline.
	}
	result, rc := observe(task, mask, releases)
	if rc != 0 { return rc }
	if due >= 0 && now >= due { result.flags = abi.WAIT_EXPIRED }
	if result != (abi.Wait_Result{}) || !absolute && time == 0 {
		when TRACE_SCHEDULER {
			if !absolute && time == 0 { trace_poll(now) }
		}
		wait_result(task)^ = result
		return 0
	}
	// Interrupts stay masked from the level check through parking.
	if child := watched_child(task, mask, due); child != nil && would_deadlock(task, child) {
		return abi.DEADLOCK
	}
	a, b := request_pair_wait(task, mask, due)
	if a != nil && b != nil && blocked_pair(task,a,b) { return abi.DEADLOCK }
	task.events.mask = mask
	task.events.releases = releases
	task.events.due_ns = due
	task.events.absolute = absolute
	task.state = .Watching
	return 0
}

// True only for a newly expired absolute wait. Readiness and expiry are
// sampled together, even if an endpoint has been revoked since parking.
check_events :: proc "contextless" (task: ^Task, now: int = 0) -> bool {
	e := &task.events
	result, rc := observe(task, e.mask, e.releases)
	expired := rc == 0 && e.due_ns >= 0 && now >= e.due_ns
	if expired { result.flags = abi.WAIT_EXPIRED }
	if rc == 0 && result == (abi.Wait_Result{}) { return false }
	wait_result(task)^ = result
	rotate := expired && e.absolute
	e.mask, e.releases, e.due_ns, e.absolute = 0, 0, abi.FOREVER, false
	wake(task, rc)
	return rotate
}
