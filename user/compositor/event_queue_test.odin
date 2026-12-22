#+build !freestanding
package compositor

import "core:testing"

test_inbox :: proc(t: ^testing.T, linked := true) -> Event_Inbox {
	box := Event_Inbox{drag_distance=4}
	testing.expect(t, bind_events(&box, .Keys, 1))
	testing.expect(t, bind_events(&box, .Pointer, 2, linked, 1))
	return box
}

@(test)
ordered_reads_return_immediately_and_reuse_both_queues :: proc(t: ^testing.T) {
	box := test_inbox(t)
	order: Event_Order
	out: [3]Input_Event
	testing.expect(t, read_events(&box, out[:]) == 0)
	for i in 0..<2*EVENT_CAPACITY {
		for e in ([2]Input_Event{
			{kind=.Key_Down, generation=1, time_ns=10},
			{kind=.Wheel, generation=2,mapping=1, time_ns=10, point={0,1}},
		}) { testing.expect_value(t, admit_event(&order, &box, e), .Queued) }
		testing.expect(t, read_events(&box, out[:1]) == 1 && out[0].kind == .Key_Down)
		testing.expect(t, out[0].sequence == u64(2*i+1))
		testing.expect(t, read_events(&box, out[:]) == 1 && out[0].kind == .Wheel)
		testing.expect(t, out[0].sequence == u64(2*i+2))
	}
}

@(test)
relative_burst_preserves_aim_at_fire_and_final_orientation :: proc(t: ^testing.T) {
	box := test_inbox(t)
	order: Event_Order
	reference, shot: i64
	// Event count, not a claim about achieved input rate.
	for i in 0..<8000 {
		if i == 3000 {
			shot = reference
			testing.expect_value(t, admit_event(&order, &box, {kind=.Button_Down,generation=2,mapping=1,point={shot,0}}), .Queued)
		}
		dx: i64 = 2 if i < 4000 else -1
		reference += dx
		rc := admit_event(&order, &box, {kind=.Relative,generation=2,mapping=1,point={dx,0},combine=true})
		if rc != .Combined && rc != .Queued { testing.expect(t, false); return }
	}
	out: [8]Input_Event
	n := read_events(&box, out[:])
	testing.expect_value(t, n, 4)
	aim: i64
	for e in out[:n] {
		if e.kind == .Relative { aim += e.point[0] }
		else { testing.expect(t, e.kind == .Button_Down && e.point[0] == shot && aim == shot) }
	}
	testing.expect(t, aim == reference && out[2].point[0] > 0 && out[3].point[0] < 0)
}

@(test)
absolute_drag_retains_first_crossing_and_turns :: proc(t: ^testing.T) {
	box := test_inbox(t)
	order: Event_Order
	admit_event(&order, &box, {kind=.Button_Down,generation=2,mapping=1})
	for x in ([]i64{1,2,1,5,6,8,3,0}) {
		admit_event(&order, &box, {kind=.Absolute,generation=2,mapping=1,point={x,0},time_ns=order.last,combine=true})
	}
	out: [12]Input_Event
	n := read_events(&box, out[:])
	expected := [6]i64{0,2,1,5,8,0}
	testing.expect_value(t, n, len(expected))
	for x, i in expected { testing.expect_value(t, out[i].point[0], x) }
	testing.expect(t, out[3].time_ns == 4 && out[5].sequence == 9)
}

@(test)
motion_never_combines_across_order_or_mapping_barriers :: proc(t: ^testing.T) {
	box := test_inbox(t)
	other := test_inbox(t)
	order: Event_Order
	e := Input_Event{kind=.Relative,generation=2,mapping=1,point={1,0},combine=true}
	testing.expect_value(t, admit_event(&order, &box, e), .Queued)
	admit_event(&order, &other, {kind=.Key_Up,generation=1})
	testing.expect_value(t, admit_event(&order, &box, e), .Queued)
	e.mapping = 2
	testing.expect_value(t, admit_event(&order, &box, e), .Stale)
	box.mapping = 2
	testing.expect_value(t, admit_event(&order, &box, e), .Queued)
	e.modifiers = 1
	testing.expect_value(t, admit_event(&order, &box, e), .Queued)
	e.combine = false
	testing.expect_value(t, admit_event(&order, &box, e), .Queued)
	e.combine = true
	e.point = {max(i64),0}
	testing.expect_value(t, admit_event(&order, &box, e), .Queued)
	e.point = {1,0}
	testing.expect_value(t, admit_event(&order, &box, e), .Queued)
	out: [8]Input_Event
	testing.expect(t, read_events(&box, out[:]) == 7 && out[5].point[0] == max(i64))
	testing.expect(t, read_events(&other, out[:]) == 1 && out[0].sequence == 2)
}

