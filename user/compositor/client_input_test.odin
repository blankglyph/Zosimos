#+build !freestanding
package compositor

import "core:testing"
import "os:abi"
import "os:protocol"

@(test)
application_modifiers_do_not_reinterpret_terminal_keys :: proc(t: ^testing.T) {
	s := Input_Service{generation=8,active=true,focused=true,slot=CLIENT_INDEX,detailed=true}
	for code in ([?]u16{42,105,15,29,106,46,30,24,49,47,45,44,21,31,104,109}) {
		input_key(&s,{8,{code,1}},100)
		if code != 42 && code != 29 { input_key(&s,{8,{code,0}},101) }
	}
	for code in ([2]u16{42,29}) { input_key(&s,{8,{code,0}},102) }
	want := [?]u8{2,9,6,'c','a','o','n','v','x','z','y',protocol.KEY_SAVE_AS,128,129}
	bytes,mods: [64]u8
	testing.expect(t,!s.cancel && stage_client_keys(&s,bytes[:],mods[:]) == len(want))
	for ch,i in want { testing.expect(t,bytes[i] == ch && mods[i] == (1 if i < 2 else 3)) }
	testing.expect(t,claim_client_input(&s,8,u8(len(want)),false))
	input_key(&s,{8,{29,1}},103)
	input_key(&s,{8,{17,1}},104)
	testing.expect(t,s.action == .Close_Window && s.count == 0)
	plain := Input_Service{focused=true,active=true,generation=9}
	input_key(&plain,{9,{29,1}},105)
	input_key(&plain,{9,{46,1}},106)
	testing.expect(t,plain.cancel && plain.count == 0)
}

@(test)
application_input_cut_is_bound_to_admission :: proc(t: ^testing.T) {
	m := new(Mixed)
	defer free(m)
	mixed_scene(m,{{0,0,652,316},{700,0,660,344},{400,400,656,432}},{2,0,1})
	rest_at(m,{506,504})
	targets := [3]Input_Service{{generation=1},{generation=2},{generation=3,detailed=true,active=true,focused=true,slot=2}}
	g := Input_Group{desktop=1,scene=1,targets=targets[:],selected=2}
	s := &targets[2]
	p := Point_Stream{announced=true}
	send :: proc(p: ^Point_Stream, g: ^Input_Group, e: protocol.Pointer_Change) -> bool {
		msg := abi.Message{op=protocol.POINTER_READ,length=size_of(e)}
		raw := transmute([size_of(e)]u8)e
		copy(msg.bytes[:],raw[:])
		return accept_points(p,0,&msg,10,g)
	}
	down := protocol.Pointer_Change{1,protocol.POINTER_LEFT,1}
	up := protocol.Pointer_Change{1,protocol.POINTER_LEFT,0}
	queue_input(s,'x',false,7)
	s.keys.held[42] = true
	testing.expect(t,send(&p,&g,down))
	s.keys.held[42] = false
	queue_input(s,'y',false,11)
	testing.expect(t,send(&p,&g,up))
	testing.expect(t,send(&p,&g,down) && send(&p,&g,up))
	queue_input(s,'z',false,12)
	for i in 0..<2 {
		q: Point_Question
		r: Point_Receipt
		bytes: [1]u8
		testing.expect(t,keys_before_point(&p,s) == 1 && !ask_scene(&p,&g,12,&q))
		testing.expect(t,stage_client_keys(s,bytes[:]) == 1 && bytes[0] == u8(120+i))
		testing.expect(t,keys_before_point(&p,s) == 0 && ask_scene(&p,&g,13,&q))
		testing.expect(t,resolve_points(&m.cursor,{1920,1080},&m.scene,1,&q,&m.reply,Window_Menu{focus=3}))
		testing.expect(t,finish_points(&p,&g,&m.reply,14,&r))
		testing.expect(t,r.generation == 3 && r.clicks == 0 && r.changes == (1 if i == 0 else 7))
		testing.expect(t,r.modifiers[0] == u8(1-i) && !s.lost)
	}
	testing.expect(t,s.count == 1 && claim_client_input(s,3,2,false))
	testing.expect(t,send(&p,&g,down) && refresh_target(s,4))
	q: Point_Question
	r: Point_Receipt
	testing.expect(t,ask_scene(&p,&g,16,&q))
	testing.expect(t,resolve_points(&m.cursor,{1920,1080},&m.scene,1,&q,&m.reply,Window_Menu{focus=3}))
	testing.expect(t,finish_points(&p,&g,&m.reply,17,&r) && r.changes == 0 && r.clicks == 0)
}

