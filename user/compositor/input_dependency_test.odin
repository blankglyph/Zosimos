#+build !freestanding
package compositor

import "core:testing"
import "os:abi"
import "os:protocol"

// Compare the same observations with immediate targeting, a delayed reply,
// and a question collected only after both keyboard transitions. One clock
// tick is deliberate. Sorting the final packet by timestamp cannot pass.
@(test)
dependent_keys_follow_each_point_even_on_a_clock_tie :: proc(t: ^testing.T) {
	for delay in 0..<3 {
		f: Route_Trial
		route_start(t,&f)
		route_aim(t,&f,300,505)
		s := &f.services[0]
		// Wrap the point ring between the two wheels.
		for _ in 0..<61 { route_report(t,&f,route_axis(0,300)) }
		reader_key(s,'z',false,f.clock)
		when_ns := f.clock+125_000
		route_accept(t,&f,WHEEL_UP)
		a: Point_Answer
		if delay != 2 { a = route_question(t,&f) }
		if delay == 0 { route_finish(t,&f,&a) }
		reader_key(s,SCROLL_FORWARD,false,when_ns)
		reader_key(s,'a',false,when_ns)
		f.clock -= 125_000
		route_accept(t,&f,WHEEL_UP)
		if delay == 0 {
			a = route_question(t,&f)
			route_finish(t,&f,&a)
		}
		reader_key(s,13,false,when_ns)
		got := route_read(t,&f,0,1)
		testing.expect(t,got.count == 1 && got.events[0].code == 'z')
		if delay != 0 {
			testing.expect(t,!reader_pending(s.reader))
			if delay == 2 { a = route_question(t,&f) }
			route_finish(t,&f,&a)
		}
		for code,i in ([5]u16{8,SCROLL_FORWARD,'a',8,13}) {
			if i == 3 && delay == 1 {
				testing.expect(t,route_read(t,&f,0).count == 0)
				a = route_question(t,&f)
				route_finish(t,&f,&a)
			}
			q := route_read(t,&f,0,1)
			e := q.events[0]
			testing.expectf(t,q.count == 1 && e.time_ns == u64(when_ns) && e.sequence == u64(i+2) &&
			                e.code == code && e.mapping == (11 if code == 8 else 0),
			                "delay=%d index=%d want=%d got=%v",delay,i,code,e)
		}
		testing.expect(t,!reader_pending(s.reader) && f.order.last == 6 && !reader_pending(f.services[1].reader))
	}
}

@(test)
eligible_typing_and_controls_progress_during_targeting :: proc(t: ^testing.T) {
	for slot in 0..<2 {
		f: Route_Trial
		route_start(t,&f)
		route_aim(t,&f,300+slot*720,505)
		route_accept(t,&f,WHEEL_UP)
		a := route_question(t,&f)
		route_key(t,&f,42,1)
		route_key(t,&f,30,1)
		got := route_read(t,&f,0)
		testing.expect(t,got.count == 1 && got.events[0].code == 'A')
		route_key(t,&f,42,0)
		route_key(t,&f,30,0)
		route_finish(t,&f,&a)
		got = route_read(t,&f,slot)
		testing.expect(t,got.count == 1 && got.events[0].mapping == u64(11+slot))
		route_accept(t,&f,LEFT_PRESS)
		a = route_question(t,&f)
		route_key(t,&f,28,1)
		s := &f.services[0]
		route_key(t,&f,29,1)
		route_key(t,&f,46,1)
		testing.expect(t,s.cancel && observe_input(s).cancel == 1 && !reader_pending(s.reader))
		route_key(t,&f,27,1)
		testing.expect(t,next_shortcut(s) == .Toggle_Focus && !s.active)
		route_finish(t,&f,&a)
		testing.expect(t,f.stream.selection == 0 && !reader_pending(s.reader) && !reader_pending(&f.readers[1]))
	}
}

