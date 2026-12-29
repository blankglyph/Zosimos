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
	a := Point_Answer{windows={11,12,90},sizes={{652,316},{1152,600},{648,428}}}
	menu := Window_Menu{tasks={ids=a.windows},tasks_at=50,changed_at=43}
	for size,i in a.sizes {
		start := size[0]-132
		top,bottom := u32(5),u32(35)
		edge := u32(FRAME_EDGE)
		if i == CLIENT_INDEX { top,bottom,edge = 4,36,CLIENT_EDGE }
		for x in start..<start+120 {
			testing.expect(t,edge_cursor({x,top-1},size,edge) == protocol.CURSOR_NS)
			testing.expect(t,edge_cursor({x,top},size,edge) == protocol.CURSOR_ARROW)
		}
		testing.expect(t,edge_cursor({start-1,edge-1},size,edge) == protocol.CURSOR_NS)
		testing.expect(t,edge_cursor({start+120,edge-1},size,edge) == protocol.CURSOR_NS)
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
	a := Point_Answer{windows={11,12,90},sizes={{660,344},{660,344},{648,428}}}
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
	testing.expect(t,press_control(s,&p,0,0,r,&a,services[:]) && s.action == .None && s.active)
	testing.expect(t,p.title.button == Title_Button{90,.Shut_Third} && p.frame_down)
}

@(test)
title_release_needs_the_original_button_and_owner :: proc(t: ^testing.T) {
	for change in ([]string{"click","escape","lost","other button","uncertain","moved","replaced","new grant"}) {
		a := Point_Answer{version=POINT_VERSION,ticket=1,revision=1,count=1,
		                  windows={11,12,90},sizes={{660,344},{660,344},{648,428}}}
		services := [3]Input_Service{{generation=1,active=true,focused=true},{generation=2},{generation=3}}
		publish_tasks(services[:],{ids=a.windows})
		g := Input_Group{desktop=1,scene=1,targets=services[:]}
		p := Point_Stream{generations={1,2,3},ticket=1,count=1,issued=1,deadline=99}
		r := &a.results[0]
		r^ = {slot=3,pixel={616,24},hit={window=90,local={616,24},frame=true},command=.Shut_Third}
		p.samples[0].change = {1,protocol.POINTER_LEFT,1}
		receipt: Point_Receipt
		testing.expect(t,finish_points(&p,&g,&a,1,&receipt))
		testing.expect(t,receipt.pressed == Title_Button{90,.Shut_Third} && receipt.frames == 0 &&
		                 receipt.clicks == 0 && receipt.maximize == 0 && services[0].action == .None)

		switch change {
		case "escape": p.asked = 1
		case "lost": withdraw_points(&p)
		case "other button":
			r.command,r.pixel,r.hit.local = .Maximize,{576,24},{576,24}
		case "uncertain": r.command = .Block
		case "moved": a.origins[2][0],r.pixel[0] = 1,617
		case "replaced":
			a.windows[2],r.hit.window = 91,91
			publish_tasks(services[:],{ids=a.windows})
		case "new grant": p.generations[2],services[2].generation = 4,4
		}
		p.ticket,a.ticket,p.count,p.issued,p.deadline = 2,2,1,1,99
		p.samples[p.head].change = {1,protocol.POINTER_LEFT,0}
		testing.expect(t,finish_points(&p,&g,&a,2,&receipt) && receipt == Point_Receipt{ticket=2})
		s := &services[0]
		if change == "click" {
			testing.expect(t,s.action == .Close_Task && s.close_id == 90 && s.active)
		} else {
			testing.expectf(t,s.action == .None && s.close_id == 0 && s.active,"release after %s",change)
		}
		testing.expect(t,p.title == {} && !p.frame_down && !p.buttons[0])
	}
}

