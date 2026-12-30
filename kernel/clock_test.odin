#+build !freestanding
package kernel

import "core:testing"
import "os:abi"

@(test)
pic_routes_leave_irq7_and_cascade_masked :: proc(t: ^testing.T) {
	for line in Pic_Line {
		testing.expect(t, line == .Host_Notice || line == .Serial)
		bit := u8(0x08) if line == .Host_Notice else u8(0x10)
		for i in 0..<256 {
			old := u8(i)
			testing.expect_value(t, pic_mask(old, line, false), old &~ bit)
			testing.expect_value(t, pic_mask(old, line, true), old | bit)
		}
	}
}

@(test)
clock_conversion_bounds_and_alarm_range :: proc(t: ^testing.T) {
	// A narrow sample may straddle the 24-bit PM wrap. A slow counter
	// read must be discarded even when the resulting rate looks plausible.
	mid, ok := calibration_point(0xff_fffe, 4)
	testing.expect(t, ok && mid == 1)
	mid, ok = calibration_point(100, 100+PM_HZ/20_000)
	testing.expect(t, ok && mid == 100+PM_HZ/40_000)
	_, ok = calibration_point(100, 101+PM_HZ/20_000)
	testing.expect(t, !ok)
	_, ok = calibration_point(35_795, 35_795+9_000)
	testing.expect(t, !ok)
	testing.expect_value(t, counter_ns(3_750_000_000, 2_500_000_000), 1_500_000_000)
	testing.expect_value(t, counter_ns(max(u64), 1_000_000), max(int))
	testing.expect_value(t, counter_ns(15_999_999_999, 16_000_000_000), 999_999_999)
	testing.expect_value(t, tick_deadline(QUANTUM_NS-1, 1), QUANTUM_NS)
	testing.expect_value(t, tick_deadline(QUANTUM_NS, 11), 3*QUANTUM_NS)
	testing.expect_value(t, tick_deadline(max(int), max(int)), max(int))
	testing.expect_value(t, alarm_count(0, 1000), 1)
	testing.expect_value(t, alarm_count(10_001, 1000), 2)
	testing.expect_value(t, alarm_count(max(int), 100_000_000), max(u32))
	testing.expect_value(t, alarm_count(QUANTUM_NS, 625_000), 625_000)
}

@(test)
retain_early_alarm_only_while_busy :: proc(t: ^testing.T) {
	// A later CPU limit should not cause another APIC write on every
	// synchronous handoff. Never delay an earlier deadline to do this.
	testing.expect(t, reuse_alarm(1, 3, 9, true))
	testing.expect(t, !reuse_alarm(1, 9, 3, true))
	testing.expect(t, !reuse_alarm(3, 3, 9, true))
	testing.expect(t, !reuse_alarm(1, abi.FOREVER, 9, true))
	testing.expect(t, reuse_alarm(1, 3, 3, false))
	testing.expect(t, !reuse_alarm(1, 3, 9, false))
	testing.expect(t, !reuse_alarm(1, 3, abi.FOREVER, false))
	testing.expect(t, reuse_alarm(1, abi.FOREVER, abi.FOREVER, false))
}