@(test)
reserved_space_keeps_edges_then_cancels_only_pointer :: proc(t: ^testing.T) {
	box := test_inbox(t)
	order: Event_Order
	out: [4]Input_Event
	admit_event(&order, &box, {kind=.Button_Down,generation=2,mapping=1})
	testing.expect(t, read_events(&box, out[:]) == 1)
	for _ in 0..<EVENT_FLOOR+EVENT_BURST-EDGE_RESERVE {
		testing.expect_value(t, admit_event(&order, &box, {kind=.Absolute,generation=2,mapping=1}), .Queued)
	}
	testing.expect_value(t, admit_event(&order, &box, {kind=.Absolute,generation=2,mapping=1,point={5,0}}), .Queued)
	testing.expect_value(t, admit_event(&order, &box, {kind=.Button_Up,generation=2,mapping=1}), .Queued)
	for _ in 0..<EDGE_RESERVE-2 {
		testing.expect_value(t, admit_event(&order, &box, {kind=.Wheel,generation=2,mapping=1}), .Queued)
	}
	admit_event(&order, &box, {kind=.Key_Up,generation=1})
	testing.expect_value(t, admit_event(&order, &box, {kind=.Wheel,generation=2,mapping=1}), .Lost)
	testing.expect(t, !event_current(&box, out[0]) && !bind_events(&box,.Pointer,2,false,1))
	testing.expect(t, bind_events(&box,.Pointer,3,false,1))
	testing.expect_value(t, admit_event(&order, &box, {kind=.Button_Up,generation=2,mapping=1}), .Stale)
	testing.expect(t, !event_current(&box, out[0]))
	testing.expect(t, read_events(&box, out[:]) == 1 && out[0].kind == .Key_Up)
}

@(test)
lost_keyboard_cancels_only_modifier_dependent_pointer :: proc(t: ^testing.T) {
	for linked in ([2]bool{false,true}) {
		box := test_inbox(t, linked)
		order: Event_Order
		admit_event(&order, &box, {kind=.Button_Down,generation=2,mapping=1,modifiers=1})
		for i in 0..<EVENT_FLOOR+EVENT_BURST {
			if i >= EVENT_FLOOR/2 {
				testing.expect_value(t, admit_event(&order, &box, {kind=.Repeat,generation=1}), .Suppressed)
			}
			testing.expect_value(t, admit_event(&order, &box, {kind=.Key_Down,generation=1}), .Queued)
		}
		testing.expect_value(t, admit_event(&order, &box, {kind=.Key_Up,generation=1}), .Lost)
		out: [2]Input_Event
		n := read_events(&box, out[:])
		if linked { testing.expect(t, n == 0 && !box.queues[.Pointer].active) }
		else { testing.expect(t, n == 1 && out[0].kind == .Button_Down && out[0].modifiers == 0) }
	}
}

@(test)
motion_limit_and_sequence_exhaustion_never_wrap :: proc(t: ^testing.T) {
	box := test_inbox(t)
	order: Event_Order
	for _ in 0..<EVENT_FLOOR+EVENT_BURST-EDGE_RESERVE {
		testing.expect_value(t, admit_event(&order, &box, {kind=.Relative,generation=2,mapping=1}), .Queued)
	}
	testing.expect_value(t, admit_event(&order, &box, {kind=.Relative,generation=2,mapping=1}), .Lost)
	order.last = max(u64)
	testing.expect_value(t, admit_event(&order, &box, {kind=.Key_Down,generation=1}), .Lost)
	testing.expect(t, order.last == max(u64) && !box.queues[.Keys].active)
}

@(test)
burst_profiles_protect_floors_and_can_only_be_set_before_binding :: proc(t: ^testing.T) {
	box: Event_Inbox
	for limits in ([]Event_Limits{{1,32,0},{32,8,0},{32,32,-1},{32,32,33},{32,max(int),0},{max(int),32,0}}) {
		testing.expect(t, !configure_events(&box,limits))
	}
	testing.expect(t, configure_events(&box,{16,48,8}))
	testing.expect(t, bind_events(&box,.Keys,1) && bind_events(&box,.Pointer,2,false,1))
	testing.expect(t, !configure_events(&box,{32,32,0}))
	order: Event_Order
	for _ in 0..<48 {
		testing.expect_value(t, admit_event(&order,&box,{kind=.Relative,generation=2,mapping=1}), .Queued)
	}
	for _ in 0..<16 {
		testing.expect_value(t, admit_event(&order,&box,{kind=.Key_Down,generation=1}), .Queued)
	}
	// The eight remaining records already belong to pointer transitions.
	testing.expect_value(t, admit_event(&order,&box,{kind=.Key_Up,generation=1}), .Lost)
	testing.expect(t, box.queues[.Pointer].active && box.queues[.Keys].losses == 1)
	testing.expect(t, bind_events(&box,.Keys,3))
	for _ in 0..<16 {
		testing.expect_value(t, admit_event(&order,&box,{kind=.Key_Down,generation=3}), .Queued)
	}
	for _ in 0..<EDGE_RESERVE {
		testing.expect_value(t, admit_event(&order,&box,{kind=.Wheel,generation=2,mapping=1}), .Queued)
	}
	testing.expect(t, box.used == 72 && box.edges == 0)
}