@(test)
same_target_preserves_taps_and_translation_without_a_new_focus :: proc(t: ^testing.T) {
	f: Route_Trial
	route_start(t,&f)
	route_aim(t,&f,300,505)
	route_accept(t,&f,LEFT_PRESS)
	route_key(t,&f,42,1)
	route_key(t,&f,30,1)
	route_key(t,&f,30,0)
	route_key(t,&f,42,0)
	route_key(t,&f,30,1)
	route_key(t,&f,30,0)
	route_key(t,&f,28,1)
	testing.expect(t,route_read(t,&f,0).count == 0)
	a := route_question(t,&f)
	route_finish(t,&f,&a)
	q := route_read(t,&f,0)
	testing.expect(t,q.count == 3 && q.events[0].code == 'A' && q.events[1].code == 'a' &&
	                 q.events[2].code == 13 && q.events[2].generation == 3 && f.stream.selection == 0)
	route_report(t,&f,LEFT_RELEASE)
	testing.expect(t,route_read(t,&f,0).count == 0 && route_read(t,&f,1).count == 0)
}

@(test)
return_to_live_follows_the_earlier_track_release :: proc(t: ^testing.T) {
	for cancel in ([2]bool{false,true}) {
		f: Route_Trial
		route_start(t,&f)
		route_aim(t,&f,906,468)
		route_report(t,&f,LEFT_PRESS)
		route_accept(t,&f,LEFT_RELEASE)
		a := route_question(t,&f)
		route_key(t,&f,28,1)
		q := route_read(t,&f,0)
		testing.expect(t,q.count == 1 && q.events[0].kind == u16(Event_Kind.Button_Down))
		if cancel { route_key(t,&f,1,1) }
		route_finish(t,&f,&a)
		q = route_read(t,&f,0)
		if !cancel { testing.expect(t,q.events[0].kind == u16(Event_Kind.Button_Up)) }
		testing.expect(t,q.count == 2-u32(cancel) && q.events[1-int(cancel)].code == 13)
		testing.expect(t,!f.services[0].lost && !f.readers[0].box.held)
	}
}

@(test)
unresolved_press_loss_never_replays_a_pending_submission :: proc(t: ^testing.T) {
	for typed in ([2]bool{false,true}) {
		f: Route_Trial
		route_start(t,&f)
		route_aim(t,&f,1020,505)
		route_accept(t,&f,LEFT_PRESS)
		s := &f.services[0]
		if typed { route_key(t,&f,28,1) }
		a := route_question(t,&f)
		for &target in f.services { cancel_reader_pointer(&target) }
		withdraw_points(&f.stream)
		testing.expect(t,!finish_points(&f.stream,&f.group,&a,f.clock+1))
		testing.expect(t,!reader_pending(s.reader) && s.lost == typed && s.active != typed)
		if typed {
			testing.expect(t,s.changed && next_shortcut(s) == .Input_Lost && observe_input(s).lost == 1)
			route_key(t,&f,29,1)
			route_key(t,&f,27,1)
			testing.expect(t,next_shortcut(s) == .Toggle_Focus && s.reactivate)
			testing.expect(t,select_input(&f.group,1,4))
		}
		route_key(t,&f,48,1)
		q := route_read(t,&f,0)
		testing.expect(t,q.count == 1 && q.events[0].code == 'b' && q.events[0].generation == 3+u64(typed))
	}
}

@(test)
collection_never_renews_the_oldest_press :: proc(t: ^testing.T) {
	f: Route_Trial
	route_start(t,&f)
	route_aim(t,&f,1020,505)
	route_accept(t,&f,LEFT_PRESS)
	cut := f.clock+POINT_LIMIT_NS
	f.clock = cut-1
	a := route_question(t,&f)
	testing.expect(t,!finish_points(&f.stream,&f.group,&a,cut) && f.stream.selection == 0)
}

