#+build !freestanding
package compositor

import "core:testing"
import "os:abi"
import "os:protocol"
import "os:render"

@(test)
third_owner_waits_for_confirmation_and_never_refills_a_hole :: proc(t: ^testing.T) {
	set := Window_Set{order=initial_stack}
	ids := [3]Window_Id{11,12,13}
	frames: [3]Task_Frame
	a := protocol.Rect{100,100,808,564}
	surfaces: [3]Surface
	for id,i in ids {
		testing.expect(t,attach_window(&set,i,{id,.Application if i == 2 else .Terminal,i+50}))
		surfaces[i] = {visible=true,area=a}
		frames[i] = {id=id,area=a}
	}
	h: Task_History
	for i in ([4]int{0,2,1,0}) { activate_task(&h,i); raise_window(&set.order,i) }
	testing.expect(t,h == {1,2,3} && set.order == {0,1,2})
	testing.expect(t,valid_members(frames[:],ids[:],set.order,4,h))
	testing.expect(t,!valid_members(frames[:],ids[:],{1,1,0},0,h))
	testing.expect(t,!valid_members(frames[:],ids[:],set.order,0,{1,0,3}))
	testing.expect(t,!valid_members(frames[:],ids[:],set.order,8,h))
	raise_window(&set.order,2)
	testing.expect(t,top_hit(set.order,surfaces[:],0,{110,110}) == 2)
	testing.expect(t,top_hit(set.order,surfaces[:],4,{110,110}) == 0)
	list := listed_windows(&set,frames[:],h)
	testing.expect(t,valid_list(list,3) && !valid_list(list,2))
	s := Input_Service{focused=true,active=true,generation=7,tasks=list}
	p: Point_Stream
	s.keys.held[56] = true
	testing.expect(t,task_chord(&s,&p,{15,1}) && task_chord(&s,&p,{15,0}))
	testing.expect(t,s.adjust.turn.highlight == 12)
	old := set.records[1]
	withhold_task(&s,12)
	testing.expect(t,detach_window(&set,1,old))
	forget_task(&h,1)
	testing.expect(t,h == {1,3,0})
	testing.expect(t,!attach_window(&set,1,{11,.Terminal,51}) && !attach_window(&set,1,{14,.Terminal,50}))
	testing.expect(t,attach_window(&set,1,{14,.Terminal,54}))
	testing.expect(t,!detach_window(&set,1,old) && !owns_window(&set,1,{14,.Application,54}))
	ids[1] = 14
	testing.expect(t,!valid_members(frames[:],ids[:],set.order,4,h))
	testing.expect(t,listed_windows(&set,frames[:],h).ids[1] == 0)
	frames[1].id = 14
	testing.expect(t,valid_members(frames[:],ids[:],set.order,4,h))
	publish_tasks((cast(^[1]Input_Service)&s)[:],listed_windows(&set,frames[:],h))
	hole := s
	testing.expect(t,task_chord(&hole,&p,{56,0}) && p.selection == 0)
	testing.expect(t,task_chord(&s,&p,{15,1}) && s.adjust.turn.highlight == 13)
	testing.expect(t,task_chord(&s,&p,{15,0}) && task_chord(&s,&p,{56,0}) && p.selection == 13)
}

