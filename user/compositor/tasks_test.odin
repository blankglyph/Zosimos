#+build !freestanding
package compositor

import "core:testing"
import "os:protocol"

@(test)
task_record_bound_to_current_complete_layout :: proc(t: ^testing.T) {
	ids := [3]Window_Id{13,7,0}
	extent := protocol.Extent{1920,1080}
	work := task_extent(extent,true)
	a := protocol.Rect{500,708,660,344}
	b := protocol.Rect{156,88,1152,682}
	testing.expect_value(t,task_fit(a,work),protocol.Rect{500,668,660,344})
	testing.expect(t,task_maximum(b,work).width == b.width)
	q := Task_Layout{revision=5,guide=true,parked=1,front=1,order={1,0,2}}
	q.frames = {{13,task_maximum(a,work),a},{7,b,{}},{}}
	activate_task(&q.history,1)
	activate_task(&q.history,0)
	testing.expect(t,valid_tasks(q,ids,extent,4))
	testing.expect(t,!valid_tasks(q,ids,extent,5))
	testing.expect(t,!valid_tasks(q,{14,7,0},extent,0))
	testing.expect(t,!valid_tasks(q,{13,13,0},extent,0))
	bad := q
	bad.frames[0].area.x += 1
	testing.expect(t,!valid_tasks(bad,ids,extent,0))
	bad = q
	bad.frames[1].area.y = 400
	testing.expect(t,!valid_tasks(bad,ids,extent,0))
	q.frames[0],q.parked = {},0
	testing.expect(t,!valid_tasks(q,{0,7,0},extent,0))
	forget_task(&q.history,0)
	testing.expect(t,q.history.recent == 2 && valid_tasks(q,{0,7,0},extent,0))
}

@(test)
task_press_uses_confirmed_role_and_half_open_bounds :: proc(t: ^testing.T) {
	menu := Window_Menu{focus=1,tasks={ids={4,12,0}},tasks_at=35}
	out := protocol.Extent{1920,1080}
	testing.expect(t,task_hit(menu,out,{590,1046},35) == .Block)
	testing.expect(t,task_hit(menu,out,{590,1046},36) == .First)
	testing.expect(t,task_hit(menu,out,{800,1052},36) == .First)
	testing.expect(t,task_hit(menu,out,{850,1052},36) == .First)
	testing.expect(t,task_hit(menu,out,{953,1073},36) == .First)
	testing.expect(t,task_hit(menu,out,{954,1073},36) == .None)
	testing.expect(t,task_hit(menu,out,{966,1045},36) == .None)
	testing.expect(t,task_hit(menu,out,{1210,1073},36) == .Second)
	testing.expect(t,task_hit(menu,out,{1210,1074},36) == .None)
	menu.changing = true
	testing.expect(t,task_hit(menu,out,{953,1073},36) == .Block)
}

@(test)
task_switch_rejects_reuse_and_obsolete_input :: proc(t: ^testing.T) {
	p: Point_Stream
	s := Input_Service{focused=true,active=true,generation=14,tasks={ids={11,12,0},recent=11}}
	s.keys.held[56] = true
	testing.expect(t,task_chord(&s,&p,{15,1}))
	testing.expect(t,task_chord(&s,&p,{15,0}))
	turn := offer_window_turn(&s,0,20)
	testing.expect(t,turn.highlight == 12 && s.action == .None)
	s.tasks.ids[1] = 13
	hole := s
	testing.expect(t,task_chord(&hole,&p,{56,0}) && hole.action == .None && p.selection == 0)
	step := s
	testing.expect(t,task_chord(&step,&p,{15,1}) && step.adjust.turn.highlight == 11)
	testing.expect(t,task_chord(&step,&p,{15,0}) && task_chord(&step,&p,{15,1}))
	testing.expect(t,step.adjust.turn.highlight == 11 && !take_window_turn(&step,20))
	testing.expect(t,bind_input(&s,15,true) && !take_window_turn(&s,20))
	testing.expect(t,!task_chord(&s,&p,{56,0}) && p.selection == 0)
}