@(test)
waiting_keys_share_capacity_and_cannot_wrap_sequence :: proc(t: ^testing.T) {
	for exhausted in ([2]bool{false,true}) {
		f: Route_Trial
		route_start(t,&f)
		route_aim(t,&f,300,505)
		s := &f.services[0]
		route_accept(t,&f,WHEEL_UP)
		if exhausted { f.order.last = max(u64)-1 }
		reader_key(s,13,false,f.clock)
		if !exhausted {
			for _ in 1..<64 { reader_key(s,'x',false,f.clock) }
			reader_key(s,'x',true,f.clock)
			testing.expect(t,!s.lost && s.reader.box.queues[.Keys].suppressed == 1)
			reader_key(s,'y',false,f.clock)
		}
		testing.expect(t,!reader_pending(s.reader))
		a := route_question(t,&f)
		route_finish(t,&f,&a)
		testing.expect(t,s.lost && s.changed && !s.active && !reader_pending(s.reader))
		if exhausted { testing.expect(t,f.order.last == max(u64)) }
	}
}

@(test)
recovery_requires_both_edges_in_the_same_keyboard_interval :: proc(t: ^testing.T) {
	f: Route_Trial
	route_start(t,&f)
	r := &f.stream.recovery
	notice(&f.stream,.Spare)
	testing.expect(t,acknowledge_invitation(r,r.cue))
	finish_key_check(r)
	route_key(t,&f,87,1)
	testing.expect(t,refresh_target(&f.services[0],4))
	route_key(t,&f,87,0)
	testing.expect(t,!r.confirmed && r.armed)
	route_key(t,&f,87,1)
	route_key(t,&f,87,0)
	testing.expect(t,r.confirmed && !r.armed)
}

@(test)
invalid_packet_and_recovery_filter_cannot_stall_typing :: proc(t: ^testing.T) {
	f: Route_Trial
	route_start(t,&f)
	bad := [2]protocol.Pointer_Change{LEFT_PRESS,{3,2,1}}
	m := abi.Message{op=protocol.POINTER_READ,length=size_of(bad)}
	copy(m.bytes[:],(cast(^[size_of(bad)]u8)&bad)[:])
	testing.expect(t,!accept_points(&f.stream,1,&m,f.clock,&f.group))
	notice(&f.stream,.Release)
	route_accept(t,&f,LEFT_PRESS)
	filter_recovery(&f.stream)
	route_key(t,&f,28,1)
	q := route_read(t,&f,0)
	testing.expect(t,q.count == 1 && q.events[0].code == 13 && f.stream.count == 0)
}

@(test)
stale_selection_does_not_release_enter_to_the_old_reader :: proc(t: ^testing.T) {
	for fault in 0..<4 {
		f: Route_Trial
		route_start(t,&f)
		route_aim(t,&f,1020,505)
		route_accept(t,&f,LEFT_PRESS)
		a := route_question(t,&f)
		route_key(t,&f,28,1)
		switch fault {
		case 0: pause_target(&f.services[1])
		// Inconsistent answers are defensive controls. The trusted scene
		// does not normally corrupt just one member of its own reply.
		case 1: a.results[0].hit.mapping += 1
		case 2: a.origins[1][0] += 1
		case 3: a.windows[1] += 1
		}
		route_finish(t,&f,&a)
		s := &f.services[0]
		testing.expectf(t,s.lost && !s.active && s.changed && s.action == .Input_Lost && f.stream.selection == 0 &&
		                !reader_pending(s.reader) && !reader_pending(f.services[1].reader),"fault=%d",fault)
	}
}