@(test)
three_buttons_and_one_proposal_fit_the_bounded_job :: proc(t: ^testing.T) {
	extent := protocol.Extent{1920,1080}
	plan,ok := strip_plan(extent,3)
	testing.expect(t,ok && plan.pixels == protocol.CLIENT_STRIP)
	_,small := strip_plan({1200,1080},3)
	testing.expect(t,!small)
	testing.expect(t,plan.hint.x+plan.hint.width <= extent[0] && plan.guide.y+plan.guide.height <= plan.hint.y)
	menu := Window_Menu{tasks={ids={11,12,13}},tasks_at=40}
	job: render.Job
	open := [3]Window_Command{.First,.Second,.Third}
	for i in 0..<3 {
		r := strip_button(extent,3,i)
		testing.expect(t,task_hit(menu,extent,{r.x,r.y},40) == .Block)
		testing.expect(t,task_hit(menu,extent,{r.x,r.y},41) == open[i])
		testing.expect(t,task_hit(menu,extent,{r.x+r.width-1,r.y},41) == open[i])
		testing.expect(t,r.x+r.width <= plan.hint.x && render.append_layer(&job,{area=r}))
	}
	edges,valid := outline_edges({952,396,968,628},extent)
	_,bad := outline_edges({0xffff_ffff,0,50,1},extent)
	testing.expect(t,valid && !bad && edges[1].y == 1023 && edges[3].x == 1919)
	for r in edges { testing.expect(t,render.append_layer(&job,{area=r})) }
	for i in 0..<6 { testing.expect(t,render.append_layer(&job,{area=plan.guide})) }
	testing.expect(t,job.count == 13 && !render.append_layer(&job,{source=8}))
	for i in 0..<3 { testing.expect(t,render.append_layer(&job,{source=7})) }
	full := job
	testing.expect(t,!render.append_layer(&job,{}) && job == full && size_of(job) == 504 && len(abi.Payload) == 512)
}

@(test)
writer_release_is_not_switch_confirmation :: proc(t: ^testing.T) {
	key := Window_Binding{90,.Application,77}
	before := Client_Offer{key,10,1,protocol.CLIENT_INITIAL}
	full := Client_Offer{key,10,2,protocol.CLIENT_MAX}
	for scenario in 0..<5 {
		s := Client_Turn{confirmed=before,wanted=before}
		lease: protocol.Frame_Lease
		frame,ok := protocol.begin_frame_write(&lease,10,70)
		testing.expect(t,ok && protocol.submit_frame(&lease,frame))
		testing.expect(t,!request_size(&s,{key,10,2,{961,576}}) && s.wanted == before)
		testing.expect(t,request_size(&s,full))
		if scenario == 0 {
			testing.expect(t,protocol.discard_frame(&lease,frame))
			testing.expect(t,!take_submission(&s,full,1,&lease,frame,25))
			testing.expect(t,protocol.collect_frame_release(&lease,frame))
			continue
		}
		stale := full
		stale.window.authority += 1
		testing.expect(t,!take_submission(&s,stale,1,&lease,frame,25))
		testing.expect(t,take_submission(&s,full,1,&lease,frame,25))
		testing.expect(t,!protocol.discard_frame(&lease,frame) && !protocol.finish_frame_read(&lease,frame,26))
		if scenario == 1 { s.withdrawn = true } // producer exit during copy
		testing.expect(t,!settle_submission(&s,frame,{},false,&lease))
		testing.expect(t,protocol.finish_frame_read(&lease,frame,25) && !protocol.finish_frame_read(&lease,frame,25))
		testing.expect(t,protocol.collect_frame_release(&lease,frame) && !protocol.collect_frame_release(&lease,frame))
		next,ready := protocol.begin_frame_write(&lease,10,70)
		testing.expect(t,ready && s.confirmed == before && s.pending == full)
		out := protocol.Frame_Id{10,80,7}
		if scenario == 1 {
			testing.expect(t,!arm_submission(&s,frame,out) && settle_submission(&s,frame,{},false,&lease))
			continue
		}
		testing.expect(t,arm_submission(&s,frame,out))
		if scenario == 2 { testing.expect(t,request_size(&s,{key,10,3,before.size})) }
		testing.expect(t,!settle_submission(&s,frame,{10,80,6},true,&lease))
		testing.expect(t,protocol.submit_frame(&lease,next) && !take_submission(&s,s.wanted,2,&lease,next,26))
		testing.expect(t,settle_submission(&s,frame,out,scenario != 3,&lease))
		testing.expect(t,s.correction == (scenario == 2) && (s.confirmed == full) == (scenario == 4))
		testing.expect(t,!settle_submission(&s,frame,out,true,&lease) && !take_submission(&s,before,2,&lease,next,26))
		testing.expect(t,!take_submission(&s,s.wanted,1,&lease,next,26))
	}
}