@(test)
task_switch_does_not_overtake_a_waiting_close :: proc(t: ^testing.T) {
	p: Point_Stream
	s := Input_Service{focused=true,active=true,generation=14,tasks={ids={11,12,0},recent=11}}
	s.keys.held[56] = true
	testing.expect(t,task_chord(&s,&p,{15,1}))
	p.head,p.count = len(p.samples)-1,2
	p.samples[p.head].change = {kind=1,code=protocol.POINTER_LEFT,value=1}
	p.samples[0].change = {kind=1,code=protocol.POINTER_LEFT,value=0}
	testing.expect(t,task_chord(&s,&p,{56,0}) && s.action == .None && p.selection == 0)
	title_action(&s,0,.Shut_First)
	testing.expect(t,s.action == .Close_Task && s.close_id == 11 && !s.active)
}

@(test)
task_background_close_does_not_lose_alt_release :: proc(t: ^testing.T) {
	p: Point_Stream
	s := Input_Service{focused=true,active=true,generation=18,tasks={ids={2,3,0},recent=2}}
	s.keys.held[56] = true
	testing.expect(t,task_chord(&s,&p,{15,1}))
	title_action(&s,1,.Shut_Second)
	testing.expect(t,task_chord(&s,&p,{56,0}) && p.selection == 0)
	testing.expect(t,next_shortcut(&s) == .Close_Task && s.close_id == 3 && s.active)
	testing.expect(t,!s.switch_keys.held && s.gesture.scene == 0 && !task_chord(&s,&p,{30,1}))
}

// Keep the original list through Alt release. The desktop has taken the
// close, but the scene has not yet published its right-only frame.
@(test)
task_switch_across_consumed_close :: proc(t: ^testing.T) {
	for held in ([2]bool{false,true}) {
		f: Route_Trial
		route_start(t,&f,1)
		s,p := &f.services[1],&f.stream
		list := Task_List{ids={11,12,0},recent=12}
		s.tasks,s.slot = list,1
		if held {
			s.keys.held[56] = true
			testing.expect(t,task_chord(s,p,{15,1}) && task_chord(s,p,{15,0}))
			testing.expect(t,s.adjust.turn.highlight == 11)
		}
		title_action(s,0,.Shut_First)
		testing.expect(t,next_shortcut(s) == .Close_Task && s.close_id == 11 && s.active)
		s.close_id = 0
		if !held {
			s.keys.held[56] = true
			testing.expect(t,task_chord(s,p,{15,1}) && task_chord(s,p,{15,0}))
		}
		testing.expect(t,task_chord(s,p,{56,0}) && s.tasks == list)
		testing.expect(t,p.selection == 0 && s.action == .None && s.active && s.focused)
		testing.expect(t,!s.switch_keys.held && s.adjust.mode == .None && !s.lost)
		s.tasks.ids[0] = 0
		for code in ([2]u16{45,48}) {
			route_key(t,&f,code,1)
			route_key(t,&f,code,0)
		}
		keys := route_read(t,&f,1)
		testing.expect(t,keys.count == 2 && keys.events[0].code == 'x' && keys.events[1].code == 'b')
		testing.expect(t,route_read(t,&f,1).count == 0 && route_read(t,&f,0).count == 0)
	}
}

@(test)
task_close_refusal_never_revives_a_highlight :: proc(t: ^testing.T) {
	f: Route_Trial
	route_start(t,&f,1)
	s,p := &f.services[1],&f.stream
	list := Task_List{ids={11,12,0},recent=12}
	publish_tasks(f.group.targets,list)
	s.keys.held[56] = true
	testing.expect(t,task_chord(s,p,{15,1}) && task_chord(s,p,{15,0}))
	turn := offer_window_turn(s,1,7)
	testing.expect(t,turn.highlight == 11 && take_window_turn(s,7))
	title_action(s,0,.Shut_First)
	testing.expect(t,next_shortcut(s,f.group.targets) == .Close_Task)
	testing.expect(t,s.adjust.turn.count == 0)
	s.close_id = 0
	// A different list revision can still contain the old lifetime.
	list.recent = 11
	publish_tasks(f.group.targets,list)
	testing.expect(t,!refuse_close(f.group.targets,{0,11}))
	testing.expect(t,refuse_close(f.group.targets,{CLOSE_REFUSAL_VERSION,12}))
	for &target in f.services { testing.expect(t,task_closing(&target,11)) }
	testing.expect(t,refuse_close(f.group.targets,{CLOSE_REFUSAL_VERSION,11}))
	testing.expect(t,s.adjust.turn.count == 1 && s.adjust.turn.commands[0] == .Cancel)
	testing.expect(t,task_chord(s,p,{56,0}) && s.active && p.selection == 0 && s.action == .None)
	// A deliberate fresh choice still follows the ordinary focus gate.
	s.keys.held[56] = true
	testing.expect(t,task_chord(s,p,{15,1}) && task_chord(s,p,{15,0}) && task_chord(s,p,{56,0}))
	testing.expect(t,!s.active && p.selection == 11 && next_shortcut(s) == .Point_Window)
	testing.expect(t,!f.services[0].active)
}

