#+build !freestanding
package compositor

import "os:gesture"

// Full histories for a single reader. Only the event and result vocabulary
// is shared. No inbox, merge predicate, recognizer, projection or hit helper
// participates in computing expectations.
History_Step :: struct {
	slot: int,
	event: Input_Event,
	aim: gesture.Point,
	outcome: gesture.Result,
	back: int,
	required: bool,
}

History_Model :: struct {
	aim: gesture.Point,
	press, click: Input_Event,
	drag: bool,
	back, start: int,
}

// Paired 660 x 344 grid. The test document has 40 old rows and room
// for six rows above the separator. Keep these independent of the renderer.
history_item :: proc(p: gesture.Point) -> int {
	if p.x < 620 || p.x >= 652 || p.y < 92 || p.y >= 316 { return 0 }
	if p.y < 124 { return 1 }
	if p.y >= 284 { return 2 }
	return 3
}

history_distance :: proc(a, b: gesture.Point) -> i64 {
	return max(abs(a.x-b.x), abs(a.y-b.y))
}

history_gesture :: proc(m: ^History_Model, e: Input_Event) -> gesture.Result {
	item := history_item(e.point)
	if history_item(m.click.point) != item { m.click = {} }
	if e.kind == .Button_Down {
		m.press, m.start = e, m.back
		return .Press
	}
	if m.press.code == 0 { return .None }
	far := history_distance(m.press.point,e.point) > 4
	if e.kind == .Absolute {
		if !far && !m.drag { return .None }
		result := gesture.Result.Drag if m.drag else gesture.Result.Drag_Start
		m.drag, m.click = true, {}
		m.back = clamp(m.start + int(m.press.point.y-e.point.y)*40/136,0,40)
		return result
	}
	press, last, drag := m.press, m.click, m.drag
	m.press, m.click, m.drag = {}, {}, false
	if drag { return .Drag_End }
	if far || item == 0 || item != history_item(press.point) { return .Release }
	twice := last.code == press.code && last.generation == press.generation &&
	         press.time_ns-last.time_ns <= 400_000_000 && history_distance(last.point,press.point) <= 6
	if !twice { m.click = press }
	if item == 3 {
		m.back = (40*clamp(272-int(e.point.y),0,136)+68)/136
	} else {
		step := 40 if twice else 1
		m.back = clamp(m.back+(step if item == 1 else -step),0,40)
	}
	return .Double_Click if twice else .Click
}

// Process every sample, including motion invisible at the next action.
// A mark is an observation that must survive, independent of batch splits.
history_step :: proc(m: ^History_Model, slot: int, e: Input_Event, track := false) -> History_Step {
	s := History_Step{slot=slot,event=e,required=true}
	#partial switch e.kind {
	case .Relative:
		m.aim += e.point
		s.required = false
	case .Absolute:
		s.required = track && history_item(m.aim) != history_item(e.point)
		m.aim = e.point
	case .Wheel:
		m.back = clamp(m.back+int(e.point.y),0,40)
		m.press, m.click, m.drag = {}, {}, false
	case .Key_Down:
		if e.code == SCROLL_BACK || e.code == SCROLL_FORWARD || e.code == 13 {
			m.press, m.click, m.drag = {}, {}, false
		}
		if e.code == SCROLL_BACK { m.back = min(40,m.back+6) }
		if e.code == SCROLL_FORWARD { m.back = max(0,m.back-6) }
		if e.code == 13 { m.back = 0 }
	}
	if track && (e.kind == .Button_Down || e.kind == .Button_Up || e.kind == .Absolute) {
		if e.kind == .Button_Down { m.aim = e.point }
		s.outcome = history_gesture(m,e)
		if s.outcome == .Drag_Start { s.required = true }
	}
	s.aim, s.back = m.aim, m.back
	return s
}

History_Error :: enum { OK, Extra, Recipient, Order, Missing, Time, Authority, Action, Aim, Turn, Gesture, State }

// Each returned sample identifies the last contribution. Compare the whole
// path between observations by axis travel. Equal endpoints alone could hide
// an excursion, and counting records would reject valid batching.
History_Check :: struct {
	steps: []History_Step,
	at: int,
	aim: gesture.Point,
}

history_check :: proc(c: ^History_Check, slot: int, e: Input_Event, outcome: gesture.Result = .None, back := -1) -> History_Error {
	if c.at == len(c.steps) { return .Extra }
	path: gesture.Point
	prev := c.aim
	for i in c.at..<len(c.steps) {
		s := c.steps[i]
		want := s.event
		if slot != s.slot { return .Recipient }
		if want.sequence > e.sequence { return .Order }
		if want.generation != e.generation || want.mapping != e.mapping { return .Authority }
		if want.kind != e.kind || want.code != e.code || want.modifiers != e.modifiers { return .Action }
		for v,axis in s.aim { path[axis] += abs(v-prev[axis]) }
		prev = s.aim
		if want.sequence < e.sequence {
			if s.required { return .Missing }
			continue
		}
		if want.time_ns != e.time_ns { return .Time }
		for v,axis in s.aim { if path[axis] != abs(v-c.aim[axis]) { return .Turn } }
		if e.kind == .Relative {
			if c.aim+e.point != s.aim { return .Aim }
		} else if e.point != want.point { return .Aim }
		if s.outcome != outcome { return .Gesture }
		if back >= 0 && s.back != back { return .State }
		c.at, c.aim = i+1, s.aim
		return .OK
	}
	return .Order
}

history_done :: proc(c: History_Check) -> History_Error {
	return .OK if c.at == len(c.steps) else .Missing
}
