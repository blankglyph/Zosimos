#+build !freestanding
package compositor

import "core:testing"
import "os:abi"
import "os:protocol"

@(test)
selection_interruption_preserves_inactivity :: proc(t: ^testing.T) {
	for active in ([2]bool{false,true}) {
		f: Route_Trial
		route_start(t,&f)
		s := &f.services[0]
		s.active = active
		publish_tasks(f.group.targets,{ids={11,12,0}})
		task_press(s,&f.stream,.Second)
		testing.expect(t,s.action == .Point_Window && !s.active)
		cancel_point_selection(s)
		testing.expect(t,s.active == active && s.action == .None && !s.lost)
	}
}

@(test)
named_choices_retain_only_uncertainty :: proc(t: ^testing.T) {
	for keyboard in ([2]bool{false,true}) {
		f: Route_Trial
		route_start(t,&f)
		s := &f.services[0]
		publish_tasks(f.group.targets,{ids={11,12,0}})
		reader_key(s,13,false,1)
		testing.expect(t,unsettled_typing(s.reader))
		if keyboard {
			s.keys.held[56] = true
			testing.expect(t,task_chord(s,&f.stream,{15,1}) && task_chord(s,&f.stream,{15,0}))
			testing.expect(t,task_chord(s,&f.stream,{56,0}))
		} else {
			task_press(s,&f.stream,.Second)
		}
		testing.expect(t,s.action == .Point_Window && !s.active && unsettled_typing(s.reader))
		testing.expect(t,!reader_pending(s.reader) && s.reader.pending == 0 && s.reader.copied == 0)
	}
}

// Start on the right without a focus grant, as during view replacement.
// The left is eligible only after the scene confirms it at generation 5.
begin_cycle :: proc(t: ^testing.T, f: ^Route_Trial, ctrl: u16, queued := false) {
	route_start(t,f,1)
	g := &f.group
	right := &f.services[1]
	testing.expect(t,select_input(g,0,4))
	route_key(t,f,ctrl,1)
	route_key(t,f,27,1)
	route_key(t,f,27,0)
	testing.expect(t,next_shortcut(right) == .Toggle_Focus && right.suspended == 0)
	if queued { route_key(t,f,27,1); route_key(t,f,27,0) }
	testing.expect(t,!right.active && !f.services[0].active)
	testing.expect(t,finish_focus_reset(g,1,5,false,&abi.Message{}))
	testing.expect(t,g.selected == 0 && f.services[0].focused && f.services[0].active == !queued)
}

blocked_peer :: proc() -> Action_Choices {
	return {version=CHOICES_VERSION,focus=1,block_peer=1,ids={11,0,{}}}
}

@(test)
held_ctrl_refusal_renews_only_the_confirmed_origin :: proc(t: ^testing.T) {
	for ctrl in ([2]u16{29,97}) {
		f: Route_Trial
		begin_cycle(t,&f,ctrl)
		g,s := &f.group,&f.services[0]
		input_key(s,{4,{27,1}},1)
		route_key(t,&f,27,2)
		testing.expect(t,s.active && next_shortcut(s) == .None)
		route_key(t,&f,27,1)
		route_key(t,&f,27,1)
		route_key(t,&f,27,2)
		route_key(t,&f,27,0)
		route_key(t,&f,ctrl,0)
		route_key(t,&f,28,1)
		testing.expect(t,!s.active && s.suspended == 5 && !reader_pending(s.reader))
		action := next_shortcut(s)
		testing.expect(t,action == .Toggle_Focus && next_shortcut(s) == .None)
		if !testing.expect(t,resume_refused(g,blocked_peer(),action,0)) { continue }
		testing.expect(t,!s.active && !resume_refused(g,blocked_peer(),action,0))
		testing.expect(t,finish_focus_reset(g,1,6,false,&abi.Message{}))
		input_key(s,{5,{28,1}},2)
		testing.expect(t,s.active && s.cycle == {} && !reader_pending(s.reader))
		route_key(t,&f,45,1)
		packet := route_read(t,&f,0)
		testing.expect(t,packet.count == 1 && packet.events[0].code == 'x' && packet.events[0].generation == 6)
		testing.expect(t,!reader_pending(&f.readers[1]) && !f.services[1].active)
	}
}

@(test)
queued_ctrl_steps_cross_clear_confirmation_and_refusal_in_order :: proc(t: ^testing.T) {
	for ctrl in ([2]u16{29,97}) {
		f: Route_Trial
		begin_cycle(t,&f,ctrl,true)
		g,s := &f.group,&f.services[0]
		// One already queued, a second queued while the first is
		// pending, and a third arriving in the reset snapshot.
		route_key(t,&f,27,1)
		route_key(t,&f,27,0)
		b := protocol.Key_Batch{generation=5}
		b.keys[0],b.keys[1],b.keys[2] = {28,1},{27,1},{27,0}
		m: abi.Message
		testing.expect(t,protocol.encode_keys(&m,&b,3))
		for i in 0..<3 {
			testing.expect(t,!s.active && s.suspended == u64(5+i) && !reader_pending(s.reader))
			step := next_shortcut(s)
			testing.expect(t,step == .Toggle_Focus && s.cycle.pending == int(i < 2))
			if !testing.expect(t,resume_refused(g,blocked_peer(),step,0)) { break }
			testing.expect(t,!resume_refused(g,blocked_peer(),step,0))
			testing.expect(t,finish_focus_reset(g,1,u64(6+i),false,&m))
			m = {}
		}
		if !testing.expect(t,s.active && s.generation == 8 && next_shortcut(s) == .None) { continue }
		route_key(t,&f,27,1)
		route_key(t,&f,27,0)
		step := next_shortcut(s)
		testing.expect(t,step == .Toggle_Focus && !resume_refused(g,{version=CHOICES_VERSION,focus=1,ids={11,12,{}}},step,0))
		testing.expect(t,!s.active && s.suspended == 0 && !resume_refused(g,blocked_peer(),step,0))
		testing.expect(t,finish_focus_reset(g,0,9,false,&m))
		route_key(t,&f,ctrl,0)
		route_key(t,&f,45,1)
		testing.expect(t,!s.active && !f.services[1].active && !reader_pending(s.reader))
		testing.expect(t,finish_focus_reset(g,2,10,false,&m))
		route_key(t,&f,48,1)
		packet := route_read(t,&f,1)
		testing.expect(t,packet.count == 1 && packet.events[0].code == 'b' && !s.active)
	}
}

