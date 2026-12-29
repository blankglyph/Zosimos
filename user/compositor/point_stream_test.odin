#+build !freestanding
package compositor

import "core:testing"
import "os:abi"
import "os:protocol"
import "os:render"
import term "os:terminal"

@(test)
relative_capture_ends_on_withdrawal_even_between_checks :: proc(t: ^testing.T) {
	p := Point_Stream{window=true,announced=true}
	arm, first, next :: abi.HOST_ARM, abi.HOST_CHECK, abi.HOST_CHECK_NEXT
	testing.expect(t,capture_answer(&p,first,true) == first)
	for interrupted in ([2]bool{false,true}) {
		testing.expect(t,capture_answer(&p,arm,true) == (arm | abi.HOST_ALLOW))
		if !interrupted {
			testing.expect(t,capture_answer(&p,first,true) == (first | abi.HOST_ALLOW))
			testing.expect(t,capture_answer(&p,next,true) == (next | abi.HOST_ALLOW))
		}
		withdraw_points(&p)
		testing.expect(t,capture_answer(&p,first,true) == first)
	}
	for state in ([6]Pointer_Notice{.Spare,.Checking,.Release,.Returning,.Resume,.Unavailable}) {
		notice(&p,state)
		testing.expect(t,capture_answer(&p,arm,true) == arm)
		notice(&p,.Normal)
		testing.expect(t,capture_answer(&p,next,true) == next)
	}
	testing.expect(t,capture_answer(&p,arm,true) == (arm | abi.HOST_ALLOW))
	testing.expect(t,capture_answer(&p,first,false) == first)
	testing.expect(t,capture_answer(&p,next,true) == next)
	p.absolute = true
	testing.expect(t,capture_answer(&p,arm,true) == arm)
}

// Compare the live private reader and recognizer against every original
// motion. Observe the view at the key, the turn and the final release.
@(test)
scroll_drag_matches_uncombined_turns_and_interleaved_keys :: proc(t: ^testing.T) {
	for combine in ([2]bool{false,true}) {
		order: Event_Order
		r := Reader{order=&order,scroll=true}
		s := Input_Service{generation=2,reader=&r,focused=true,active=true}
		doc := term.Text_Buffer{rows=8,columns=44,row=7,layout=.Grid,history={enabled=true,count=40}}
		track: Track_Gesture
		x :: TRACK_LEFT+16
		y :: TRACK_END-TRACK_THUMB/2
		route_pointer(&s,{kind=.Button_Down,code=protocol.POINTER_LEFT,mapping=7,time_ns=1,point={x,y}})
		// The first crossing must remain a drag even after returning
		// exactly to the press. Ordered typing splits the outbound leg.
		for dy,i in ([18]int{1,2,3,4,5,9,12,24,36,48,60,48,36,24,12,8,4,0}) {
			route_pointer(&s,{kind=.Absolute,code=protocol.POINTER_LEFT,mapping=7,
			                  time_ns=u64(i+2),point={x,y-i64(dy)},combine=combine})
			if dy == 24 && i == 7 { reader_key(&s,'a',false,i+2) }
		}
		route_pointer(&s,{kind=.Button_Up,code=protocol.POINTER_LEFT,mapping=7,time_ns=20,point={x,y}})
		testing.expect(t, (r.box.queues[.Pointer].combined > 0) == combine)
		observe_input(&s)
		req := Reader_Request{READER_VERSION,3,2,1,7}
		last, start, peak, letters := u64(0),u64(0),0,0
		for reader_pending(&r) {
			m: abi.Message
			bytes := transmute([size_of(req)]u8)req
			copy(m.bytes[:],bytes[:])
			packet: Reader_Packet
			ok := reader_reply(&s,&m,size_of(req)) == 0 && decode_reader(req,last,&m,&packet)
			testing.expect(t,ok)
			if !ok { return }
			for e in packet.events[:packet.count] {
				last = e.sequence
				if e.mapping == 0 {
					testing.expect(t,e.code == 'a' && doc.history.back == 24*40/TRACK_TRAVEL)
					letters += 1
					continue
				}
				_ = track_event(&track,&doc,e)
				if track.button.dragging && start == 0 { start = e.time_ns }
				peak = max(peak,doc.history.back)
			}
		}
		testing.expect(t,start == 6 && peak == 60*40/TRACK_TRAVEL && letters == 1)
		testing.expect(t,last == 21 && !track.button.dragging && track.button.held.button == 0 &&
		                 track.button.previous.button == 0 && doc.history.back == 0)
	}
}