@(test)
task_close_cannot_authorize_a_reused_slot_or_undo_loss :: proc(t: ^testing.T) {
	f: Route_Trial
	route_start(t,&f,1)
	s,p := &f.services[1],&f.stream
	publish_tasks(f.group.targets,{ids={11,12,0}})
	title_action(s,0,.Shut_First)
	// A superseded request never left the input owner.
	pause_target(s)
	testing.expect(t,next_shortcut(s) == .None && !task_closing(s,11))
	testing.expect(t,start_target(s,4,false))
	fresh := s^
	fresh.keys.held[56] = true
	testing.expect(t,task_chord(&fresh,p,{15,1}) && task_chord(&fresh,p,{15,0}) && task_chord(&fresh,p,{56,0}))
	testing.expect(t,p.selection == 11 && next_shortcut(&fresh) == .Point_Window)
	p.selection = 0
	title_action(s,0,.Shut_First)
	testing.expect(t,next_shortcut(s,f.group.targets) == .Close_Task)
	s.close_id = 0
	s.keys.held[56] = true
	testing.expect(t,task_chord(s,p,{15,1}) && task_chord(s,p,{15,0}))
	publish_tasks(f.group.targets,{ids={13,12,0},recent=13})
	testing.expect(t,task_chord(s,p,{56,0}) && s.active && p.selection == 0 && s.action == .None)
	testing.expect(t,!task_closing(s,11))
	title_action(s,0,.Shut_First)
	testing.expect(t,next_shortcut(s,f.group.targets) == .Close_Task && s.close_id == 13)
	lose_reader_keys(s)
	testing.expect(t,refuse_close(f.group.targets,{CLOSE_REFUSAL_VERSION,11}) && task_closing(s,13))
	publish_tasks(f.group.targets,{})
	testing.expect(t,s.closing == {} && s.lost && !s.active && s.action == .Input_Lost)
	// Closing the sole remaining task must not strand the key handler
	// in highlight mode or activate a previously inactive reader.
	last := Input_Service{generation=6,tasks={ids={13,0,0}}}
	title_action(&last,0,.Shut_First)
	testing.expect(t,next_shortcut(&last) == .Close_Task)
	last.keys.held[56] = true
	testing.expect(t,task_chord(&last,p,{15,1}) && task_chord(&last,p,{15,0}) && task_chord(&last,p,{56,0}))
	testing.expect(t,last.adjust.mode == .None && !last.active && !last.switch_keys.held && p.selection == 0)
}

@(test)
task_close_protects_shared_selection_paths :: proc(t: ^testing.T) {
	for typing in ([2]bool{false,true}) {
		f: Route_Trial
		route_start(t,&f,1)
		s,p := &f.services[1],&f.stream
		publish_tasks(f.group.targets,{ids={11,12,0}})
		route_aim(t,&f,700,500)
		title_action(s,0,.Shut_First)
		testing.expect(t,next_shortcut(s,f.group.targets) == .Close_Task)
		s.close_id = 0
		task_press(s,p,.First)
		testing.expect(t,s.active && p.selection == 0 && s.action == .None)
		route_accept(t,&f,LEFT_PRESS)
		a := route_question(t,&f)
		testing.expect(t,a.results[0].hit.window == 11)
		if typing {
			route_key(t,&f,45,1)
			testing.expect(t,s.reader.wait.guarded != 0)
		}
		route_finish(t,&f,&a)
		testing.expect(t,p.selection == 0 && !p.frame_down)
		if typing {
			testing.expect(t,s.lost && !s.active && s.action == .Input_Lost)
		} else {
			testing.expect(t,s.active && !s.lost && s.action == .None)
			route_report(t,&f,LEFT_RELEASE)
			route_aim(t,&f,1100,400)
			route_accept(t,&f,LEFT_PRESS)
			menu := route_question(t,&f)
			testing.expect(t,menu.results[0].hit.window == 12 && menu.results[0].hit.frame)
			s.adjust.mode,menu.results[0].command = .Menu,.Other
			route_finish(t,&f,&menu)
			testing.expect(t,s.active && s.adjust.mode == .None && s.action == .None && p.selection == 0)
		}
	}
}