@(test)
one_shot_waits_and_rotation :: proc(t: ^testing.T) {
	a,b,c: Peer
	peers := [4]Task{setup_peer(&a)^, setup_peer(&b)^, setup_peer(&c)^, {state=.Sleeping}}
	service: Task
	peers[3].events.due_ns = QUANTUM_NS
	for &task, i in peers[:3] {
		task.caps[2] = Cap{kind=.Endpoint, target=&service}
		due := 3_000_000 if i != 2 else 5_000_000
		testing.expect_value(t, wait_any(&task, 4, due, 0, abi.WAIT_ABSOLUTE, 0), 0)
	}
	due, expired := scan_waits(peers[:], 1_000_000)
	testing.expect(t, !expired && due == 3_000_000)
	worker := Task{state=.Ready}
	begin_turn(&worker)
	testing.expect(t, !charge(&worker, 0, 3_000_000))
	due, expired = scan_waits(peers[:], 3_000_000)
	testing.expect(t, expired && due == 5_000_000 && early_rotation(&worker, expired))
	testing.expect(t, peers[0].state == .Ready && peers[1].state == .Ready && peers[2].state == .Watching)
	testing.expect(t, begin_turn(&worker) == 7_000_000 && worker.preemptions == 0)
	// A staggered expiry wakes the waiter without rotating the worker twice.
	due, expired = scan_waits(peers[:], 5_000_000)
	testing.expect(t, expired && !early_rotation(&worker, expired) && due == QUANTUM_NS)
	testing.expect(t, peers[3].state == .Sleeping)
	due, expired = scan_waits(peers[:], QUANTUM_NS)
	testing.expect(t, !expired && due == abi.FOREVER && peers[3].state == .Ready)
	// Insertion followed by cancellation leaves no opportunity for a stale IRQ.
	testing.expect_value(t, wait_any(&peers[0], 4, 30_000_000, 0, abi.WAIT_ABSOLUTE, QUANTUM_NS), 0)
	testing.expect_value(t, wait_any(&peers[1], 4, 20_000_000, 0, abi.WAIT_ABSOLUTE, QUANTUM_NS), 0)
	due, expired = scan_waits(peers[:], QUANTUM_NS)
	testing.expect(t, !expired && due == 20_000_000)
	peers[1].caps[2] = {kind=.Closed}
	due, expired = scan_waits(peers[:], 11_000_000)
	testing.expect(t, !expired && due == 30_000_000 && wait_result(&peers[1]).closed == 4)
	peers[0].state = .Exited
	due, expired = scan_waits(peers[:], 20_000_000)
	testing.expect(t, !expired && due == abi.FOREVER)
}

@(test)
budget_exhaustion_survives_block_and_interrupt :: proc(t: ^testing.T) {
	worker := Task{state=.Ready}
	other := Task{state=.Ready}
	testing.expect_value(t, begin_turn(&worker), QUANTUM_NS)
	testing.expect(t, early_rotation(&worker, true))
	// 6 ms user execution and 2 ms in a synchronous call. A device
	// interrupt and scheduler gap before resumption do not consume CPU.
	testing.expect(t, !charge(&worker, 0, 6_000_000))
	worker.state = .Calling
	testing.expect(t, !charge(&worker, 7_000_000, 9_000_000))
	testing.expect_value(t, begin_turn(&other), QUANTUM_NS)
	testing.expect(t, early_rotation(&other, true) && charge(&other, 9_000_000, 19_000_000))
	wake(&worker, 0)
	testing.expect_value(t, begin_turn(&worker), 2_000_000)
	for _ in 0..<10 {
		worker.state = .Calling
		testing.expect(t, !charge(&worker, 20_000_000, 20_100_000))
		wake(&worker, 0)
		begin_turn(&worker)
	}
	worker.state = .Watching
	wake(&worker, 0)
	testing.expect_value(t, begin_turn(&worker), 1_000_000)
	testing.expect(t, !early_rotation(&worker, true))
	worker.state = .Calling
	testing.expect(t, charge(&worker, 5_020_000_000, 5_021_000_000))
	wake(&worker, 0)
	testing.expect(t, worker.budget.remaining == 0 && worker.budget.rotated && worker.preemptions == 1)
	testing.expect(t, !early_rotation(&worker, true))
	testing.expect_value(t, begin_turn(&worker), QUANTUM_NS)
	testing.expect(t, !worker.budget.rotated)
	testing.expect(t, charge(&worker, 0, QUANTUM_NS+1) && worker.budget.remaining == 0)
}