@(test)
native_console_restores_every_column_and_row_at_the_original_pixel :: proc(t: ^testing.T) {
	c: Scene_Point
	m, ok := render.cursor_map({1920,1080},100)
	testing.expect(t,ok)
	c.known = {true,true}
	for size,axis in ([2]int{1920,1080}) {
		for pixel in 0..<size {
			value := u32(pixel*32767/size)
			_, valid := move_point(&c,m,POINT_CONSOLE,{3,u16(axis),value})
			testing.expect(t,valid)
			testing.expect(t,c.last.pixel[axis] == u32(pixel))
		}
	}
}

@(test)
acknowledge_only_a_delivered_press_on_the_exact_generation :: proc(t: ^testing.T) {
	order: Event_Order
	r := Reader{order=&order}
	s := Input_Service{reader=&r,active=true,focused=true,generation=3}
	m: abi.Message
	request := transmute([size_of(Reader_Request)]u8)Reader_Request{READER_VERSION,1,3,0,0}
	receipt := transmute([size_of(Reader_Receipt)]u8)Reader_Receipt{READER_VERSION,0,3,1}
	reader_key(&s,'a',false,50)
	testing.expect(t,r.pending == 1 && r.copied == 0)
	copy(m.bytes[:],receipt[:])
	testing.expect(t,reader_reply(&s,&m,len(receipt)) == abi.DENIED && r.pending == 1)
	copy(m.bytes[:],request[:])
	testing.expect(t,reader_reply(&s,&m,len(request)) == 0 && r.copied == 1)
	reader_key(&s,13,false,51)
	copy(m.bytes[:],receipt[:])
	testing.expect(t,reader_reply(&s,&m,len(receipt)) == 0 && r.pending == 2)
	testing.expect(t,reader_reply(&s,&m,len(receipt)) == abi.DENIED)
	copy(m.bytes[:],request[:])
	testing.expect(t,reader_reply(&s,&m,len(request)) == 0 && r.copied == 2)
	for gen in ([2]u64{2,3}) {
		receipt = transmute([size_of(Reader_Receipt)]u8)Reader_Receipt{READER_VERSION,0,gen,2}
		copy(m.bytes[:],receipt[:])
		rc := reader_reply(&s,&m,len(receipt))
		testing.expect(t,rc == (0 if gen == 3 else abi.DENIED) && r.pending == (0 if gen == 3 else 2))
	}
	reader_key(&s,'a',true,52)
	testing.expect(t,r.pending == 0)
	reader_key(&s,'b',false,53)
	drop_text(&s)
	testing.expect(t,r.pending == 0 && r.copied == 0)
}

@(test)
an_unsettled_enter_needs_review_but_not_a_release_or_repeat :: proc(t: ^testing.T) {
	k: Keymap
	m: abi.Message
	b := protocol.Key_Batch{generation=9}
	b.keys[0], b.keys[1], b.keys[2] = {42,1},{30,2},{42,0}
	testing.expect(t,protocol.encode_keys(&m,&b,3) && !interrupted_typing(&k,9,&m,true))
	b.keys[3] = {28,1}
	testing.expect(t,protocol.encode_keys(&m,&b,4) && interrupted_typing(&k,9,&m,true))
}

@(test)
host_interruption_drops_selection_and_preserves_the_recovery_budget :: proc(t: ^testing.T) {
	s := Input_Service{focused=true,action=.Point_Window}
	cancel_point_selection(&s)
	testing.expect(t,!s.active && s.action == .None)
	s.active,s.generation = true,3
	stream: Point_Stream
	choose_window(&s,&stream,9)
	cancel_point_selection(&s)
	testing.expect(t,s.active && s.changed && s.action == .None)
	choose_window(&s,&stream,9)
	s.paused = true
	cancel_point_selection(&s)
	testing.expect(t,!s.active && s.action == .None)
	for spent in ([2]bool{false,true}) {
		p := Point_Stream{announced=true,absolute=true}
		p.recovery.spent = spent
		state := protocol.Point_State{protocol.POINT_BARRIER_VERSION,.Flush,1,1,u8(!spent)}
		testing.expect(t,!confirm_state(&p,.Flush,state))
		state.spent = u8(spent)
		testing.expect(t,confirm_state(&p,.Flush,state) && p.recovery.cue.state == .Returning)
		p.count = 1
		p.samples[0].change = {1,protocol.POINTER_LEFT,0}
		filter_recovery(&p)
		testing.expect(t,p.count == 0 && p.recovery.cue.state == .Normal && p.recovery.spent == spent)
	}
}

