package display

import "os:abi"
import rt "os:native"
import "os:virtio"
import "os:protocol"

Timing_Sample :: struct {
	received, sent, serial, stamp, period, deviation, phase: u64,
}
Prediction :: struct {
	deadline, uncertainty, anchor, target, interval: u64,
}
Clock_Bound :: struct {
	arrival, departure, low, high: i64,
	min_rate, max_rate: i64,
}
Clock_Window :: struct {
	bounds: [256]Clock_Bound,
	count, next: int,
	end, serial, stamp, period: u64,
}

// Offset = guest minus host. Each exchange bounds it below at arrival
// and above at departure. Fit a constant rate over the most recent
// exchanges, rounding outward in parts per billion. Each older entry
// keeps the extrema of its pairs with all newer entries. Evicting the
// oldest removes exactly the obsolete pairs, so every update is linear.
RATE_UNIT :: 1_000_000_000
MAX_RATE :: 1_000_000

fit_clock :: proc "contextless" (w: ^Clock_Window, start, end: u64, s: Timing_Sample) -> (anchor, error: u64, rate: i64, ok: bool) {
	a, b := i64(s.received), i64(s.sent)
	low, high := i64(start)-a, i64(end)-b
	// Keep this exchange's own rate constraint until its eviction.
	own := i64(MAX_RATE)
	if b > a { own = min(own, ((high-low)*RATE_UNIT+(b-a)-1)/(b-a)) }
	lo, hi := i64(-MAX_RATE), own
	for &old, i in w.bounds[:w.count] {
		if i == w.next { continue }
		// The guest has one flush in flight. Bound products even for
		// arbitrary timestamps on the shared page.
		if a <= old.departure || b-old.arrival > 30_000_000_000 ||
		   abs(low-old.high) > 1_000_000_000 || abs(high-old.low) > 1_000_000_000 { return }
		l := (low-old.high)*RATE_UNIT
		h := (high-old.low)*RATE_UNIT
		da, db := a-old.departure, b-old.arrival
		old.min_rate = max(old.min_rate, (l-da+1)/da if l < 0 else l/da)
		old.max_rate = min(old.max_rate, (h+db-1)/db if h > 0 else h/db)
		lo, hi = max(lo, old.min_rate), min(hi, old.max_rate)
	}
	if lo > hi { return }
	w.bounds[w.next] = {a,b,low,high,-MAX_RATE,own}
	w.next = (w.next+1)%len(w.bounds)
	w.count = min(w.count+1,len(w.bounds))
	// All projections at departure and beyond increase with rate.
	low += (b-a)*lo/RATE_UNIT
	for old in w.bounds[:w.count] {
		low = max(low, old.low+(b-old.arrival)*lo/RATE_UNIT)
		high = min(high, old.high+(b-old.departure)*hi/RATE_UNIT)
	}
	if low > high+2 || b+low <= 0 { return }
	mid := low+(high-low)/2
	if b+mid > i64(end) { return }
	// The next refresh can be one full period after the guest
	// observes the reply. Allow for both the return leg and rounding.
	horizon := i64(s.period)+i64(end)-(b+mid)
	spread := max(i64(0), high-low)+(hi-lo)*horizon/RATE_UNIT
	return u64(b+mid), u64(spread/2+4)+s.deviation, (lo+hi)/2, true
}