@(test)
application_uses_confirmed_image_and_bounded_capture :: proc(t: ^testing.T) {
	testing.expect(t,input_view(7,10,10,false) == 0 && input_view(7,10,9,false) == 0)
	testing.expect(t,input_view(7,10,11,true) == 0 && input_view(7,10,11,false) == 7)
	d: protocol.Window_Input
	hold: Client_Hold
	route := Client_Hold{3,5,{400,400}}
	inside := Point_Result{pixel={413,446}}
	outside := Point_Result{pixel={1500,50}}
	down := Point_Sample{{1,protocol.POINTER_LEFT,1},11}
	up := Point_Sample{{1,protocol.POINTER_LEFT,0},15}
	move := Point_Sample{{2,0,4},12}
	for i in 0..<3 {
		testing.expect(t,!client_point(&d,&hold,down,inside,i!=0,i!=1,route,protocol.CLIENT_MIN,0 if i==2 else 7,1,0))
	}
	testing.expect(t,!client_point(&d,&hold,move,outside,true,false,route,protocol.CLIENT_MIN,7,1,0))
	testing.expect(t,client_point(&d,&hold,down,inside,true,true,route,protocol.CLIENT_MIN,7,1,1))
	for _ in 0..<30 { testing.expect(t,client_point(&d,&hold,move,outside,true,false,route,protocol.CLIENT_MIN,8,1,0)) }
	testing.expect(t,client_point(&d,&hold,up,outside,true,false,route,protocol.CLIENT_MIN,8,2,0))
	testing.expect(t,d.count == 3 && d.points[0].view == 7 && d.points[0].position == {5,6} && d.points[0].modifiers == 1)
	testing.expect(t,d.points[1].kind == .Drag && d.points[1].position == {639,0} && d.points[1].outside == 6)
	testing.expect(t,d.points[2].kind == .Up && d.points[2].after == 2 && hold == {})
	testing.expect(t,!client_point(&d,&hold,up,outside,true,false,route,protocol.CLIENT_MIN,8,2,0))
	for i in 0..<4 {
		d = {}
		testing.expect(t,client_point(&d,&hold,down,inside,true,true,route,protocol.CLIENT_MIN,7,1,0))
		changed := route
		switch i {
		case 0: changed.mapping += 1
		case 1: changed.origin[0] += 1
		case 2: changed.generation += 1
		case 3: // release lost its admission
		}
		testing.expect(t,client_point(&d,&hold,up,inside,i!=3,true,changed,protocol.CLIENT_MIN,7,1,0))
		testing.expect(t,hold == {} && d.count == 0 && d.cancelled == 1)
	}
	d = {}
	wheel := Point_Sample{{2,protocol.POINTER_WHEEL,1},19}
	for _ in 0..=len(d.points) { testing.expect(t,client_point(&d,&hold,wheel,inside,true,true,route,protocol.CLIENT_MIN,7,0,0)) }
	testing.expect(t,d.count == 0 && d.cancelled == 1 && d.points == {})
	testing.expect(t,!client_point(&d,&hold,down,inside,true,true,route,protocol.CLIENT_MIN,8,1,0))
}

