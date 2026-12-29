#+build !freestanding
package compositor

import "core:testing"
import "os:protocol"

// A delayed controller can take only the exact prefix that survived
// the input reset. A new focus cannot inherit a repeat or an old Enter.
@(test)
window_turn_requires_the_same_target_and_interval :: proc(t: ^testing.T) {
	s := Input_Service{generation=11,focused=true,active=true}
	p: Point_Stream
	input_key(&s,{11,{MOVE_KEY,1}},1,&p)
	input_key(&s,{11,{106,1}},2,&p)
	first := offer_window_turn(&s,1,7)
	testing.expect(t,first.slot == 2 && first.generation == 11 && first.count == 2 &&
	                  first.commands[0] == .Move && first.commands[1] == .Right)
	repeat_input(&s,s.due)
	input_key(&s,{11,{106,0}},3,&p)
	testing.expect(t,!take_window_turn(&s,9) && take_window_turn(&s,7) && !take_window_turn(&s,7))
	second := offer_window_turn(&s,1,8)
	testing.expect(t,second.count == 1 && second.commands[0] == .Right && s.repeating == 0)
	input_key(&s,{11,{1,1}},4,&p)
	testing.expect(t,!take_window_turn(&s,8) && s.adjust.mode == .None && s.count == 0)
	cancel := offer_window_turn(&s,1,9)
	testing.expect(t,cancel.count == 1 && cancel.commands[0] == .Cancel && take_window_turn(&s,9))
	input_key(&s,{11,{RESIZE_KEY,1}},5,&p)
	input_key(&s,{11,{108,1}},6,&p)
	_ = offer_window_turn(&s,1,10)
	testing.expect(t,bind_input(&s,12,true) && !take_window_turn(&s,10))
	input_key(&s,{11,{28,1}},7,&p)
	testing.expect(t,s.due == 0 && s.count == 0 && s.adjust.mode == .None)
}

@(test)
window_turn_overflow_keeps_enter_out_of_the_draft :: proc(t: ^testing.T) {
	s := Input_Service{generation=4,focused=true,active=true}
	p: Point_Stream
	input_key(&s,{4,{MOVE_KEY,1}},1,&p)
	for i in 0..<len(s.adjust.turn.commands) {
		input_key(&s,{4,{105,1}},i+2,&p)
		input_key(&s,{4,{105,0}},i+2,&p)
	}
	input_key(&s,{4,{28,1}},50,&p)
	testing.expect(t,s.lost && !s.active && s.action == .Input_Lost && s.count == 0 && s.due == 0)
}

@(test)
window_menu_refuses_old_cues_and_readers :: proc(t: ^testing.T) {
	menu := Window_Menu{focus=1,shown=.Menu,changed_at=30}
	a := Point_Answer{windows={3,5,{}},origins={{630,368},{0,0},{}}}
	r := Point_Result{slot=1,pixel={1048,400},hit={window=3,local={418,32},frame=true}}
	testing.expect(t,window_hit(menu,{1920,1080},&a,r,30) == .Block)
	menu.unsettled = true
	testing.expect(t,window_hit(menu,{1920,1080},&a,r,31) == .Block)
	menu.unsettled = false
	r.command = window_hit(menu,{1920,1080},&a,r,31)
	testing.expect(t,r.command == .Close)
	reader := Reader{epoch=2}
	s := Input_Service{generation=4,focused=true,active=true,reader=&reader,adjust={mode=.Menu}}
	p := Point_Stream{generations={4,1,{}}}
	p.epochs[0][0] = 1
	testing.expect(t,press_control(&s,&p,0,0,r,&a) && s.action == .None)
	p.epochs[0][0] = 2
	a.windows[0] = 7
	testing.expect(t,press_control(&s,&p,0,0,r,&a) && s.action == .None)
	a.windows[0] = 3
	testing.expect(t,press_control(&s,&p,0,0,r,&a) && s.action == .Close_Window && s.close_id == 3)
}

@(test)
paired_placement_retrieves_both_edges_and_keeps_the_actual_size :: proc(t: ^testing.T) {
	screen := protocol.Extent{1920,1080}
	frame,ok := place_paired_frame(screen,{1152,656},min(i64),max(i64),{})
	testing.expect(t,ok && frame == {0,424,1152,656})
	a,b := place_paired_frame(screen,protocol.GRID_DEFAULT,990,368,{637,368,660,344})
	testing.expect(t,b && a == {990,24,660,344})
	a,b = place_paired_frame(screen,{1024,768},990,368,{0,0,1024,768})
	testing.expect(t,b && a == {896,312,1024,768})
	for size in ([]protocol.Extent{{0,0},{651,316},{652,315},{1152,768},{max(u32),1}}) {
		_,accepted := place_paired_frame(screen,size,0,0,{})
		testing.expect(t,!accepted)
	}
	_,fits_small := place_paired_frame({651,316},protocol.GRID_MIN,0,0,{})
	testing.expect(t,!fits_small)
}

