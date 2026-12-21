#+build !freestanding
package compositor

import "core:testing"
import "os:protocol"

@(test)
selection_wait_is_absolute_and_interruptible :: proc(t: ^testing.T) {
	s: Output_Schedule
	s.trace.selected = 10_000_000
	h := protocol.Refresh_Hint{11_000_000, 26_000_000, 16_666_666, 200_000, 2_000_000, 0}
	record_delivery(&s, h, 11_100_000)
	plan_selection(&s, 13_800_000, false)
	testing.expect(t, s.trace.budget == 4_050_000 && s.trace.cutoff == 21_950_000)
	plan_selection(&s, 14_000_000, false)
	testing.expect(t, s.trace.arrived == 13_800_000 && s.trace.cutoff == 21_950_000)
	plan_selection(&s, 15_000_000, true)
	testing.expect(t, s.trace.cutoff == 0)
	plan_selection(&s, 16_000_000, false)
	testing.expect(t, s.trace.cutoff == 0)
}

@(test)
untrusted_or_stale_timing_never_delays_output :: proc(t: ^testing.T) {
	for i in 0..<9 {
		s: Output_Schedule
		s.trace.selected = 10_000_000
		h := protocol.Refresh_Hint{11_000_000, 26_000_000, 16_666_666, 200_000, 2_000_000, 0}
		now := 14_000_000
		switch i {
		case 0: h = {}
		case 1: h.next = max(int)
		case 2: h.delivery = max(int)
		case 3: h.uncertainty = 250_001
		case 4: h.observed = -1
		case 5: now = 70_000_000 // idle
		case 6: now = 22_000_000 // missed cutoff
		case 7: h.period = 0
		case 8: h.delivery = 10_000_000 // preparation consumes too much of the period
		}
		record_delivery(&s, h, 11_100_000)
		plan_selection(&s, now, false)
		testing.expect(t, s.trace.cutoff == 0)
	}
}

@(test)
occupied_refresh_bounds_the_hold :: proc(t: ^testing.T) {
	s: Output_Schedule
	s.trace.selected = 10_000_000
	h := protocol.Refresh_Hint{11_000_000, 26_000_000, 16_666_666, 200_000, 2_000_000, 1}
	record_delivery(&s, h, 11_100_000)
	plan_selection(&s, 28_000_000, false)
	testing.expect(t, s.trace.cutoff == 28_000_000+h.period/2)
	record_delivery(&s, {}, 30_000_000)
	plan_selection(&s, 31_000_000, false)
	testing.expect(t, s.trace.cutoff == 0)
}

@(test)
one_slow_delivery_does_not_disable_a_stream :: proc(t: ^testing.T) {
	s: Output_Schedule
	h := protocol.Refresh_Hint{11_000_000, 26_000_000, 16_666_666, 200_000, 2_000_000, 0}
	for i in 0..<32 {
		s.trace.selected = 10_000_000
		record_delivery(&s, h, 11_100_000)
	}
	h.delivery = 10_000_000
	s.trace.selected = 10_000_000
	record_delivery(&s, h, 11_100_000)
	plan_selection(&s, 14_000_000, false)
	testing.expect(t, s.trace.budget == 4_050_000 && s.trace.cutoff == 21_950_000)
	s.trace.selected = 10_000_000
	record_delivery(&s, h, 11_100_000)
	plan_selection(&s, 14_000_000, false)
	testing.expect(t, s.trace.cutoff == 0)
}

@(test)
startup_uses_the_slowest_available_sample :: proc(t: ^testing.T) {
	s: Output_Schedule
	h := protocol.Refresh_Hint{11_000_000, 26_000_000, 16_666_666, 200_000, 2_000_000, 0}
	for i in 0..<2 {
		s.trace.selected = 10_000_000
		record_delivery(&s, h, 11_100_000)
		h.delivery += 1_000_000
	}
	plan_selection(&s, 14_000_000, false)
	testing.expect(t, s.trace.budget == 5_050_000 && s.trace.cutoff == 20_950_000)
}