@(test)
full_client_does_not_pin_the_desktop :: proc(t: ^testing.T) {
	m := new(Mixed)
	defer free(m)
	mixed_scene(m,{{0,0,652,316},{700,0,660,344},{400,400,656,432}},{2,0,1})
	for frame in ([2]bool{true,false}) {
		rest_at(m,{506,420 if frame else 504})
		targets := [3]Input_Service{{generation=1},{generation=2},{generation=3,detailed=true,active=true,focused=true,slot=2}}
		g := Input_Group{desktop=1,scene=1,targets=targets[:],selected=2}
		s := &targets[2]
		s.staged = 64
		queue_input(s,'z',false,5)
		p := Point_Stream{announced=true}
		down := protocol.Pointer_Change{1,protocol.POINTER_LEFT,1}
		raw := transmute([size_of(down)]u8)down
		msg := abi.Message{op=protocol.POINTER_READ,length=size_of(down)}
		copy(msg.bytes[:],raw[:])
		testing.expect(t,accept_points(&p,0,&msg,10,&g))
		q: Point_Question
		r: Point_Receipt
		testing.expect(t,ask_scene(&p,&g,11,&q))
		testing.expect(t,resolve_points(&m.cursor,{1920,1080},&m.scene,1,&q,&m.reply,Window_Menu{focus=3}))
		testing.expect(t,finish_points(&p,&g,&m.reply,12,&r))
		testing.expect(t,r.frames == u32(frame) && r.changes == 0 && r.cancelled == !frame)
		testing.expect(t,claim_client_input(s,3,64,false) && read_input(s,3) == 'z')
	}
}

@(test)
lost_application_press_retires_only_uncertain_typing :: proc(t: ^testing.T) {
	for i in 0..<4 {
		s := Input_Service{active=true,focused=true,detailed=true,generation=3,slot=2}
		p := Point_Stream{head=63,count=1}
		p.epochs[63][2] = 3
		p.samples[63] = {{1,protocol.POINTER_LEFT,1},10}
		queue_input(&s,13,false,11)
		switch i {
		case 1: p.key_cut[63] = 1 // Enter preceded the press.
		case 2: p.samples[63].change = {2,protocol.POINTER_WHEEL,1}
		case 3: p.epochs[63][2] = 2
		}
		interrupt_client_keys(&p,&s)
		if i == 0 { testing.expect(t,s.count == 0 && s.lost && !s.active && s.action == .Input_Lost) }
		else { testing.expect(t,!s.lost && read_input(&s,3) == 13) }
	}
}

@(test)
return_drag_preserves_the_turn_and_cancels_on_overflow :: proc(t: ^testing.T) {
	route := Client_Hold{3,5,{400,400}}
	for delta in ([3]Point{{100,0},{0,100},{100,60}}) {
		d: protocol.Window_Input
		hold: Client_Hold
		inside := Point_Result{pixel={454,480}}
		far := inside
		far.pixel += delta
		press := Point_Sample{{1,protocol.POINTER_LEFT,1},11}
		testing.expect(t,client_point(&d,&hold,press,inside,true,true,route,protocol.CLIENT_MIN,7,0,0))
		for i in 1..=len(d.points) {
			pos := far if i%2 == 1 else inside
			motion := Point_Sample{{2,0,1},11+u64(i)}
			testing.expect(t,client_point(&d,&hold,motion,pos,true,true,route,protocol.CLIENT_MIN,7,0,0))
			if i == len(d.points) { break }
			testing.expect(t,int(d.count) == i+1 && d.cancelled == 0)
			expected := [2]u16{u16(pos.pixel[0]-408),u16(pos.pixel[1]-440)}
			testing.expect(t,d.points[i].position == expected && d.points[i].time_ns == motion.time_ns)
		}
		testing.expect(t,d.count == 0 && d.points == {} && d.cancelled == 1 && hold == {})
	}
}

@(test)
automatic_repeat_cannot_authorize_a_new_image :: proc(t: ^testing.T) {
	for detail in ([2]bool{false,true}) {
		s := Input_Service{active=true,focused=true,generation=1,slot=CLIENT_INDEX,detailed=detail}
		queue_input(&s,'y',false,10)
		testing.expect(t,input_view(5,9,s.first_key_ns,false) == 5)
		queue_input(&s,'y',true,20)
		testing.expect(t,input_view(5,9,s.first_key_ns,false) == 0)
		keys: [2]u8
		testing.expect(t,stage_client_keys(&s,keys[:]) == 2 && keys == {'y','y'})
		testing.expect(t,claim_client_input(&s,1,2,false))
		queue_input(&s,'y',true,30)
		testing.expect(t,input_view(6,25,s.first_key_ns,false) == 0)
		testing.expect(t,read_input(&s,1) == 'y')
		queue_input(&s,'y',false,40)
		testing.expect(t,input_view(6,25,s.first_key_ns,false) == 6)
	}
}
