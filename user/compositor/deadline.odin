package compositor

import "os:protocol"

// Private to one output. Keep measured service costs separate from time
// spent waiting to combine paints. Every duration uses guest nanoseconds.
Output_Schedule :: struct {
	hint: protocol.Refresh_Hint,
	cost: [32]int,
	cursor: int,
	trace: protocol.Selection_Trace,
}

record_delivery :: proc "contextless" (s: ^Output_Schedule, h: protocol.Refresh_Hint, now: int) {
	start := s.trace.selected
	s.trace = {}
	s.hint = {}
	if start <= 0 || now < start || now >= 1<<61 || h.observed < start || h.observed > now ||
	   h.period < 3_000_000 || h.period > 50_000_000 ||
	   h.uncertainty < 0 || h.uncertainty > 250_000 || h.delivery <= 0 || h.delivery >= h.period ||
	   h.occupied < 0 || h.occupied > 1 || h.next <= h.observed || h.next-h.observed > h.period || now-start >= h.period { return }
	s.cost[s.cursor] = now-start+h.delivery
	s.cursor = (s.cursor+1)%len(s.cost)
	s.hint = h
}

// Only ordinary updates can wait. Freeze the cutoff at the first ready
// contributor, even when incoming messages keep the receiver busy.
plan_selection :: proc "contextless" (s: ^Output_Schedule, now: int, urgent: bool) {
	h := s.hint
	t := &s.trace
	if t.arrived == 0 {
		t.command, t.arrived = protocol.TRACE_COMMIT, now
		if h.period > 0 && now >= h.observed && now-h.observed <= 2*h.period {
			// Nearest-rank p95 is the maximum until sample 20,
			// then the second largest through sample 32.
			// One preemption must not stall the next half second.
			peak, tail, count := 0, 0, 0
			for cost in s.cost {
				if cost == 0 { continue }
				count += 1
				tail = max(tail, min(peak, cost))
				peak = max(peak, cost)
			}
			if count < 20 { tail = peak }
			// Include host dispatch and phase jitter in the margin.
			t.budget = tail+h.uncertainty+750_000
			// Be ready when the output can select another image. The
			// previous commit can still be behind an older presentation.
			// Targeting its successor's display time adds a whole period.
			target := h.next+h.occupied*h.period
			due := target-t.budget
			if tail > 0 && t.budget < h.period/2 && due > now {
				t.cutoff = min(due, now+h.period/2)
			}
		}
	}
	if urgent { t.cutoff = 0 }
}