predict_refresh :: proc "contextless" (w: ^Clock_Window, start, end: u64, s: Timing_Sample) -> Prediction {
	valid := false
	defer { if !valid { w.count, w.next, w.end = 0, 0, 0 } }
	limit :: 1<<61
	if start == 0 || end < start || end >= limit || end-start > 100_000_000 ||
	   s.received == 0 || s.sent < s.received || s.sent >= limit ||
	   s.sent-s.received > end-start || s.serial == 0 || s.stamp == 0 || s.stamp > s.sent ||
	   s.period < 3_000_000 || s.period > 50_000_000 || s.deviation > 250_000 ||
	   s.phase >= limit || (s.phase != 0 && abs(i64(s.phase)-i64(s.stamp)) > i64(s.period/4)) ||
	   s.sent-s.stamp > min(4*s.period, u64(100_000_000)) { return {} }
	if w.count > 0 {
		if start < w.end || s.serial < w.serial || s.stamp < w.stamp ||
		   (s.serial == w.serial) != (s.stamp == w.stamp) || s.period != w.period { return {} }
		if end-w.end > 100_000_000 { w.count, w.next = 0, 0 }
	}
	anchor, error, rate, ok := fit_clock(w, start, end, s)
	if !ok { return {} }
	age := (s.sent-s.stamp)+(end-anchor)
	if age > min(4*s.period, u64(100_000_000)) || age > end { return {} }
	valid = true
	w.serial, w.stamp, w.end, w.period = s.serial, s.stamp, end, s.period
	p := Prediction{anchor=anchor, uncertainty=error}
	// A skipped presentation invalidates phase, but the completed
	// exchange still bounds the clock offset while phase reacquires.
	if s.phase == 0 || error > 250_000 || s.phase > s.sent+end-anchor { return p }
	delta := s.period-(s.sent+end-anchor-s.phase)%s.period
	// Near the boundary the identity of the next refresh is ambiguous.
	if delta <= error || s.period-delta <= error { return p }
	p.target = s.sent+(end-anchor)+delta
	p.interval = u64(i64(s.period)+i64(s.period)*rate/RATE_UNIT)
	p.deadline = anchor+u64(i64(p.target-s.sent)+i64(p.target-s.sent)*rate/RATE_UNIT)
	return p
}

when abi.GPU_TIMING {
	timing_enabled: bool
	request: u64
	clock_window: Clock_Window
	refresh: protocol.Refresh_Hint
	selection: protocol.Selection_Trace

	// One request in flight. The presenter echoes its number last. No
	// retries or extra notifications if the reply is late or incomplete.
	timed_flush :: proc "contextless" (d: abi.Display_Layout, resource: u32) -> bool {
		host :: uintptr(abi.DEVICE_BASE+abi.GPU_TIMING_PAGE*abi.PAGE)
		guest :: host+abi.PAGE
		request += 1
		start := u64(rt.monotonic_ns())
		virtio.barrier()
		virtio.put(guest, request)
		virtio.barrier()
		if !command(FLUSH, {0,0,d.width,d.height,resource,0}) { return false }
		end := u64(rt.monotonic_ns())
		p: Prediction
		delivery, occupied: int
		if virtio.get(host, u64) == request {
			virtio.barrier()
			s := Timing_Sample{
				virtio.get(host+8, u64), virtio.get(host+16, u64),
				virtio.get(host+24, u64), virtio.get(host+32, u64),
				virtio.get(host+40, u64), virtio.get(host+48, u64), virtio.get(host+72, u64),
			}
			delivery, occupied = int(virtio.get(host+80, u64)), int(virtio.get(host+88, u64))
			virtio.barrier()
			if virtio.get(host, u64) == request { p = predict_refresh(&clock_window, start, end, s) }
		}
		refresh = {}
		if p.anchor == 0 { clock_window.count, clock_window.next, clock_window.end = 0, 0, 0 }
		if p.deadline > end {
			refresh = {int(end), int(p.deadline), int(p.interval), int(p.uncertainty), delivery, occupied}
		}
		// Return the observation on the following request for offline replay.
		virtio.put(guest+8, start)
		virtio.put(guest+16, end)
		virtio.put(guest+24, p.deadline)
		virtio.put(guest+32, p.uncertainty)
		virtio.put(guest+40, request)
		virtio.put(guest+48, p.anchor)
		virtio.put(guest+56, p.target)
		virtio.put(guest+64, u64(selection.arrived))
		virtio.put(guest+72, u64(selection.cutoff))
		virtio.put(guest+80, u64(selection.selected))
		virtio.put(guest+88, u64(selection.windows))
		virtio.put(guest+96, u64(selection.budget))
		selection = {}
		return true
	}
}