@(test)
title_buttons_stay_inside_the_confirmed_frame :: proc(t: ^testing.T) {
	desktop := protocol.Extent{1920,1080}
	a := Point_Answer{windows={11,12,90},sizes={{652,316},{1152,600},{648,436}}}
	menu := Window_Menu{tasks={ids=a.windows},tasks_at=50,changed_at=43}
	for size,i in a.sizes {
		start := size[0]-132
		top,bottom := u32(8),u32(40)
		if i == CLIENT_INDEX { top,bottom = 4,44 }
		closes := [3]Window_Command{.Shut_First,.Shut_Second,.Shut_Third}
		close := closes[i]
		for sample in ([?]struct{x,y: u32, cmd: Window_Command}{
			{start-1,top,.None},{start,top-1,.None},{start,top,.Minimize},
			{start+39,bottom-1,.Minimize},{start+40,top,.Maximize},
			{start+79,bottom-1,.Maximize},{start+80,top,close},
			{start+119,bottom-1,close},{start+120,top,.None},{start+100,bottom,.None},
		}) {
			local := Point{sample.x,sample.y}
			r := Point_Result{slot=u32(i+1),pixel=local,hit={window=a.windows[i],local=local,frame=true}}
			testing.expectf(t,window_hit(menu,desktop,&a,r,51) == sample.cmd,"slot %d at %v",i,sample)
			if sample.cmd == .None { continue }
			testing.expect(t,window_hit(menu,desktop,&a,r,50) == .Block)
			changed := menu
			changed.tasks.ids[i] += 100
			testing.expect(t,window_hit(changed,desktop,&a,r,51) == .Block)
			changed = menu
			changed.changing = true
			testing.expect(t,window_hit(changed,desktop,&a,r,51) == .Block)
			r.hit.frame = false
			testing.expect(t,window_hit(menu,desktop,&a,r,51) == .None)
		}
	}
	testing.expect(t,title_hit(0,{},{628,21}) == .None)
}

@(test)
stale_button_cannot_close_a_new_owner :: proc(t: ^testing.T) {
	a := Point_Answer{windows={11,12,90},sizes={{660,344},{660,344},{648,436}}}
	p := Point_Stream{generations={1,2,3}}
	services := [3]Input_Service{{generation=1,active=true,focused=true},{generation=2},{generation=3}}
	publish_tasks(services[:],{ids=a.windows})
	s := &services[0]
	r := Point_Result{slot=3,pixel={616,24},hit={window=90,local={616,24},frame=true},command=.Shut_Third}
	a.windows[2] = 91
	testing.expect(t,press_control(s,&p,0,0,r,&a,services[:]) && s.action == .None)
	a.windows[2] = 90
	r.command = .Minimize
	testing.expect(t,press_control(s,&p,0,0,r,&a,services[:]) && s.action == .None)
	r.command = .Shut_Third
	testing.expect(t,press_control(s,&p,0,0,r,&a,services[:]) && s.action == .Close_Task && s.close_id == 90 && s.active)
}

@(test)
start_menu_requires_a_displayed_choice_and_a_new_press :: proc(t: ^testing.T) {
	extent := protocol.Extent{1920,1080}
	m := Window_Menu{start=.Closed,start_at=20}
	testing.expect(t,start_hit({},extent,{26,1066},21) == .None)
	testing.expect(t,start_hit(m,extent,{0,1079},21) == .Start)
	testing.expect(t,start_hit(m,extent,{51,1052},21) == .Start)
	testing.expect(t,start_hit(m,extent,{52,1052},21) == .None)
	testing.expect(t,start_hit(m,extent,{80,1024},21) == .None)
	m.start_pending = true
	testing.expect(t,start_hit(m,extent,{80,1024},21) == .Block)
	m.start,m.start_pending,m.start_at = .Open,false,30
	testing.expect(t,start_hit(m,extent,{80,1024},30) == .Block)
	testing.expect(t,start_hit(m,extent,{4,1000},31) == .Shut_Down)
	testing.expect(t,start_hit(m,extent,{211,1047},31) == .Shut_Down)
	testing.expect(t,start_hit(m,extent,{212,1047},31) == .Dismiss_Start)
	testing.expect(t,start_hit(m,extent,{26,1066},31) == .Dismiss_Start)
	m.start = .Notice
	testing.expect(t,start_hit(m,extent,{80,1024},31) == .Dismiss_Start)
	m.start,m.changing = .Open,true
	testing.expect(t,start_hit(m,extent,{80,1024},31) == .Block)
	// The item is also an input-owner decision. An unsolicited selection
	// or one after Escape cannot initiate shutdown.
	s := Input_Service{generation=8,active=true,focused=true}
	p := Point_Stream{generations={8,0,0}}
	a: Point_Answer
	for cmd,i in ([3]Window_Command{.Shut_Down,.Start,.Shut_Down}) {
		testing.expect(t,press_control(&s,&p,0,0,{command=cmd},&a))
		testing.expect(t,int(s.adjust.turn.count) == i)
	}
	input_key(&s,{8,{1,1}},31,&p)
	testing.expect(t,s.adjust.mode == .None && s.adjust.turn.count == 1 && s.adjust.turn.commands[0] == .Cancel)
	testing.expect(t,press_control(&s,&p,0,0,{command=.Shut_Down},&a) && s.adjust.turn.count == 1)
}