// The old view and its successor can share a name. Closing and reopening
// instead gives the slot a different name. Neither is a fallback target.
@(test)
task_refusal_is_one_shot_and_only_for_the_same_reader :: proc(t: ^testing.T) {
	for step in 0..<11 {
		f: Route_Trial
		route_start(t,&f)
		g,s := &f.group,&f.services[0]
		publish_tasks(g.targets,{ids={11,12,0}})
		choices := Action_Choices{version=CHOICES_VERSION,focus=1,ids={11,0,0}}
		if step == 0 { s.active = false }
		task_press(s,&f.stream,.Second)
		testing.expect(t,!s.active && f.stream.selection == 12)
		// No uncertain Enter may escape during collection.
		route_key(t,&f,28,1)
		route_key(t,&f,28,0)
		testing.expect(t,!reader_pending(s.reader))
		switch step {
		case 1: pause_target(s)
		case 2: lose_reader_keys(s)
		case 3: g.scene = 0
		case 4: g.desktop = 0
		case 5: choices.focus = 0
		case 6: choices.ids[1] = 12 // actual transfer
		case 7: testing.expect(t,select_input(g,0,4))
		case 8: testing.expect(t,start_target(s,4,true))
		case 9: choices.ids[1] = 13
		}
		action := next_shortcut(s)
		testing.expect(t,resume_refused(g,choices,action,12) == (step >= 9))
		testing.expect(t,!resume_refused(g,choices,.Point_Window,12))
		testing.expect(t,!s.active && !f.services[1].active)
		testing.expect(t,!reader_pending(s.reader) && !reader_pending(f.services[1].reader))
		if step == 2 || step == 8 { testing.expect(t,s.lost && action == .Input_Lost) }
	}
}

@(test)
task_refusal_never_releases_a_guarded_enter :: proc(t: ^testing.T) {
	f: Route_Trial
	route_start(t,&f)
	s := &f.services[0]
	publish_tasks(f.group.targets,{ids={11,12,0}})
	route_aim(t,&f,1140,445)
	route_accept(t,&f,LEFT_PRESS)
	a := route_question(t,&f)
	route_key(t,&f,28,1)
	testing.expect(t,s.reader.wait.guarded != 0)
	route_finish(t,&f,&a)
	action := next_shortcut(s)
	testing.expect(t,action == .Point_Window && f.stream.selection == 12)
	testing.expect(t,!resume_refused(&f.group,{version=CHOICES_VERSION,focus=1,ids={11,0,0}},action,12))
	testing.expect(t,!s.active && s.lost && next_shortcut(s) == .Input_Lost)
	testing.expect(t,!reader_pending(s.reader) && !reader_pending(f.services[1].reader))
}

@(test)
task_relative_refusal_and_blur_do_not_replay_a_cycle :: proc(t: ^testing.T) {
	for blur in ([2]bool{false,true}) {
		f: Route_Trial
		route_start(t,&f)
		s := &f.services[0]
		route_key(t,&f,29,1)
		route_key(t,&f,27,1)
		testing.expect(t,!s.active && s.action == .Toggle_Focus)
		if blur {
			drop_text(s)
			cancel_point_selection(s,true)
			testing.expect(t,s.active && next_shortcut(s) == .None && s.cycle == {})
		}
		action := next_shortcut(s)
		choices := Action_Choices{version=CHOICES_VERSION,focus=1,block_peer=1,ids={11,0,0}}
		testing.expect(t,resume_refused(&f.group,choices,action,0) == !blur)
		testing.expect(t,s.suspended == 0 && !s.lost)
	}
}
