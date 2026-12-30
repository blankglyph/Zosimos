#+build !freestanding
package kernel

import "core:testing"
import "os:abi"

// Use supplied clock samples so exact exhaustion and an overrun are distinct
// from a tiny positive balance. The Q35 guest checks the actual trap paths.
@(test)
exit_and_fault_close_the_running_interval :: proc(t: ^testing.T) {
	slot := len(tasks)-1
	task, owner := &tasks[slot], &growth_owners[slot]
	old, saved, which, start := task^, owner^, current, started_ns
	defer {
		task^, owner^, current, started_ns = old, saved, which, start
	}
	// Only the single-threaded bulk suite switches the global timer profile.
	// The classic suite also accepts synthetic deltas at its default rate.
	when abi.BULK {
		rate := ticks_per_slice
		defer ticks_per_slice = rate
	}
	when TRACE_SCHEDULER {
		exp, req, pending := trace_expected[slot], trace_request[slot], trace_pending[slot]
		usage, counts := schedule_log.usage[slot], schedule_log.retirement
		defer {
			trace_expected[slot], trace_request[slot], trace_pending[slot] = exp, req, pending
			schedule_log.usage[slot], schedule_log.retirement = usage, counts
		}
	}
	current, started_ns = slot, 1234
	for vector in ([2]u64{128, 6}) {
		result := abi.Completion{kind=.Exited}
		if vector == 6 { result = {kind=.Faulted, fault={vector=6}} }
		for drain in ([2]bool{false,true}) {
			for used in ([2]bool{false,true}) {
				for elapsed in ([4]int{0, 99_999, 100_000, 100_001}) {
					// PC sees no tick between the final dispatch and finish.
					when abi.BULK { ticks_per_slice = 0 if elapsed == 0 else 1 }
					open := turn_ns() if elapsed == 0 else 100_000
					task^, owner^ = {state=.Ready, frame={vector=vector}, budget={open,used}}, {}
					book: Growth
					if drain { owner.book = &book }
					when TRACE_SCHEDULER {
						trace_expected[slot] = task.budget
						schedule_log.usage[slot] = {}
					}
					testing.expect_value(t, begin_drain(task,result), drain)
					user := elapsed/2
					charge_exit(task, started_ns+user, started_ns+elapsed)
					left := max(0,open-elapsed)
					testing.expect(t, task.budget == Budget{left,used})
					testing.expect_value(t, task.preemptions, int(left == 0))
					when TRACE_SCHEDULER {
						u := schedule_log.usage[slot]
						testing.expect(t, u.user_ns == user && u.call_ns == elapsed-user)
						testing.expect_value(t, u.quanta, int(left == 0))
					}
					if drain {
						testing.expect(t, task.state == .Draining && task.completion == result)
						testing.expect_value(t, begin_turn(task), turn_ns() if left == 0 else left)
						testing.expect_value(t, task.budget.rotated, used && left > 0)
						testing.expect_value(t, early_rotation(task,true), !used || left == 0)
						testing.expect(t, !early_rotation(task,true))
						owner^ = {}
					}
					notify_exit(task,result,tasks[slot:])
					testing.expect(t, task.state == .Free && task.budget == Budget{})
					task.state = .Ready
					testing.expect(t, begin_turn(task) == turn_ns() && !task.budget.rotated)
				}
			}
		}
	}
}