@(test)
a_title_release_checks_the_visible_scene_again :: proc(t: ^testing.T) {
	m := new(Mixed)
	defer free(m)
	mixed_scene(m,{{0,0,652,316},{700,0,660,344},{400,400,648,428}},{2,0,1})
	rest_at(m,{976,424}) // Maximize on the installed client.
	menu := Window_Menu{focus=3,tasks={ids=m.scene.windows.ids}}
	services := [3]Input_Service{{generation=1},{generation=2},{generation=3,active=true,focused=true}}
	publish_tasks(services[:],menu.tasks)
	g := Input_Group{desktop=1,scene=1,targets=services[:],selected=2}
	p := Point_Stream{count=2}
	// Both edges arrived together. Only the down should reach the scene
	// in this turn, and only the eventual release may maximize.
	p.samples[0],p.samples[1] = {{1,protocol.POINTER_LEFT,1},11},{{1,protocol.POINTER_LEFT,0},11}
	q: Point_Question
	r: Point_Receipt
	testing.expect(t,ask_scene(&p,&g,12,&q) && q.count == 1)
	testing.expect(t,resolve_points(&m.cursor,{1920,1080},&m.scene,1,&q,&m.reply,menu))
	testing.expect(t,finish_points(&p,&g,&m.reply,13,&r))
	testing.expect(t,r == Point_Receipt{ticket=1,pressed={90,.Maximize}} && p.count == 1)
	wake := title_wake(&p)
	testing.expect(t,wake == 13+TITLE_FEEDBACK_NS && point_due(&p) == 11+POINT_LIMIT_NS)
	testing.expect(t,!point_ready(&p,wake-1) && !ask_scene(&p,&g,wake-1,&q))
	testing.expect(t,ask_scene(&p,&g,wake,&q) && q.count == 1)
	testing.expect(t,resolve_points(&m.cursor,{1920,1080},&m.scene,2,&q,&m.reply,menu))
	testing.expect(t,finish_points(&p,&g,&m.reply,wake+1,&r))
	testing.expect(t,r == Point_Receipt{ticket=2,maximize=90} && p.title == {} && services[2].action == .None)

	// The button is still under the pointer, but its frame is changing.
	// A drag still receives the final pixel. No title action can commit.
	m.scene.disputed[4*2] = m.surfaces[2].area
	testing.expect(t,resolve_points(&m.cursor,{1920,1080},&m.scene,2,&q,&m.reply,menu))
	for result in m.reply.results[:q.count] {
		testing.expect(t,result.command == .None && result.pixel == {976,424})
	}
}

@(test)
button_feedback_preserves_expiry_and_never_holds_motion_or_escape :: proc(t: ^testing.T) {
	p := Point_Stream{count=1,title={button={90,.Shut_Third}},title_after=130_000_000}
	p.samples[0] = {{1,protocol.POINTER_LEFT,0},7}
	testing.expect(t,title_wake(&p) == 80_000_007 && point_due(&p) == 100_000_007)
	p.escape_before[0] = true
	testing.expect(t,title_wake(&p) == 0)
	p.escape_before[0] = false
	p.samples[0].change = {2,0,1}
	testing.expect(t,title_wake(&p) == 0)
	p.title_after = 4
	p.samples[0].change = {1,protocol.POINTER_LEFT,0}
	testing.expect(t,point_ready(&p,7))
	withdraw_points(&p)
	testing.expect(t,p.title == {} && p.title_after == 0)
}

@(test)
start_menu_requires_a_displayed_choice_and_a_new_press :: proc(t: ^testing.T) {
	extent := protocol.Extent{1920,1080}
	m := Window_Menu{start=.Closed,start_at=20}
	testing.expect(t,start_hit({},extent,{26,1066},21) == .None)
	testing.expect_value(t,start_button(extent),protocol.Rect{4,1044,32,32})
	testing.expect(t,start_hit(m,extent,{0,1079},21) == .Start)
	testing.expect(t,start_hit(m,extent,{4,1044},21) == .Start)
	testing.expect(t,start_hit(m,extent,{4,1043},21) == .None)
	testing.expect(t,start_hit(m,extent,{35,1075},21) == .Start)
	testing.expect(t,start_hit(m,extent,{36,1052},21) == .None)
	testing.expect(t,start_hit(m,extent,{80,1024},21) == .None)
	m.start_pending = true
	testing.expect(t,start_hit(m,extent,{80,1024},21) == .Block)
	m.start,m.start_pending,m.start_at = .Open,false,30
	testing.expect(t,start_hit(m,extent,{80,1024},30) == .Block)
	testing.expect(t,start_hit(m,extent,{4,988},31) == .Shut_Down)
	testing.expect(t,start_hit(m,extent,{211,1035},31) == .Shut_Down)
	testing.expect(t,start_hit(m,extent,{212,1035},31) == .Dismiss_Start)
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