@(test)
relative_irq_wait_at_tick_boundary :: proc(t: ^testing.T) {
	peer: Peer
	driver := setup_peer(&peer)
	driver.caps[2] = Cap{kind=.Device_IRQ, op=0}
	irq :: 1 << 2
	saved := devices[0].pending
	defer devices[0].pending = saved

	// The block driver asks for 10 ms. One nanosecond before the next
	// global tick, a relative wait can expire after just that nanosecond.
	now := QUANTUM_NS-1
	devices[0].pending = false
	testing.expect_value(t, wait_any(driver, irq, 10, now=now), 0)
	testing.expect(t, driver.state == .Watching && driver.events.due_ns == QUANTUM_NS)
	check_events(driver, now)
	testing.expect(t, driver.state == .Watching)
	check_events(driver, QUANTUM_NS)
	testing.expect(t, driver.state == .Ready)
	testing.expect_value(t, wait_result(driver)^, abi.Wait_Result{flags=abi.WAIT_EXPIRED})

	// A pending interrupt returns immediately. Observing it does not
	// acknowledge it or identify which device request completed.
	devices[0].pending = true
	testing.expect_value(t, wait_any(driver, irq, 10, now=QUANTUM_NS), 0)
	testing.expect(t, driver.state == .Ready && devices[0].pending)
	testing.expect_value(t, wait_result(driver)^, abi.Wait_Result{ready=irq})

	// If the interrupt and the deadline coincide, report both.
	devices[0].pending = false
	testing.expect_value(t, wait_any(driver, irq, 10, now=QUANTUM_NS), 0)
	testing.expect(t, driver.state == .Watching && driver.events.due_ns == 2*QUANTUM_NS)
	devices[0].pending = true
	check_events(driver, 2*QUANTUM_NS)
	testing.expect(t, driver.state == .Ready && devices[0].pending)
	testing.expect_value(t, wait_result(driver)^, abi.Wait_Result{ready=irq, flags=abi.WAIT_EXPIRED})
}

@(test)
absolute_irq_wait_after_stale_notification :: proc(t: ^testing.T) {
	peer: Peer
	peers := [1]Task{setup_peer(&peer)^}
	driver := &peers[0]
	// Use a different device from the relative wait test.
	driver.caps[2] = Cap{kind=.Device_IRQ, op=1}
	irq :: 1 << 2
	saved := devices[1].pending
	defer devices[1].pending = saved

	// An older notification is still pending at submission. Acknowledge
	// it and watch again just before the next global tick.
	start := QUANTUM_NS-2
	due := start+QUANTUM_NS
	devices[1].pending = true
	testing.expect_value(t, wait_any(driver, irq, due, mode=abi.WAIT_ABSOLUTE, now=start), 0)
	testing.expect_value(t, wait_result(driver)^, abi.Wait_Result{ready=irq})
	testing.expect(t, driver.state == .Ready && devices[1].pending)
	devices[1].pending = false
	testing.expect_value(t, wait_any(driver, irq, due, mode=abi.WAIT_ABSOLUTE, now=start+1), 0)
	next, expired := scan_waits(peers[:], QUANTUM_NS)
	testing.expect(t, driver.state == .Watching && next == due && !expired)

	// A fresh interrupt wakes the watcher before the original deadline.
	devices[1].pending = true
	next, expired = scan_waits(peers[:], QUANTUM_NS+1)
	testing.expect(t, driver.state == .Ready && next == abi.FOREVER && !expired)
	testing.expect_value(t, wait_result(driver)^, abi.Wait_Result{ready=irq})

	// If the ring is still incomplete, the same deadline applies even
	// when the next notification and expiry are observed together.
	devices[1].pending = false
	testing.expect_value(t, wait_any(driver, irq, due, mode=abi.WAIT_ABSOLUTE, now=QUANTUM_NS+2), 0)
	testing.expect(t, driver.state == .Watching)
	devices[1].pending = true
	next, expired = scan_waits(peers[:], due)
	testing.expect(t, driver.state == .Ready && next == abi.FOREVER && expired)
	testing.expect_value(t, wait_result(driver)^, abi.Wait_Result{ready=irq, flags=abi.WAIT_EXPIRED})
}