@(test)
only_the_exact_retained_output_can_activate_once :: proc(t: ^testing.T) {
	k := Keyboard{revision=3}
	f := Copy_Frame{published=7,focus_request=3}
	cue := Retained_Cue{3,7}
	testing.expect(t, !confirm_retained(cue,&k,&f,false))
	testing.expect(t, !confirm_retained({2,7},&k,&f,true))
	testing.expect(t, !confirm_retained({3,6},&k,&f,true))
	k.target = 2
	testing.expect(t, !confirm_retained(cue,&k,&f,true))
	k.target = 0
	cancel_activation(&f)
	testing.expect(t, !confirm_retained(cue,&k,&f,true))
	k.revision, f.focus_request = 4,4
	testing.expect(t, !confirm_retained(cue,&k,&f,true))
	testing.expect(t, confirm_retained({4,7},&k,&f,true))
	testing.expect(t, !confirm_retained({4,7},&k,&f,true))
}

@(test)
targeting_preserves_press_before_reversal_and_never_guesses_unseen_aim :: proc(t: ^testing.T) {
	surfaces := []Surface{{area={0,0,10,10},visible=true},{area={10,0,10,10},visible=true}}
	scene := Pointer_Scene{surfaces=surfaces,windows={ids={1,2,{}}},layouts={7,8,{}}}
	q := Point_Question{version=POINT_VERSION,absolute=1,count=4,ticket=1}
	q.samples[0] = {{3,0,32767},21}
	q.samples[1] = {{3,1,32767},21}
	q.samples[2] = {{1,protocol.POINTER_LEFT,1},21}
	q.samples[3] = {{3,0,0},21}
	c: Scene_Point
	a: Point_Answer
	testing.expect(t, resolve_points(&c,{20,10},&scene,3,&q,&a))
	testing.expect(t, a.results[2].slot == 0 && a.results[3].slot == 1)
	c.shown = {protocol.CURSOR_ARROW,{19,9}}
	testing.expect(t, resolve_points(&c,{20,10},&scene,3,&q,&a))
	testing.expect(t, a.results[2].slot == 2 && a.results[2].hit.local == {9,9} && c.pending.pixel == {0,9})
	c.flight = {protocol.CURSOR_ARROW,{8,9}}
	testing.expect(t, resolve_points(&c,{20,10},&scene,3,&q,&a))
	testing.expect(t, a.results[2].slot == 0)
}

@(test)
targeting_never_recycles_a_ticket_or_accepts_a_partial_packet :: proc(t: ^testing.T) {
	targets := [2]Input_Service{{active=true,focused=true,generation=1},{generation=2}}
	g := Input_Group{targets=targets[:],desktop=1,scene=2}
	p: Point_Stream
	m := abi.Message{op=protocol.POINTER_READ}
	testing.expect(t, accept_points(&p,1,&m,10))
	changes := [2]protocol.Pointer_Change{{1,protocol.POINTER_LEFT,1},{3,2,1}}
	copy(m.bytes[:], (cast(^[size_of(changes)]u8)&changes)[:])
	m.length = size_of(changes)
	testing.expect(t, !accept_points(&p,1,&m,11) && p.count == 0)
	m.length -= 1
	testing.expect(t, !accept_points(&p,1,&m,11) && p.count == 0)
	m.length = size_of(changes[0])
	q: Point_Question
	for turn in 0..<5 {
		// A duplicate down after the retired selection cannot activate a
		// new owner. Release first, then make a distinct fresh press.
		changes[0].value = 0 if turn == 3 else 1
		copy(m.bytes[:],(cast(^[size_of(changes)]u8)&changes)[:m.length])
		testing.expect(t, accept_points(&p,1,&m,12))
		testing.expect(t, ask_scene(&p,&g,13,&q) && !ask_scene(&p,&g,14,&q))
		a := Point_Answer{version=POINT_VERSION,count=1,ticket=q.ticket,revision=2}
		a.results[0] = {slot=2,hit={window=9,mapping=2}}
		if turn == 0 {
			testing.expect(t, !finish_points(&p,&g,&a,p.deadline))
			withdraw_points(&p)
		} else {
			if turn == 1 { targets[1].generation += 1 }
			testing.expect(t, finish_points(&p,&g,&a,15))
			testing.expect(t, !finish_points(&p,&g,&a,16))
		}
		testing.expect_value(t, targets[0].active,turn < 4)
	}
	testing.expect(t, p.selection == 9 && next_shortcut(&targets[0]) == .Point_Window)
}

