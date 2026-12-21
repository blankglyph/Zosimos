package kernel

import "os:abi"

// Q35 test image only. The host reads this fixed buffer while the VM is
// stopped. No user mappings, new grants, console writes or tracing syscalls.
TRACE_SCHEDULER :: #config(TRACE_SCHEDULER, false)

when TRACE_SCHEDULER {
	Trace_Task :: struct {
		label: abi.Task_Label,
		user_ns, call_ns, denied_ns, denials, quanta, rotations, call_exhaustions, parked_exhaustions: int,
		requests, request_wait_ns: int,
	}
	Trace_Wait :: struct {
		slot, due, observed, dispatched: int,
		running, quantum, remaining, used, early, next: int,
	}
	schedule_log: struct {
		count, timers, writes, devices, idle_devices, idle_timers: int,
		scans, scan_ns, near_timer, near_device: int,
		usage: [len(tasks)]Trace_Task,
		waits: [32768]Trace_Wait,
	}
	trace_idle: bool
	trace_batch: int
	trace_pending: [len(tasks)]^Trace_Wait
	trace_request: [len(tasks)]int
	trace_expected: [len(tasks)]Budget

	trace_irq :: proc "contextless" (vector: u64) {
		if vector == 32 {
			schedule_log.timers += 1
			if trace_idle { schedule_log.idle_timers += 1 }
		} else {
			schedule_log.devices += 1
			if trace_idle { schedule_log.idle_devices += 1 }
		}
	}

	trace_charge :: proc "contextless" (entry, end: int, denied, exhausted: bool) {
		// Check every return, including a parked caller. Only time from
		// dispatch to the accounting boundary may change the balance.
		b := &trace_expected[current]
		b.remaining = max(0, b.remaining-(end-started_ns))
		if tasks[current].budget != b^ { panic_kernel("incorrect charge") }
		if exhausted { b^ = {remaining=turn_ns()} }
		u := &schedule_log.usage[current]
		u.user_ns += entry-started_ns
		u.call_ns += end-entry
		if !exhausted && b.remaining <= 1_000_000 {
			switch tasks[current].frame.vector {
			case 32: schedule_log.near_timer += 1
			case 48, 49, 50, 51, 52: schedule_log.near_device += 1
			}
		}
		if tasks[current].state == .Calling {
			u.requests += 1
			trace_request[current] = end
		}
		if denied {
			u.denials += 1
			u.denied_ns += end-entry
		}
		if exhausted {
			u.quanta += 1
			if tasks[current].frame.vector == 128 { u.call_exhaustions += 1 }
			if tasks[current].state != .Ready { u.parked_exhaustions += 1 }
		}
	}

	trace_expiry :: proc "contextless" (slot, due, now: int) {
		if schedule_log.count == len(schedule_log.waits) { panic_kernel("wait trace full") }
		w := &schedule_log.waits[schedule_log.count]
		schedule_log.count += 1
		w.slot, w.due, w.observed = slot, due, now
		w.running = -1 if trace_idle else current
		if !trace_idle {
			w.quantum = tasks[current].preemptions
			w.remaining = tasks[current].budget.remaining
			w.used = int(tasks[current].budget.rotated)
		}
		trace_pending[slot] = w
	}

	trace_rotation :: proc "contextless" () {
		trace_expected[current].rotated = true
		schedule_log.usage[current].rotations += 1
		// Mark the batch once, even if multiple waiters became ready.
		schedule_log.waits[schedule_log.count-1].early = 1
	}

	trace_dispatch :: proc "contextless" (slot, now: int) {
		trace_idle = false
		b := &trace_expected[slot]
		if b.remaining == 0 { b^ = {remaining=turn_ns()} }
		if tasks[slot].budget != b^ { panic_kernel("changed allowance") }
		u := &schedule_log.usage[slot]
		if u.label[0] == 0 { u.label = tasks[slot].label }
		if start := trace_request[slot]; start != 0 {
			u.request_wait_ns += now-start
			trace_request[slot] = 0
		}
		for trace_batch < schedule_log.count {
			schedule_log.waits[trace_batch].next = slot
			trace_batch += 1
		}
		if w := trace_pending[slot]; w != nil {
			w.dispatched = now
			trace_pending[slot] = nil
		}
	}
}
