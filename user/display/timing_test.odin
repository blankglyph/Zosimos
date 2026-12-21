#+build !freestanding
package display

import "core:testing"

@(test)
display_clock_is_advisory :: proc(t: ^testing.T) {
	// The host spent 2 ms copying. Only 200 us of round trip remain.
	s := Timing_Sample{1_000_000_000, 1_002_000_000, 7, 995_000_000, 16_666_666, 2_000, 995_000_000}
	w: Clock_Window
	p := predict_refresh(&w, 50_000_000, 52_200_000, s)
	testing.expect(t, p.deadline > 52_200_000 && p.deadline <= 52_200_000+s.period)
	testing.expect(t, p.anchor == 52_099_000 && p.uncertainty == 119_771)
	testing.expect(t, p.deadline == p.anchor+s.period-7_000_000)
	// A wider bracket may reuse recent evidence, within the drift allowance.
	s.received += 10_000_000
	s.sent += 10_000_000
	q := predict_refresh(&w, 59_000_000, 63_000_000, s)
	testing.expect(t, q.deadline > 63_000_000 && q.uncertainty > p.uncertainty)
	// Contradictory clocks reset the window. Don't wait for more data.
	s.received += 10_000_000
	s.sent += 10_000_000
	testing.expect(t, predict_refresh(&w, 73_000_000, 75_100_000, s) == {})
	testing.expect(t, w.count == 0)
	testing.expect(t, predict_refresh(&w, 69_000_000, 73_000_000, s).deadline == 0)
}

@(test)
reject_unreliable_display_clock :: proc(t: ^testing.T) {
	s := Timing_Sample{1_000_000_000, 1_002_000_000, 7, 995_000_000, 16_666_666, 2_000, 995_000_000}
	w: Clock_Window
	for i in 0..<9 {
		bad := s
		switch i {
		case 0: bad.serial = 0
		case 1: bad.period = 0
		case 2: bad.stamp = 800_000_000
		case 3: bad.stamp = bad.sent+1
		case 4: bad.sent = bad.received-1
		case 5: bad.sent = max(u64)
		case 6: bad.deviation = 250_001
		case 7: bad.received -= 300_000
		case 8: bad.period = max(u64)
		}
		testing.expect(t, predict_refresh(&w, 50_000_000, 52_200_000, bad) == {})
		testing.expect(t, w == {})
	}
	testing.expect(t, predict_refresh(&w, 51, 50, s) == {})
	testing.expect(t, predict_refresh(&w, 50, max(u64), s) == {})
	_ = predict_refresh(&w, 50_000_000, 52_200_000, s)
	s.serial -= 1
	testing.expect(t, predict_refresh(&w, 53_000_000, 55_200_000, s) == {})
	testing.expect(t, w.count == 0)
}

@(test)
clock_tracks_skew_and_expires_history :: proc(t: ^testing.T) {
	w: Clock_Window
	period :: 16_666_666
	for i: u64 = 0; i < 800; i += 1 {
		host := 1_000_000_000+i*period
		// Exact model with 200 ppm skew. Alternate narrow lower and
		// upper bounds with wider exchanges. Cross two ring wraps.
		guest := 100_000_000+i*period+i*period/5000
		rx := u64(40_000 if i%2 == 0 else 410_000)
		tx := u64(410_000 if i%2 == 0 else 40_000)
		s := Timing_Sample{host,host+1_000_000,i+1,host-4_000_000,period,2_000,host-4_000_000}
		p := predict_refresh(&w, guest-rx, guest+1_000_200+tx, s)
		testing.expect(t, p.anchor > 0)
		testing.expect(t, abs(i64(p.anchor)-i64(guest+1_000_200)) <= i64(p.uncertainty))
		if i >= 256 {
			testing.expect(t, w.count == 256 && p.uncertainty < 60_000 && p.deadline > 0)
			testing.expect(t, abs(i64(p.interval)-16_669_999) < 1000)
		}
	}
	bad := Timing_Sample{31_000_000_000,31_000_100_000,900,30_999_000_000,period,1_000,30_999_000_000}
	_ = predict_refresh(&w, 30_000_000_000, 30_000_200_000, bad)
	testing.expect(t, w.count == 1)
	bad.phase = max(u64)
	testing.expect(t, predict_refresh(&w, 30_000_000_000, 30_000_200_000, bad) == {} && w.count == 0)
}

@(test)
ambiguous_refresh_is_not_scheduled :: proc(t: ^testing.T) {
	w: Clock_Window
	s := Timing_Sample{1_000_000_000, 1_002_000_000, 7, 985_500_000, 16_666_666, 2_000, 985_500_000}
	p := predict_refresh(&w, 50_000_000, 52_200_000, s)
	testing.expect(t, p.anchor != 0 && p.deadline == 0 && p.uncertainty < 250_000)
}

@(test)
recover_phase_without_restarting_the_clock :: proc(t: ^testing.T) {
	w: Clock_Window
	period :: 16_666_666
	for i: u64 = 0; i < 4; i += 1 {
		host := 1_000_000_000+i*period
		guest := 50_000_000+i*period
		s := Timing_Sample{host,host+1_000_000,i+1,host-4_000_000,period,2_000,0}
		if i == 2 { s.phase = s.stamp }
		if i == 3 { s.period += 1 }
		p := predict_refresh(&w, guest, guest+1_100_000, s)
		if i == 3 {
			testing.expect(t, p == {} && w.count == 0)
		} else {
			testing.expect(t, w.count == int(i+1) && p.anchor > 0)
			testing.expect(t, (p.deadline != 0) == (i == 2))
		}
	}
}

@(test)
narrow_exchange_limits_future_rate :: proc(t: ^testing.T) {
	w: Clock_Window
	s := Timing_Sample{1_000_000_000, 1_001_000_000, 7, 995_000_000, 16_666_666, 2_000, 995_000_000}
	// No time left outside the provider. Positive skew is infeasible.
	p := predict_refresh(&w, 50_000_000, 51_000_000, s)
	testing.expect(t, p.anchor > 0 && w.bounds[0].max_rate == 0)
	s.received += 10_000_000
	s.sent += 10_000_000
	q := predict_refresh(&w, 59_000_000, 62_000_000, s)
	testing.expect(t, q.deadline > 0 && q.interval <= s.period && w.bounds[0].max_rate == 0)
}