@(test)
continued_cycle_needs_a_live_uninterrupted_reader :: proc(t: ^testing.T) {
	for mode in 0..<10 {
		f: Route_Trial
		begin_cycle(t,&f,29)
		s := &f.services[0]
		if mode == 0 { s.active = false }
		if mode == 1 { s.active,s.paused = false,true }
		if mode == 2 { s.active,s.retry = false,.Retry_First }
		route_key(t,&f,27,1)
		route_key(t,&f,27,0)
		switch mode {
		case 3: pause_target(s)
		case 4: lose_reader_keys(s)
		case 5: testing.expect(t,start_target(s,6,true))
		case 6: f.group.desktop = 0
		case 7: f.group.scene = 0
		case 8: testing.expect(t,select_input(&f.group,0,6))
		case 9: s.generation += 1
		}
		action := next_shortcut(s)
		testing.expect(t,!resume_refused(&f.group,blocked_peer(),action,0))
		testing.expect(t,!s.active && s.suspended == 0 && !f.services[1].active)
		if mode == 4 || mode == 5 { testing.expect(t,s.lost && action == .Input_Lost) }
	}
}

@(test)
queued_tap_cannot_borrow_a_superseded_focus_grant :: proc(t: ^testing.T) {
	for mode in 0..<4 {
		f: Route_Trial
		begin_cycle(t,&f,97,true)
		g,s := &f.group,&f.services[0]
		// The selection is superseded while the next step is still
		// pending. The old credit cannot cross even a same-slot clear.
		testing.expect(t,finish_focus_reset(g,0,6,false,&abi.Message{}))
		testing.expect(t,s.cycle.pending == 1 && s.suspended == 0 && !s.active)
		switch mode {
		case 0: // A relative refusal during the gap confers no grant.
			step := next_shortcut(s)
			testing.expect(t,step == .Toggle_Focus && !resume_refused(g,blocked_peer(),step,0))
		case 1: // No reader behind this confirmed cue.
			s.paused = true
			testing.expect(t,finish_focus_reset(g,1,7,false,&abi.Message{}))
			testing.expect(t,!resume_refused(g,blocked_peer(),next_shortcut(s),0))
		case 2:
			testing.expect(t,!finish_focus_reset(g,1,6,false,&abi.Message{}))
		case 3:
			b := protocol.Key_Batch{generation=5}
			b.keys[0] = {27,1}
			m: abi.Message
			testing.expect(t,protocol.encode_keys(&m,&b,1) && !finish_focus_reset(g,1,7,false,&m))
			cancel_input(s) // reset_focus withdraws a failed reset.
		}
		testing.expect(t,!s.active && s.suspended == 0 && next_shortcut(s) == .None)
	}
}

@(test)
host_blur_withdraws_untaken_taps_only :: proc(t: ^testing.T) {
	for queued in ([2]bool{false,true}) {
		f: Route_Trial
		begin_cycle(t,&f,97,queued)
		s := &f.services[0]
		route_key(t,&f,27,1)
		// Pointer departure alone leaves the keyboard decision pending.
		cancel_point_selection(s)
		testing.expect(t,!s.active && s.suspended == 5 && s.cycle.pending > 0)
		drop_text(s)
		cancel_point_selection(s,true)
		testing.expect(t,s.active && s.cycle == {} && s.suspended == 0 && next_shortcut(s) == .None)
	}
}

@(test)
unsettled_enter_prevents_a_continued_cycle_from_resuming :: proc(t: ^testing.T) {
	for guarded in ([2]bool{false,true}) {
		f: Route_Trial
		begin_cycle(t,&f,29)
		s := &f.services[0]
		if guarded { s.reader.wait.press = 1 }
		reader_key(s,13,false,3)
		if guarded { testing.expect(t,s.reader.wait.guarded != 0) }
		else {
			packet := route_read(t,&f,0)
			testing.expect(t,packet.count == 1 && s.reader.copied != 0)
		}
		route_key(t,&f,27,1)
		testing.expect(t,unsettled_typing(s.reader) && s.reader.copied == 0 && !reader_pending(s.reader))
		testing.expect(t,!resume_refused(&f.group,blocked_peer(),next_shortcut(s),0))
		testing.expect(t,s.lost && !s.active && s.cycle == {} && next_shortcut(s) == .Input_Lost)
	}
}
