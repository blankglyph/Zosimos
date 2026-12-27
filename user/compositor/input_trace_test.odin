#+build !freestanding
package compositor

import "core:testing"
import "os:gesture"

// Fixed 32-bit stream, independent of test runner order and library RNGs.
trace_draw :: proc(state: ^u32, n: int) -> int {
	state^ = state^*1664525 + 1013904223
	return int(state^ >> 8)%n
}

trace_sample :: proc(kind: Event_Kind, code: u16, p: gesture.Point, at: u64) -> Input_Event {
	e := Input_Event{kind=kind,code=code,point=p,time_ns=at,generation=2,mapping=1,combine=true}
	if kind == .Key_Down || kind == .Key_Up { e.generation, e.mapping = 1,0 }
	return e
}

@(test)
history_rejects_misdelivery_stale_release_and_silent_path_loss :: proc(t: ^testing.T) {
	m: History_Model
	steps: [5]History_Step
	for e, i in ([5]Input_Event{
		trace_sample(.Button_Down,1,{632,200},1),
		trace_sample(.Absolute,1,{632,205},2),
		trace_sample(.Absolute,1,{632,209},3),
		trace_sample(.Absolute,1,{632,200},4),
		trace_sample(.Button_Up,1,{632,200},5),
	}) {
		sample := e
		sample.sequence = u64(i+1)
		steps[i] = history_step(&m,0,sample,true)
	}
	c := History_Check{steps=steps[:]}
	press := steps[0].event
	testing.expect_value(t,history_check(&c,1,press,.Press),.Recipient)
	bad := press
	bad.time_ns += 1
	testing.expect_value(t,history_check(&c,0,bad,.Press),.Time)
	bad = press
	bad.modifiers = 1
	testing.expect_value(t,history_check(&c,0,bad,.Press),.Action)
	bad = press
	bad.point.x -= 1
	testing.expect_value(t,history_check(&c,0,bad,.Press),.Aim)
	testing.expect_value(t,history_check(&c,0,press,.Press),.OK)
	testing.expect_value(t,history_check(&c,0,steps[2].event,.Drag_Start),.Missing)
	testing.expect_value(t,history_check(&c,0,steps[1].event,.Drag_Start),.OK)
	testing.expect_value(t,history_check(&c,0,steps[3].event,.Drag),.Turn)
	for s in steps[2:4] { testing.expect_value(t,history_check(&c,0,s.event,.Drag),.OK) }
	up := steps[4].event
	bad = up
	bad.generation -= 1
	testing.expect_value(t,history_check(&c,0,bad,.Drag_End),.Authority)
	testing.expect_value(t,history_check(&c,0,up,.Click),.Gesture)
	testing.expect_value(t,history_done(c),.Missing)
	testing.expect_value(t,history_check(&c,0,up,.Drag_End),.OK)
	testing.expect_value(t,history_check(&c,0,up,.Drag_End),.Extra)
}

Trace_Failure :: struct {
	error: History_Error,
	slot, at: int,
	got: Input_Event,
}

// Two diagnostic readers, one clock. Run the same history with immediate
// service and with either recipient paused. Never infer receipt from enqueue.
trace_replay :: proc(t: ^testing.T, events: []History_Step, pause: int) -> Trace_Failure {
	boxes := [2]Event_Inbox{test_inbox(t),test_inbox(t)}
	order: Event_Order
	raw: [2][dynamic]History_Step
	defer { for r in raw { delete(r) } }
	check: [2]History_Check
	for step in events { append(&raw[step.slot],step) }
	for &c,slot in check { c.steps = raw[slot][:] }
	batch: [6]Input_Event
	for s,i in events {
		result := admit_event(&order,&boxes[s.slot],s.event)
		if result != .Combined && result != .Queued { return {.Missing,s.slot,i,s.event} }
		for &box,slot in boxes {
			drain := i+1 == len(events)
			if slot == pause && !drain { continue }
			for {
				n := read_events(&box,batch[:1+i%len(batch)])
				for e in batch[:n] {
					err := history_check(&check[slot],slot,e)
					if err != .OK { return {err,slot,i,e} }
				}
				if n == 0 || !drain { break }
			}
		}
	}
	for c,slot in check {
		if history_done(c) != .OK { return {.Missing,slot,len(events),{}} }
	}
	return {}
}

@(test)
history_seeded_interleavings_preserve_each_reader :: proc(t: ^testing.T) {
	for seed in u32(1)..=128 {
		state := seed
		trace: [48]History_Step
		model: [2]History_Model
		shift, down: [2]bool
		for &s,i in trace {
			slot := trace_draw(&state,2)
			p := &model[slot]
			now := 1+u64(i/3)*125_000 // ties across both sources
			e: Input_Event
			switch trace_draw(&state,10) {
			case 0:
				shift[slot] = !shift[slot]
				e = trace_sample(.Key_Down if shift[slot] else .Key_Up,42,{},now)
			case 1:
				down[slot] = !down[slot]
				e = trace_sample(.Button_Down if down[slot] else .Button_Up,1,p.aim,now)
			case 2: e = trace_sample(.Wheel,8,{0,1 if i%2 == 0 else -1},now)
			case 3: e = trace_sample(.Key_Down,30,{},now)
			case:
				d := gesture.Point{i64(trace_draw(&state,7)-3),i64(trace_draw(&state,5)-2)}
				e = trace_sample(.Relative,1,d,now)
				if slot == 1 { e = trace_sample(.Absolute,1,p.aim+d,now) }
			}
			e.modifiers, e.sequence = u16(shift[slot]),u64(i+1)
			s = history_step(p,slot,e)
		}
		for pause in -1..=1 {
			f := trace_replay(t,trace[:],pause)
			if f.error == .OK { continue }
			// Shortest failing prefix with the same symptom and recipient.
			for end in 1..=len(trace) {
				small := trace_replay(t,trace[:end],pause)
				if small.error != f.error || small.slot != f.slot { continue }
				testing.expectf(t,false,"seed=%d pause=%d prefix=%d failure=%v",seed,pause,end,small)
				return
			}
			testing.expectf(t,false,"unstable seed=%d pause=%d failure=%v",seed,pause,f)
			return
		}
	}
}