@(test)
reader_packet_is_immediate_bounded_and_checked_against_both_grants :: proc(t: ^testing.T) {
	order: Event_Order
	r := Reader{order=&order,scroll=true}
	s := Input_Service{generation=2,reader=&r,focused=true,active=true}
	req := Reader_Request{READER_VERSION,1,2,0,0}
	m: abi.Message
	for i in 0..<7 {
		switch i {
		case 1: reader_key(&s,'a',false,50)
		case 2:
			reader_wheel(&s,7,51,1)
			reader_key(&s,'b',false,52)
			observe_input(&s)
		case 3: req.pointer, req.mapping = 1,7
		case 4: req.limit = READER_TURN+1
		case 5: req.limit = READER_TURN
		case 6:
			reader_key(&s,13,false,53)
			cancel_input(&s)
			testing.expect(t,!reader_pending(&r) && s.changed)
		}
		bytes := transmute([size_of(req)]u8)req
		copy(m.bytes[:],bytes[:])
		testing.expect(t,reader_reply(&s,&m,size_of(req)-1) == abi.INVALID)
		rc := reader_reply(&s,&m,size_of(req))
		switch i {
		case 0: testing.expect(t,rc == abi.WOULD_BLOCK)
		case 2,6: testing.expect(t,rc == abi.DENIED)
		case 4: testing.expect(t,rc == abi.INVALID)
		case:
			packet: Reader_Packet
			testing.expect(t,rc == 0 && decode_reader(req,0,&m,&packet))
			e := packet.events[0]
			testing.expect(t,packet.count == 1 && e.sequence == u64(i/2+1) && e.time_ns == e.sequence+49)
			testing.expect(t,!decode_reader(req,e.sequence,&m,&packet))
			if i == 3 { testing.expect(t,e.y == 1 && reader_pending(&r)) }
			m.length -= 1
			testing.expect(t,!decode_reader(req,0,&m,&packet))
		}
	}
}

@(test)
reader_new_press_requires_a_current_primary_button :: proc(t: ^testing.T) {
	r := Reader_Request{READER_VERSION,1,3,7,11}
	p := Reader_Packet{version=READER_VERSION,count=1}
	p.events[0] = {READER_NEW_PRESS,protocol.POINTER_LEFT,1,1,7,11,636,108}
	m := abi.Message{length=8+size_of(Reader_Event)}
	out: Reader_Packet
	for step in 0..<5 {
		switch step {
		case 1: p.version = 2
		case 2: p.version, p.events[0].code = READER_VERSION,protocol.POINTER_LEFT+1
		case 3: p.events[0].code, p.events[0].mapping = protocol.POINTER_LEFT,12
		case 4: p.events[0].mapping, p.events[0].generation = 11,6
		}
		bytes := transmute([size_of(p)]u8)p
		copy(m.bytes[:],bytes[:])
		testing.expect(t,decode_reader(r,0,&m,&out) == (step == 0))
	}
}