@(test)
wheel_authority_stays_local_and_requires_a_consistent_hit :: proc(t: ^testing.T) {
	for fault in 0..<8 {
		f: Route_Trial
		route_start(t,&f)
		route_aim(t,&f,1020,505)
		route_accept(t,&f,WHEEL_UP)
		a := route_question(t,&f)
		switch fault {
		case 0: cancel_reader_pointer(&f.services[1])
		case 1: a.results[0].hit.mapping += 1
		case 2: a.origins[1][0] += 1
		case 3: a.windows[1] += 1
		case 4: f.readers[1].scroll = false
		case 5: f.services[1].fresh = 2
		case 6:
			route_key(t,&f,29,1)
			route_key(t,&f,27,1)
		case 7: testing.expect(t,refresh_target(&f.services[0],4))
		}
		route_finish(t,&f,&a)
		p := route_read(t,&f,1)
		testing.expectf(t,p.count == u32(fault == 7) && route_read(t,&f,0).count == 0,"fault=%d",fault)
		if p.count != 0 { testing.expect(t,p.events[0].mapping == 12 && p.events[0].y == 1) }
	}
}

@(test)
drag_and_chord_do_not_leak_wheels_after_unrelated_refresh :: proc(t: ^testing.T) {
	for button in 0..<3 {
		f: Route_Trial
		route_start(t,&f)
		route_aim(t,&f,906,468)
		route_report(t,&f,{1,protocol.POINTER_LEFT+u16(button),1})
		route_aim(t,&f,1020,505)
		route_accept(t,&f,WHEEL_UP)
		a := route_question(t,&f)
		testing.expect(t,refresh_target(&f.services[0],4))
		route_finish(t,&f,&a)
		route_report(t,&f,{1,protocol.POINTER_LEFT+u16(button),0})
		for slot in 0..<2 { testing.expect(t,route_read(t,&f,slot).count == 0) }
		route_report(t,&f,WHEEL_UP)
		testing.expect(t,route_read(t,&f,1).count == 1 && f.group.selected == 0)
	}
}

@(test)
new_interval_never_inherits_a_waiting_key_or_barrier :: proc(t: ^testing.T) {
	for selecting in ([2]bool{false,true}) {
		f: Route_Trial
		route_start(t,&f)
		route_aim(t,&f,1020,505)
		route_accept(t,&f,LEFT_PRESS if selecting else WHEEL_UP)
		route_key(t,&f,28,1)
		s := &f.services[0]
		old := route_request(s,1)
		testing.expect(t,!reader_pending(s.reader) && refresh_target(s,4))
		route_key(t,&f,30,1)
		m: abi.Message
		testing.expect(t,route_reply(s,old,&m) == abi.DENIED)
		got := route_read(t,&f,0)
		testing.expect(t,got.count == 1 && got.events[0].code == 'a' && got.events[0].generation == 4)
		a := route_question(t,&f)
		route_finish(t,&f,&a)
		testing.expect(t,route_read(t,&f,1).count == u32(!selecting) && f.stream.selection == 0)
		testing.expect(t,s.active && !s.lost && !reader_pending(s.reader))
	}
}