@(test)
history_aim_at_ticks_shots_and_reversals :: proc(t: ^testing.T) {
	// Eight milliseconds per tick. Prevent combining across known cuts,
	// while delaying each read across several ticks and a shot.
	for kind in ([2]Event_Kind{.Relative,.Absolute}) {
		box := test_inbox(t)
		order: Event_Order
		model: History_Model
		for run in 0..<32 {
			raw: [512]History_Step
			check := History_Check{steps=raw[:],aim=model.aim}
			for &s,i in raw {
				now := u64(run*len(raw)+i+1)*125_000
				d := gesture.Point{2,-1} if i%106 < 53 else gesture.Point{-2,1}
				e := trace_sample(kind,1,model.aim+d if kind == .Absolute else d,now)
				if i == 83 || i == 281 { e = trace_sample(.Button_Down,1,model.aim,now) }
				if i == 126 || i == 402 { e = trace_sample(.Button_Up,1,model.aim,now) }
				if i == 154 || i == 203 { e = trace_sample(.Key_Down if i == 154 else .Key_Up,42,{},now) }
				e.modifiers = u16(i >= 154 && i < 203)
				e.sequence = u64(run*len(raw)+i+1)
				s = history_step(&model,0,e)
				if (i+1)%64 == 0 { s.required = true }
				e.combine = i%64 != 0
				rc := admit_event(&order,&box,e)
				if !testing.expectf(t,rc == .Queued || rc == .Combined,"kind=%v run=%d i=%d rc=%v",kind,run,i,rc) { return }
			}
			out: [6]Input_Event
			for {
				n := read_events(&box,out[:1+run%6])
				if n == 0 { break }
				for e in out[:n] {
					err := history_check(&check,0,e)
					if !testing.expectf(t,err == .OK,"kind=%v run=%d delivered=%v mismatch=%v",kind,run,e,err) { return }
				}
			}
			testing.expect_value(t,history_done(check),.OK)
			testing.expect(t,check.aim == model.aim && !box.held)
		}
		testing.expect(t,box.queues[.Pointer].combined > 0 && box.queues[.Pointer].losses == 0)
	}
}

@(test)
history_unknown_tick_is_not_reconstructible_from_latest_time :: proc(t: ^testing.T) {
	// A deliberately ineligible combine across an unannounced cut. Different
	// full histories become indistinguishable even with both axes available.
	collapsed := trace_sample(.Relative,1,{4,4},11)
	collapsed.sequence = 2
	for dx in ([2]i64{1,3}) {
		box := test_inbox(t)
		order: Event_Order
		m: History_Model
		raw: [2]History_Step
		for &s,j in raw {
			e := trace_sample(.Relative,1,{dx if j == 0 else 4-dx,2},u64(9+2*j))
			e.sequence = u64(j+1)
			s = history_step(&m,0,e)
			s.required = e.time_ns <= 10
			rc := admit_event(&order,&box,e)
			testing.expect(t,rc == .Queued || rc == .Combined)
		}
		out: [2]Input_Event
		n := read_events(&box,out[:])
		c := History_Check{steps=raw[:]}
		testing.expect(t,raw[0].aim == {dx,2})
		testing.expect_value(t,history_check(&c,0,collapsed),.Missing)
		if n == 1 {
			testing.expect_value(t,out[0],collapsed)
		} else {
			for e in out[:n] { testing.expect_value(t,history_check(&c,0,e),.OK) }
			testing.expect_value(t,history_done(c),.OK)
		}
	}
}

@(test)
history_modifier_loss_during_a_copied_batch :: proc(t: ^testing.T) {
	for linked in ([2]bool{false,true}) {
		box: Event_Inbox
		order: Event_Order
		// The small profile forces a late keyboard loss after a partial read.
		testing.expect(t,configure_events(&box,{2,9,1}))
		testing.expect(t,bind_events(&box,.Keys,1) && bind_events(&box,.Pointer,2,linked,1))
		for e in ([3]Input_Event{
			{kind=.Key_Down,code=42,generation=1,time_ns=1},
			{kind=.Button_Down,code=1,generation=2,mapping=1,modifiers=1,time_ns=2},
			{kind=.Button_Up,code=1,generation=2,mapping=1,modifiers=1,time_ns=3},
		}) { testing.expect_value(t,admit_event(&order,&box,e),.Queued) }
		batch: [2]Input_Event
		testing.expect(t,read_events(&box,batch[:]) == 2)
		testing.expect(t,batch[1].modifiers == u16(linked))
		for i in 0..<3 {
			testing.expect_value(t,admit_event(&order,&box,trace_sample(.Key_Down,30,{},u64(4+i))),.Queued)
		}
		testing.expect_value(t,admit_event(&order,&box,trace_sample(.Key_Up,42,{},7)),.Lost)
		testing.expect(t,!event_current(&box,batch[0]) && event_current(&box,batch[1]) == !linked)
		testing.expect(t,box.queues[.Keys].cancellations == 1 && box.queues[.Pointer].cancellations == u64(linked))
		testing.expect(t,read_events(&box,batch[:]) == int(!linked))
		if !linked { testing.expect(t,batch[0].kind == .Button_Up && batch[0].sequence == 3) }
	}
}
