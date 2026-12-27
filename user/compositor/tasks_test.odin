#+build !freestanding
package compositor

import "core:testing"
import "os:protocol"

@(test)
task_record_bound_to_current_complete_layout :: proc(t: ^testing.T) {
	ids := [2]Window_Id{13,7}
	extent := protocol.Extent{1920,1080}
	work := task_extent(extent,true)
	a := protocol.Rect{500,708,660,344}
	b := protocol.Rect{156,88,1152,682}
	testing.expect_value(t,task_fit(a,work),protocol.Rect{500,680,660,344})
	testing.expect(t,task_maximum(b,work).width == b.width)
	q := Task_Layout{revision=5,guide=true,parked=1,front=1}
	q.frames = {{13,task_maximum(a,work),a},{7,b,{}}}
	activate_task(&q.history,1)
	activate_task(&q.history,0)
	testing.expect(t,valid_tasks(q,ids,extent,4))
	testing.expect(t,!valid_tasks(q,ids,extent,5))
	testing.expect(t,!valid_tasks(q,{14,7},extent,0))
	testing.expect(t,!valid_tasks(q,{13,13},extent,0))
	bad := q
	bad.frames[0].area.x += 1
	testing.expect(t,!valid_tasks(bad,ids,extent,0))
	bad = q
	bad.frames[1].area.y = 400
	testing.expect(t,!valid_tasks(bad,ids,extent,0))
	q.frames[0],q.parked = {},0
	testing.expect(t,!valid_tasks(q,{0,7},extent,0))
	forget_task(&q.history,0)
	testing.expect(t,q.history.recent == 2 && valid_tasks(q,{0,7},extent,0))
}

@(test)
task_press_uses_confirmed_role_and_half_open_bounds :: proc(t: ^testing.T) {
	menu := Window_Menu{focus=1,tasks={ids={4,12}},tasks_at=35}
	out := protocol.Extent{1920,1080}
	testing.expect(t,task_hit(menu,out,{590,1052},35) == .Block)
	testing.expect(t,task_hit(menu,out,{590,1052},36) == .First)
	testing.expect(t,task_hit(menu,out,{800,1052},36) == .Minimize)
	testing.expect(t,task_hit(menu,out,{850,1052},36) == .Maximize)
	testing.expect(t,task_hit(menu,out,{953,1079},36) == .Shut_First)
	testing.expect(t,task_hit(menu,out,{954,1079},36) == .None)
	testing.expect(t,task_hit(menu,out,{966,1051},36) == .None)
	testing.expect(t,task_hit(menu,out,{1210,1079},36) == .Second)
	menu.changing = true
	testing.expect(t,task_hit(menu,out,{953,1079},36) == .Block)
}

@(test)
task_switch_rejects_reuse_and_obsolete_input :: proc(t: ^testing.T) {
	p: Point_Stream
	s := Input_Service{focused=true,active=true,generation=14,tasks={ids={11,12},recent=11}}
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
	s := Input_Service{focused=true,active=true,generation=14,tasks={ids={11,12},recent=11}}
	s.keys.held[56] = true
	testing.expect(t,task_chord(&s,&p,{15,1}))
	p.head,p.count = len(p.samples)-1,2
	p.samples[p.head].change = {kind=1,code=protocol.POINTER_LEFT,value=1}
	p.samples[0].change = {kind=1,code=protocol.POINTER_LEFT,value=0}
	testing.expect(t,task_chord(&s,&p,{56,0}) && s.action == .None && p.selection == 0)
	task_press(&s,&p,.Shut_First)
	testing.expect(t,s.action == .Close_Task && s.close_id == 11 && !s.active)
}

@(test)
task_background_close_does_not_lose_alt_release :: proc(t: ^testing.T) {
	p: Point_Stream
	s := Input_Service{focused=true,active=true,generation=18,tasks={ids={2,3},recent=2}}
	s.keys.held[56] = true
	testing.expect(t,task_chord(&s,&p,{15,1}))
	task_press(&s,&p,.Shut_Second)
	testing.expect(t,task_chord(&s,&p,{56,0}) && p.selection == 0)
	testing.expect(t,next_shortcut(&s) == .Close_Task && s.close_id == 3 && s.active)
	testing.expect(t,!s.switch_keys.held && s.gesture.scene == 0 && !task_chord(&s,&p,{30,1}))
}