// One terminal per seed. The history sees every observed transition in
// order, including clicks on plain focused content (no client action).
// Replay the same prefix with no delay, split replies and full buffering.
// Fail at the first differing action, identifying its seed and prefix.
@(test)
seeded_dependent_history_is_invariant_under_question_splits :: proc(t: ^testing.T) {
	for seed in u32(1)..=32 {
		slot := int(seed%2)
		for schedule in 0..<3 {
			state := seed
			f: Route_Trial
			route_start(t,&f,slot)
			route_aim(t,&f,300+slot*720,505)
			m: History_Model
			steps: [48]History_Step
			n := 0
			for i in 0..<16 {
				choice := trace_draw(&state,4)
				if choice == 0 {
					route_accept(t,&f,LEFT_PRESS,LEFT_RELEASE)
				} else {
					step: i32 = 1 if choice == 1 else -1
					route_accept(t,&f,{2,8,u32(step)})
					steps[n] = history_step(&m,slot,{kind=.Wheel,generation=1,mapping=u64(11+slot),code=8,
					                                  point={0,i64(step)},time_ns=u64(f.clock),sequence=u64(n+1)})
					n += 1
				}
				a: Point_Answer
				if schedule == 0 || schedule == 1 && i%3 == 0 { a = route_question(t,&f) }
				if schedule == 0 { route_finish(t,&f,&a) }
				commands := [3]u16{SCROLL_BACK,SCROLL_FORWARD,13}
				for code in ([2]u16{commands[trace_draw(&state,3)],u16('a'+i)}) {
					f.clock += trace_draw(&state,2)
					reader_key(&f.services[slot],code,false,f.clock)
					steps[n] = history_step(&m,slot,{kind=.Key_Down,code=code,generation=3,
					                                  time_ns=u64(f.clock),sequence=u64(n+1)})
					n += 1
				}
				if schedule == 1 && i%3 == 0 { route_finish(t,&f,&a) }
			}
			for f.stream.count != 0 {
				a := route_question(t,&f)
				route_finish(t,&f,&a)
			}
			h := History_Check{steps=steps[:n]}
			for {
				q := route_read(t,&f,slot,1+seed%READER_TURN)
				if q.count == 0 { break }
				for e in q.events[:q.count] {
					err := history_check(&h,slot,route_sample(e))
					if !testing.expectf(t,err == .OK,"seed=%d schedule=%d prefix=%d got=%v mismatch=%v",
					                    seed,schedule,h.at,e,err) { return }
				}
			}
			testing.expect(t,history_done(h) == .OK && f.order.last == u64(n) &&
			                 f.services[slot].active && !reader_pending(&f.readers[1-slot]))
		}
	}
}

@(test)
uncollected_press_expires_and_repeats_cannot_catch_up :: proc(t: ^testing.T) {
	f: Route_Trial
	route_start(t,&f)
	route_aim(t,&f,300,505)
	route_accept(t,&f,LEFT_PRESS)
	s := &f.services[0]
	reader_key(s,'a',true,f.clock)
	q: Point_Question
	testing.expect(t,!ask_scene(&f.stream,&f.group,f.clock+POINT_LIMIT_NS,&q))
	testing.expect(t,s.reader.box.queues[.Keys].suppressed == 1 && !reader_pending(s.reader))
	cancel_reader_pointer(s)
	withdraw_points(&f.stream)
	testing.expect(t,!s.lost && s.active && !reader_pending(s.reader))
}

@(test)
a_clear_miss_is_distinct_from_a_retired_window :: proc(t: ^testing.T) {
	for retired in ([2]bool{false,true}) {
		f: Route_Trial
		route_start(t,&f)
		route_aim(t,&f,1020 if retired else 950,505)
		route_accept(t,&f,LEFT_PRESS)
		route_key(t,&f,28,1)
		if retired {
			pause_target(&f.services[1])
			f.scene.windows.ids[1] = 0
		}
		a := route_question(t,&f)
		testing.expect(t,a.results[0].slot == 0)
		route_finish(t,&f,&a)
		q := route_read(t,&f,0)
		testing.expect(t,f.services[0].lost == retired && q.count == u32(!retired) && f.stream.selection == 0)
		if !retired { testing.expect(t,q.events[0].code == 13 && f.services[0].active) }
	}
}

@(test)
exhausted_reader_epoch_cannot_revalidate_a_cancelled_press :: proc(t: ^testing.T) {
	for slot in 0..<2 {
		f: Route_Trial
		route_start(t,&f)
		route_aim(t,&f,1020,505)
		f.readers[slot].epoch = max(u64)
		route_accept(t,&f,LEFT_PRESS)
		a := route_question(t,&f)
		cancel_reader_pointer(&f.services[slot])
		route_finish(t,&f,&a)
		route_key(t,&f,30,1)
		q := route_read(t,&f,0)
		testing.expect(t,f.stream.selection == 0 && q.count == 1 && q.events[0].code == 'a')
	}
}