@(test)
reader_rechecks_a_reused_layout_without_losing_the_next_key :: proc(t: ^testing.T) {
	order: Event_Order
	r := Reader{order=&order,scroll=true}
	s := Input_Service{generation=9,reader=&r,focused=true,active=true}
	reader_key(&s,'a',false,50)
	reader_wheel(&s,7,51,1)
	reader_key(&s,'b',false,52)
	before := route_request(&s,2)
	m: abi.Message
	wrong := before
	wrong.version += 1
	testing.expect(t,route_reply(&s,wrong,&m) == abi.INVALID)
	wrong = before
	wrong.limit = 0
	testing.expect(t,route_reply(&s,wrong,&m) == abi.INVALID)
	packet: Reader_Packet
	if !testing.expect(t,route_reply(&s,before,&m) == 0 && decode_reader(before,0,&m,&packet)) { return }
	testing.expect(t,packet.count == 2 && packet.events[0].code == 'a' &&
	               packet.events[1].code == protocol.POINTER_WHEEL && reader_pending(&r))
	copied := m
	last := packet.events[1].sequence
	// Reuse the exact layout number. Old status cannot read through
	// the interruption or authorize the copied wheel under a new grant.
	cancel_reader_pointer(&s)
	reader_wheel(&s,7,53,-1)
	testing.expect(t,s.changed && route_reply(&s,before,&m) == abi.DENIED)
	after := route_request(&s,2)
	testing.expect(t,after.pointer > before.pointer && after.keys == before.keys && after.mapping == before.mapping)
	testing.expect(t,route_reply(&s,before,&m) == abi.DENIED && !decode_reader(after,0,&copied,&packet))
	if !testing.expect(t,route_reply(&s,after,&m) == 0 && decode_reader(after,last,&m,&packet)) { return }
	testing.expect(t,packet.count == 2 && packet.events[0].code == 'b' && packet.events[0].time_ns == 52 &&
	               packet.events[1].code == protocol.POINTER_WHEEL && packet.events[1].y == -1)
	wrong = after
	wrong.limit = 1
	testing.expect(t,!decode_reader(wrong,last,&m,&packet))
	wrong = after
	wrong.mapping += 1
	testing.expect(t,!decode_reader(wrong,last,&m,&packet))
	testing.expect(t,route_reply(&s,after,&m) == abi.WOULD_BLOCK)
}

@(test)
independent_history_preserves_enter_until_the_keyboard_itself_overflows :: proc(t: ^testing.T) {
	order: Event_Order
	r := Reader{order=&order,scroll=true}
	s := Input_Service{generation=9,reader=&r,focused=true,active=true}
	reader_key(&s,13,false,1)
	for i in 0..<65 { reader_wheel(&s,10,u64(i+2),-1) }
	testing.expect(t,s.changed && !s.lost && pointer_status(&r.box) == {} && r.box.queues[.Keys].count == 1)
	for i in 0..<64 { reader_key(&s,'h',false,i+100) }
	testing.expect(t,s.lost && s.changed && !reader_pending(&r) && s.action == .Input_Lost)
}

@(test)
fresh_reader_boundary_keeps_ticket_and_rejects_inherited_state :: proc(t: ^testing.T) {
	p := Point_Stream{announced=true,absolute=true,ticket=8,count=3,issued=2}
	notice(&p,.Spare)
	stale := p.recovery.cue
	testing.expect(t,p.count == 0 && p.issued == 0 && p.ticket == 8)
	confirm_key(&p.recovery,{code=87,value=1})
	testing.expect(t,acknowledge_invitation(&p.recovery,stale))
	finish_key_check(&p.recovery)
	confirm_key(&p.recovery,{code=87,value=0})
	testing.expect(t,!p.recovery.confirmed)
	confirm_key(&p.recovery,{code=87,value=1})
	confirm_key(&p.recovery,{code=87,value=0})
	testing.expect(t,p.recovery.confirmed)
	notice(&p,.Checking)
	testing.expect(t,!acknowledge_invitation(&p.recovery,stale))
	state := protocol.Point_State{protocol.POINT_BARRIER_VERSION,.Start,1,1,0}
	testing.expect(t,!confirm_state(&p,.Start,state))
	state.buttons, state.absolute = 0,0
	testing.expect(t,!confirm_state(&p,.Start,state))
	state.absolute = 1
	state.spent = 2
	testing.expect(t,!confirm_state(&p,.Start,state))
	state.spent = 1
	testing.expect(t,confirm_state(&p,.Start,state) && p.recovery.cue.state == .Normal && p.ticket == 8)
	testing.expect(t,p.recovery.spent)
	testing.expect(t,!confirm_state(&p,.Start,state))
}