@(test)
mixed_bursts_keep_shot_and_turns_in_either_arrival_order :: proc(t: ^testing.T) {
	for keys_first in ([2]bool{false,true}) {
		box := test_inbox(t)
		order: Event_Order
		for keys in ([2]bool{keys_first,!keys_first}) {
			for i in 1..=40 {
				if keys {
					testing.expect_value(t, admit_event(&order,&box,{kind=.Key_Down,code=u16(i),generation=1}), .Queued)
					continue
				}
				dx: i64 = 1 if i%2 == 1 else -1
				testing.expect_value(t, admit_event(&order,&box,{kind=.Relative,generation=2,mapping=1,point={dx,0},combine=true}), .Queued)
				if i == 15 {
					for kind in ([2]Event_Kind{.Button_Down,.Button_Up}) {
						testing.expect_value(t, admit_event(&order,&box,{kind=kind,generation=2,mapping=1}), .Queued)
					}
				}
			}
		}
		testing.expect(t, box.queues[.Pointer].peak == 42 && box.queues[.Keys].peak == 40)
		batch: [7]Input_Event
		seen, keys, moves, shots := 0, 0, 0, 0
		aim: i64
		for {
			n := read_events(&box,batch[:])
			if n == 0 { break }
			for e in batch[:n] {
				seen += 1
				testing.expect(t, e.sequence == u64(seen))
				if e.kind == .Key_Down {
					keys += 1
					testing.expect(t, e.code == u16(keys))
				} else if e.kind == .Relative {
					moves += 1
					aim += e.point[0]
					testing.expect(t, aim == i64(moves%2))
				} else {
					testing.expect(t, moves == 15 && aim == 1)
					if e.kind == .Button_Down { shots += 1 }
				}
			}
		}
		testing.expect(t, seen == 82 && keys == 40 && moves == 40 && shots == 1 && aim == 0)
	}
}

@(test)
full_inbox_reuses_cancelled_chains_without_disturbing_other_readers :: proc(t: ^testing.T) {
	box, sibling := test_inbox(t, false), test_inbox(t)
	order: Event_Order
	out: [1]Input_Event
	for i in 0..<48 {
		for event in ([2]Input_Event{
			{kind=.Key_Down,generation=1,code=u16(i)},
			{kind=.Wheel,generation=2,mapping=1},
		}) { testing.expect_value(t, admit_event(&order,&box,event), .Queued) }
	}
	testing.expect(t, box.used == EVENT_CAPACITY)
	for g in u64(3)..=30 {
		cancel_events(&box,.Pointer)
		testing.expect(t, bind_events(&box,.Pointer,g,false,1))
		for _ in 0..<48 {
			testing.expect_value(t, admit_event(&order,&box,{kind=.Wheel,generation=g,mapping=1}), .Queued)
		}
		testing.expect_value(t, admit_event(&order,&sibling,{kind=.Relative,generation=2,mapping=1}), .Queued)
		testing.expect(t, read_events(&sibling,out[:]) == 1 && out[0].generation == 2)
	}
	testing.expect(t, box.used == EVENT_CAPACITY && box.queues[.Pointer].cancellations == 28)
	for i in 0..<48 {
		testing.expect(t, read_events(&box,out[:]) == 1 && out[0].kind == .Key_Down && out[0].code == u16(i))
	}
	for _ in 0..<48 {
		testing.expect(t, read_events(&box,out[:]) == 1 && out[0].kind == .Wheel && out[0].generation == 30)
	}
	testing.expect(t, read_events(&box,out[:]) == 0)
}

@(test)
combined_motion_retains_oldest_pending_age_and_latest_sample_time :: proc(t: ^testing.T) {
	box := test_inbox(t)
	order: Event_Order
	e := Input_Event{kind=.Relative,generation=2,mapping=1,combine=true,time_ns=10,point={1,0}}
	testing.expect_value(t, admit_event(&order,&box,e), .Queued)
	e.time_ns = 70
	testing.expect_value(t, admit_event(&order,&box,e), .Combined)
	testing.expect(t, pending_age(&box,.Pointer,100) == 90 && pending_age(&box,.Pointer,9) == 0)
	testing.expect(t, box.queues[.Pointer].combined == 1 && box.queues[.Pointer].peak == 1)
	out: [1]Input_Event
	testing.expect(t, read_events(&box,out[:]) == 1 && out[0].time_ns == 70 && out[0].point[0] == 2)
	testing.expect(t, pending_age(&box,.Pointer,100) == 0)
	e.time_ns = 99
	testing.expect(t, admit_event(&order,&box,e) == .Queued && pending_age(&box,.Pointer,100) == 1)
	cancel_events(&box,.Pointer)
	testing.expect(t, pending_age(&box,.Pointer,100) == 0)
}
