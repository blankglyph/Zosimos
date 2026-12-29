#+build !freestanding
package compositor

import "core:testing"
import "os:abi"
import "os:gesture"
import "os:protocol"
import term "os:terminal"

// Paired-kit components with explicit collection, presentation and read
// boundaries. No substitute for the freestanding IPC or the two device loops.
Route_Trial :: struct {
	order: Event_Order,
	readers: [2]Reader,
	services: [2]Input_Service,
	group: Input_Group,
	areas: [2]Surface,
	scene: Pointer_Scene,
	stream: Point_Stream,
	cursor: Scene_Point,
	clock: int,
	last: [2]u64,
}

route_start :: proc(t: ^testing.T, f: ^Route_Trial, focus := 0, absolute := true) {
	f^ = {clock=1}
	rects, ok := grid_areas({true,true},{1920,1080})
	testing.expect(t,ok)
	for &s,i in f.services {
		f.areas[i] = {area=rects[i],visible=true}
		f.readers[i] = {order=&f.order,scroll=true}
		s = {generation=3,reader=&f.readers[i],active=i==focus,focused=i==focus}
	}
	f.group = {targets=f.services[:],desktop=1,scene=2,selected=focus}
	f.scene = {surfaces=f.areas[:],windows={last=12,ids={11,12,{}}},header=40,layouts={11,12,{}}}
	m := abi.Message{op=protocol.POINTER_READ}
	testing.expect(t,accept_points(&f.stream,int(absolute),&m,1,&f.group))
}

route_accept :: proc(t: ^testing.T, f: ^Route_Trial, changes: ..protocol.Pointer_Change) {
	f.clock += 125_000
	m := abi.Message{op=protocol.POINTER_READ}
	for e,i in changes {
		bytes := transmute([size_of(e)]u8)e
		copy(m.bytes[i*size_of(e):],bytes[:])
		m.length += size_of(e)
	}
	testing.expect(t,accept_points(&f.stream,int(f.stream.absolute),&m,f.clock,&f.group))
}

route_question :: proc(t: ^testing.T, f: ^Route_Trial) -> Point_Answer {
	q: Point_Question
	a: Point_Answer
	testing.expect(t,ask_scene(&f.stream,&f.group,f.clock,&q))
	testing.expect(t,resolve_points(&f.cursor,{1920,1080},&f.scene,7,&q,&a))
	return a
}

route_finish :: proc(t: ^testing.T, f: ^Route_Trial, a: ^Point_Answer) {
	testing.expect(t,finish_points(&f.stream,&f.group,a,f.clock+1))
	// The fixture explicitly confirms the cursor after this question.
	f.cursor.shown = f.cursor.last
}

route_report :: proc(t: ^testing.T, f: ^Route_Trial, changes: ..protocol.Pointer_Change) {
	route_accept(t,f,..changes)
	a := route_question(t,f)
	route_finish(t,f,&a)
}

route_axis :: proc(axis: u16, pixel: int) -> protocol.Pointer_Change {
	end := 1919 if axis == 0 else 1079
	return {3,axis,u32((pixel*32767+end/2)/end)}
}

route_aim :: proc(t: ^testing.T, f: ^Route_Trial, x,y: int) {
	route_report(t,f,route_axis(0,x),route_axis(1,y))
	testing.expect(t,f.cursor.shown.pixel == {u32(x),u32(y)})
}

route_key :: proc(t: ^testing.T, f: ^Route_Trial, code, value: u16) {
	f.clock += 125_000
	s := &f.services[f.group.selected]
	b := protocol.Key_Batch{generation=s.generation}
	b.keys[0] = {code,value}
	m: abi.Message
	testing.expect(t,protocol.encode_keys(&m,&b,1) && input_reports(s,&m,false,f.clock,&f.stream.recovery,stream=&f.stream))
}

route_request :: proc(s: ^Input_Service, limit: u32) -> Reader_Request {
	keys := observe_input(s)
	p := pointer_status(&s.reader.box)
	return {READER_VERSION,limit,keys.generation,p.generation,p.layout}
}

route_reply :: proc(s: ^Input_Service, req: Reader_Request, m: ^abi.Message) -> int {
	bytes := transmute([size_of(req)]u8)req
	copy(m.bytes[:],bytes[:])
	return reader_reply(s,m,size_of(req))
}

route_read :: proc(t: ^testing.T, f: ^Route_Trial, slot: int, limit: u32 = READER_TURN) -> Reader_Packet {
	service, method := input_method(&f.group,protocol.input_route(slot).read)
	if !testing.expect(t,service == &f.services[slot] && method == protocol.INPUT_READ) { return {} }
	req := route_request(service,limit)
	m: abi.Message
	rc := route_reply(service,req,&m)
	if rc == abi.WOULD_BLOCK {
		testing.expect(t,!reader_pending(&f.readers[slot]))
		return {}
	}
	packet: Reader_Packet
	if !testing.expect(t,rc == 0 && decode_reader(req,f.last[slot],&m,&packet)) { return {} }
	f.last[slot] = packet.events[packet.count-1].sequence
	return packet
}

route_sample :: proc(e: Reader_Event) -> Input_Event {
	kind := Event_Kind.Button_Down if e.kind == READER_NEW_PRESS else Event_Kind(e.kind)
	return {kind=kind,new_click=e.kind == READER_NEW_PRESS,code=e.code,point={e.x,e.y},sequence=e.sequence,
	        generation=e.generation,mapping=e.mapping,time_ns=e.time_ns}
}

LEFT_PRESS :: protocol.Pointer_Change{1,protocol.POINTER_LEFT,1}
LEFT_RELEASE :: protocol.Pointer_Change{1,protocol.POINTER_LEFT,0}
WHEEL_UP :: protocol.Pointer_Change{2,protocol.POINTER_WHEEL,1}

// Each held sample is a separate real change. The reference sees the
// original local point even if that point is now over the other window.
route_gesture :: proc(t: ^testing.T, seed: u32, slot: int) {
	f: Route_Trial
	route_start(t,&f,slot)
	origin := 270+720*slot
	home := 100 if seed%3 == 0 else (300 if seed%3 == 1 else 200)
	route_aim(t,&f,origin+636,368+home)
	model := History_Model{back=20}
	raw: [48]History_Step
	n := 0
	state := seed
	for pass in 0..<2 {
		if pass == 1 {
			route_aim(t,&f,origin+636,368+home)
			f.clock += 401_000_000 if seed%8 == 0 else 1_000_000
		}
		p := gesture.Point{636,i64(home)}
		for step in 0..=17 {
			kind := Event_Kind.Absolute
			switch step {
			case 0:
				kind = .Button_Down
				route_report(t,&f,LEFT_PRESS)
			case 17:
				kind = .Button_Up
				route_report(t,&f,LEFT_RELEASE)
			case:
				if seed%4 == 0 { continue } // same-end clicks, inside and outside timeout
				axis := u16(1)
				switch step {
				case 1,2,3,4,5,6: p.y = i64(home+step)
				case 7:
					route_report(t,&f,{1,protocol.POINTER_LEFT+1,1},{1,protocol.POINTER_LEFT+1,0})
					axis = 0
					p.x = 800 if slot == 0 else -300
				case 8,9,10,11,12,13: p.y = i64(65+trace_draw(&state,264))
				case 14: p.y = i64(home)
				case 15:
					axis = 0
					p.x = 636 if seed%5 != 0 else 655
				case 16: p.y = i64(home)
				}
				coord := origin+int(p.x) if axis == 0 else 368+int(p.y)
				route_report(t,&f,route_axis(axis,coord))
			}
			e := Input_Event{kind=kind,code=protocol.POINTER_LEFT,point=p,time_ns=u64(f.clock),
			                 generation=1,mapping=u64(11+slot),sequence=u64(n+1)}
			raw[n] = history_step(&model,slot,e,true)
			n += 1
		}
	}
	check_track(t,&f,slot,raw[:n],model,seed)
}

check_track :: proc(t: ^testing.T, f: ^Route_Trial, slot: int, raw: []History_Step, model: History_Model, seed: u32) {
	n := len(raw)
	testing.expect(t,route_read(t,f,1-slot).count == 0 && f.group.selected == slot)
	c := History_Check{steps=raw}
	doc := term.Text_Buffer{rows=8,row=7,history={enabled=true,count=40,back=20}}
	track: Track_Gesture
	rec: gesture.Recognizer
	_ = gesture.reconcile(&rec,1,TRACK_SETTINGS)
	for {
		batch := route_read(t,f,slot,1+seed%6)
		if batch.count == 0 { break }
		for r in batch.events[:batch.count] {
			e := route_sample(r)
			g := gesture.Event{generation=e.generation,time_ns=e.time_ns,point=e.point,button=e.code,item=track_item(e.point)}
			#partial switch e.kind {
			case .Button_Down: g.kind = .Press
			case .Button_Up: g.kind = .Release
			case .Absolute: g.kind = .Move
			}
			if e.new_click { rec.previous = {} }
			outcome := gesture.consume(&rec,g)
			_ = track_event(&track,&doc,r)
			err := history_check(&c,slot,e,outcome,doc.history.back)
			if !testing.expectf(t,err == .OK,"seed=%d slot=%d prefix=%d got=%v gesture=%v history=%d mismatch=%v",
			                    seed,slot,c.at,e,outcome,doc.history.back,err) { return }
		}
	}
	testing.expectf(t,history_done(c) == .OK,"seed=%d slot=%d prefix=%d want=%d",seed,slot,c.at,n)
	testing.expect(t,model.back == doc.history.back && track.button.held == {} && !track.button.dragging &&
	                 !f.readers[slot].box.held && f.stream.buttons == {} && f.order.last == u64(n))
}

@(test)
history_paired_track_across_windows_and_partial_reads :: proc(t: ^testing.T) {
	for slot in 0..<2 {
		for seed in u32(1)..=60 { route_gesture(t,seed,slot) }
	}
}

@(test)
history_select_consume_and_reuse_with_a_copied_release :: proc(t: ^testing.T) {
	f: Route_Trial
	route_start(t,&f)
	route_aim(t,&f,1626,468)
	route_report(t,&f,LEFT_PRESS)
	testing.expect(t,f.stream.selection == 12 && !f.services[0].active && next_shortcut(&f.services[0]) == .Point_Window)
	route_key(t,&f,30,1) // activation gap
	testing.expect(t,select_input(&f.group,2,4))
	route_report(t,&f,LEFT_RELEASE)
	for slot in 0..<2 { testing.expect(t,route_read(t,&f,slot).count == 0) }

	route_report(t,&f,LEFT_PRESS,LEFT_RELEASE)
	old := route_request(&f.services[1],2)
	packet := route_read(t,&f,1,2)
	testing.expect(t,packet.count == 2 && packet.events[1].kind == u16(Event_Kind.Button_Up))
	track: Track_Gesture
	doc := term.Text_Buffer{rows=8,row=7,history={enabled=true,count=40}}
	_ = track_event(&track,&doc,packet.events[0])
	testing.expect(t,track.button.held.button == protocol.POINTER_LEFT)
	// Retire both grants before reusing the physical slot and point.
	testing.expect(t,select_input(&f.group,1,5))
	route_key(t,&f,30,1)
	typing := route_read(t,&f,0)
	testing.expect(t,typing.count == 1 && typing.events[0].code == 'a')
	f.scene.windows.ids[1] = 0
	f.scene.layouts[1] = u64(bind_window(&f.scene.windows,1))
	testing.expect(t,select_input(&f.group,2,6))
	route_report(t,&f,LEFT_PRESS,LEFT_RELEASE)
	fresh := route_request(&f.services[1],2)
	testing.expect(t,fresh.mapping == 13 && fresh.pointer > old.pointer && fresh.keys == 6)
	stale := route_sample(packet.events[1])
	testing.expect(t,!event_current(&f.readers[1].box,stale))
	testing.expect_value(t,gesture.reconcile(&track.button,fresh.pointer,TRACK_SETTINGS),.Cancel)
	testing.expect_value(t,gesture.consume(&track.button,{.Release,stale.generation,stale.time_ns,stale.point,stale.code,1}),.None)
	m: abi.Message
	testing.expect(t,route_reply(&f.services[1],old,&m) == abi.DENIED)
	packet = route_read(t,&f,1)
	testing.expect(t,packet.count == 2)
	for e in packet.events[:packet.count] {
		testing.expect(t,e.generation == fresh.pointer && e.mapping == 13)
		_ = track_event(&track,&doc,e)
	}
	testing.expect(t,doc.history.back == 1 && track.button.held == {} && route_read(t,&f,0).count == 0)
}

@(test)
history_interrupt_after_applied_drag_keeps_scroll_and_typing :: proc(t: ^testing.T) {
	for interruption in 0..<3 {
		f: Route_Trial
		route_start(t,&f)
		route_aim(t,&f,906,640)
		route_report(t,&f,LEFT_PRESS,route_axis(1,504))
		packet := route_read(t,&f,0)
		track: Track_Gesture
		doc := term.Text_Buffer{rows=8,row=7,history={enabled=true,count=40}}
		for e in packet.events[:packet.count] { _ = track_event(&track,&doc,e) }
		testing.expect(t,packet.count == 2 && doc.history.back == 40 && track.button.dragging)
		route_accept(t,&f,route_axis(1,640),LEFT_RELEASE)
		if interruption == 1 { f.areas[0].area.x += 1 }
		a := route_question(t,&f)
		route_key(t,&f,42,1)
		route_key(t,&f,30,1)
		switch interruption {
		case 0:
			route_key(t,&f,1,1) // Escape consumed by the hold
			route_finish(t,&f,&a)
		case 1:
			route_finish(t,&f,&a) // original mapping no longer valid
		case 2:
			testing.expect(t,!finish_points(&f.stream,&f.group,&a,f.stream.deadline))
			// The freestanding timeout branch does these two operations.
			for &s in f.services { cancel_reader_pointer(&s) }
			withdraw_points(&f.stream)
			testing.expect(t,!finish_points(&f.stream,&f.group,&a,f.clock+1))
		}
		r := &f.readers[0]
		testing.expect(t,f.services[0].changed && !r.box.held && pointer_status(&r.box) == {})
		testing.expect_value(t,gesture.reconcile(&track.button,pointer_status(&r.box).generation,TRACK_SETTINGS),.Cancel)
		testing.expect(t,!event_current(&r.box,route_sample(packet.events[0])))
		route_key(t,&f,30,0)
		route_key(t,&f,42,0)
		route_key(t,&f,48,1)
		route_report(t,&f,LEFT_RELEASE)
		keys := route_read(t,&f,0)
		testing.expect(t,keys.count == 2 && keys.events[0].code == 'A' && keys.events[1].code == 'b')
		testing.expect(t,doc.history.back == 40 && !track.button.dragging && route_read(t,&f,1).count == 0)
	}
}

@(test)
history_stalled_background_reader_and_keyboard_recovery :: proc(t: ^testing.T) {
	f: Route_Trial
	route_start(t,&f)
	route_aim(t,&f,1020,505)
	route_key(t,&f,42,1)
	route_report(t,&f,WHEEL_UP)
	first := route_read(t,&f,1,1)
	testing.expect(t,first.count == 1 && first.events[0].mapping == 12 && first.events[0].y == 1)
	for i in 0..<65 {
		route_report(t,&f,WHEEL_UP)
		route_key(t,&f,30,1)
		route_key(t,&f,30,0)
		a := route_read(t,&f,0,1)
		testing.expect(t,a.count == 1 && a.events[0].code == 'A' && a.events[0].mapping == 0)
		testing.expect(t,a.events[0].sequence == u64(3+2*i) && f.group.selected == 0)
	}
	r := &f.readers[1]
	testing.expect(t,f.services[1].changed && r.box.queues[.Pointer].losses == 1 &&
	                 !event_current(&r.box,route_sample(first.events[0])) && !reader_pending(r))
	route_report(t,&f,WHEEL_UP)
	// Now stall A with a pending Enter. A bounded expiry snapshot contains
	// the release, so repeating must not append another edit.
	s := &f.services[0]
	route_key(t,&f,42,0)
	route_key(t,&f,30,1)
	f.clock = s.due
	b := protocol.Key_Batch{generation=3}
	b.keys[0], b.keys[1] = {42,0},{30,0}
	m: abi.Message
	testing.expect(t,protocol.encode_keys(&m,&b,2) && input_reports(s,&m,true,f.clock))
	repeat_input(s,f.clock)
	testing.expect(t,s.due == 0 && s.reader.box.queues[.Keys].count == 1)
	route_key(t,&f,28,1)
	for _ in 0..<62 { reader_key(s,'z',false,f.clock) }
	reader_key(s,'z',true,f.clock)
	testing.expect(t,!s.lost && s.reader.box.queues[.Keys].suppressed == 1)
	reader_key(s,'x',false,f.clock)
	testing.expect(t,s.changed && !s.active && s.lost && next_shortcut(s) == .Input_Lost)
	testing.expect(t,observe_input(s).lost == 1 && !reader_pending(s.reader))
	other := route_read(t,&f,1)
	testing.expect(t,other.count == 1 && other.events[0].generation > first.events[0].generation &&
	                 other.events[0].mapping == 12 && other.events[0].kind == u16(Event_Kind.Wheel))
	route_key(t,&f,29,1)
	route_key(t,&f,27,1)
	testing.expect(t,next_shortcut(s) == .Toggle_Focus && s.reactivate)
	testing.expect(t,select_input(&f.group,1,4))
	input_key(s,{3,{28,1}},f.clock)
	route_key(t,&f,48,1)
	fresh := route_read(t,&f,0)
	testing.expect(t,fresh.count == 1 && fresh.events[0].code == 'b' && fresh.events[0].generation == 4)
}

@(test)
history_stale_grant_cannot_win_delayed_question :: proc(t: ^testing.T) {
	for after_collection in ([2]bool{false,true}) {
		f: Route_Trial
		route_start(t,&f)
		route_aim(t,&f,1626,468)
		route_accept(t,&f,WHEEL_UP,LEFT_PRESS)
		a: Point_Answer
		if after_collection { a = route_question(t,&f) }
		pause_target(&f.services[1])
		f.scene.windows.ids[1] = 0
		f.scene.layouts[1] = u64(bind_window(&f.scene.windows,1))
		if !after_collection { a = route_question(t,&f) }
		route_finish(t,&f,&a)
		route_report(t,&f,LEFT_RELEASE)
		testing.expect(t,f.stream.selection == 0 && f.services[0].active && f.group.selected == 0)
		for slot in 0..<2 { testing.expect(t,route_read(t,&f,slot).count == 0) }
		route_report(t,&f,WHEEL_UP)
		b := route_read(t,&f,1)
		testing.expect(t,b.count == 1 && b.events[0].mapping == 13)
	}
}

@(test)
history_moved_window_needs_a_fresh_action :: proc(t: ^testing.T) {
	for tied in ([2]bool{false,true}) {
		f: Route_Trial
		route_start(t,&f)
		route_aim(t,&f,700,505)
		route_accept(t,&f,WHEEL_UP,LEFT_PRESS,LEFT_RELEASE)
		// The right terminal slides under the same pixel before collection.
		// Neither the reader grant nor its visible window number changes.
		f.areas[0].visible = false
		f.areas[1].area.x = 630
		f.cursor.confirmed_at[1] = u64(f.clock)+u64(!tied)
		route_accept(t,&f,WHEEL_UP)
		a := route_question(t,&f)
		testing.expect(t,a.count == 4 && a.results[0].hit == {} && a.results[1].hit == {} &&
		                 a.results[2].slot == 2 && a.results[3].slot == 2)
		route_finish(t,&f,&a)
		testing.expect(t,f.services[0].active && f.stream.selection == 0 && f.stream.buttons == {})
		b := route_read(t,&f,1)
		testing.expect(t,b.count == 1 && b.events[0].time_ns == u64(f.clock) &&
		                 b.events[0].kind == u16(Event_Kind.Wheel))
		route_report(t,&f,LEFT_PRESS,LEFT_RELEASE)
		testing.expect(t,f.stream.selection == 12)
	}
}

// Delay just the scene answer, well within its deadline. The same sequence
// with an immediate answer is the control. Host schedules do not establish
// how often a particular interleaving occurs on the paired kit.
@(test)
history_older_selection_blocks_intervening_enter :: proc(t: ^testing.T) {
	for delayed in ([2]bool{false,true}) {
		f: Route_Trial
		route_start(t,&f)
		route_aim(t,&f,1020,505)
		route_accept(t,&f,LEFT_PRESS)
		answer := route_question(t,&f)
		if !delayed { route_finish(t,&f,&answer) }
		route_key(t,&f,28,1)
		before := route_read(t,&f,0)
		if delayed { route_finish(t,&f,&answer) }
		testing.expectf(t,before.count == 0,"delayed=%v old reader got %d events, first=%v",
		                delayed,before.count,before.events[0])
		testing.expect(t,f.stream.selection == 12 && !f.services[0].active)
		testing.expect(t,select_input(&f.group,2,4))
		route_report(t,&f,LEFT_RELEASE)
		for slot in 0..<2 { testing.expect(t,route_read(t,&f,slot).count == 0) }
	}
}

@(test)
history_older_wheel_precedes_keyboard_return_to_live :: proc(t: ^testing.T) {
	for delayed in ([2]bool{false,true}) {
		f: Route_Trial
		route_start(t,&f)
		route_aim(t,&f,300,505)
		route_key(t,&f,42,1)
		route_accept(t,&f,WHEEL_UP)
		wheel_time := u64(f.clock)
		answer := route_question(t,&f)
		if !delayed { route_finish(t,&f,&answer) }
		route_key(t,&f,109,1) // Shift+PageDown
		if delayed { route_finish(t,&f,&answer) }
		model: History_Model
		raw := [2]History_Step{
			history_step(&model,0,{kind=.Wheel,generation=1,mapping=11,code=8,point={0,1},time_ns=wheel_time,sequence=1}),
			history_step(&model,0,{kind=.Key_Down,generation=3,code=SCROLL_FORWARD,time_ns=u64(f.clock),sequence=2}),
		}
		c := History_Check{steps=raw[:]}
		doc := term.Text_Buffer{rows=8,row=7,history={enabled=true,count=40}}
		batch := route_read(t,&f,0)
		testing.expect(t,batch.count == 2 && route_read(t,&f,1).count == 0)
		for r in batch.events[:batch.count] {
			e := route_sample(r)
			step := int(e.point.y) if e.kind == .Wheel else -term.history_room(&doc)
			_ = term.scroll_rows(&doc,step)
			_ = history_check(&c,0,e,back=doc.history.back)
		}
		testing.expectf(t,history_done(c) == .OK && doc.history.back == model.back,
		                "delayed=%v rows expected=%d observed=%d events=%v",delayed,model.back,doc.history.back,batch.events[:batch.count])
	}
}

@(test)
history_unrelated_refresh_preserves_inactive_scroll :: proc(t: ^testing.T) {
	for delayed in ([2]bool{false,true}) {
		f: Route_Trial
		route_start(t,&f)
		route_aim(t,&f,1020,505)
		route_accept(t,&f,WHEEL_UP)
		a := route_question(t,&f)
		if !delayed { route_finish(t,&f,&a) }
		testing.expect(t,refresh_target(&f.services[0],4))
		if delayed { route_finish(t,&f,&a) }
		route_key(t,&f,30,1)
		text, scroll := route_read(t,&f,0),route_read(t,&f,1)
		testing.expect(t,text.count == 1 && text.events[0].code == 'a' && f.group.selected == 0)
		testing.expectf(t,scroll.count == 1 && scroll.events[0].mapping == 12 && scroll.events[0].y == 1,
		                "delayed=%v background wheels=%d",delayed,scroll.count)
	}
}

@(test)
history_scroll_grant_cannot_authorize_an_earlier_wheel :: proc(t: ^testing.T) {
	f: Route_Trial
	route_start(t,&f)
	f.readers[1].scroll = false
	route_aim(t,&f,1020,505)
	route_accept(t,&f,WHEEL_UP)
	a := route_question(t,&f)
	// The paired INPUT_STATUS opt-in arrives after the report.
	f.readers[1].scroll = true
	_ = route_request(&f.services[1],1)
	route_finish(t,&f,&a)
	old := route_read(t,&f,1)
	testing.expectf(t,old.count == 0,"wheel from before opt-in reached the new reader: %v",old.events[0])
	route_report(t,&f,WHEEL_UP)
	fresh := route_read(t,&f,1)
	testing.expect(t,fresh.count == 1 && fresh.events[0].time_ns == u64(f.clock))
	testing.expect(t,route_read(t,&f,0).count == 0)
}

@(test)
history_last_two_sequences_across_readers :: proc(t: ^testing.T) {
	f: Route_Trial
	route_start(t,&f)
	f.order.last = max(u64)-2
	route_aim(t,&f,1020,505)
	route_report(t,&f,WHEEL_UP)
	route_key(t,&f,28,1)
	s := &f.services[0]
	// A partially copied Enter must expire even if a stale generation is
	// injected first and the other recipient still has an earlier wheel.
	enter := route_read(t,&f,0)
	testing.expect(t,enter.count == 1 && enter.events[0].sequence == max(u64))
	input_key(s,{2,{30,1}},f.clock)
	testing.expect(t,!s.lost)
	route_key(t,&f,30,1)
	testing.expect(t,s.lost && s.changed && !event_current(&s.reader.box,route_sample(enter.events[0])))
	testing.expect_value(t,next_shortcut(s),.Input_Lost)
	wheel := route_read(t,&f,1)
	testing.expect(t,wheel.count == 1 && wheel.events[0].sequence == max(u64)-1)
	route_report(t,&f,WHEEL_UP)
	testing.expect(t,f.order.last == max(u64) && f.services[1].changed &&
	                 !event_current(&f.readers[1].box,route_sample(wheel.events[0])))
	for slot in 0..<2 { testing.expect(t,route_read(t,&f,slot).count == 0) }
}

@(test)
history_saturated_targeting_preserves_prefix_and_independent_work :: proc(t: ^testing.T) {
	f: Route_Trial
	route_start(t,&f,absolute=false)
	// Center (960,540) plus (-54,100) places the relative cursor on A.
	route_report(t,&f,{2,0,~u32(53)},{2,1,100})
	testing.expect(t,f.cursor.shown.pixel == {906,640})
	route_accept(t,&f,LEFT_PRESS)
	a := route_question(t,&f)
	for i in 1..<64 { route_accept(t,&f,{2,1,1}) }
	m := abi.Message{op=protocol.POINTER_READ,length=size_of(LEFT_RELEASE)}
	release := transmute([size_of(LEFT_RELEASE)]u8)LEFT_RELEASE
	copy(m.bytes[:],release[:])
	testing.expect(t,!accept_points(&f.stream,0,&m,f.clock,&f.group))
	testing.expect(t,f.stream.count == 64 && f.stream.issued == 1 && f.stream.samples[f.stream.head].change == LEFT_PRESS)
	// As in lose_points, retire pending questions before the late answer.
	for &s in f.services { cancel_reader_pointer(&s) }
	withdraw_points(&f.stream)
	notice(&f.stream,.Unavailable)
	testing.expect(t,!finish_points(&f.stream,&f.group,&a,f.clock+1))
	route_key(t,&f,30,1)
	key := route_read(t,&f,0)
	testing.expect(t,key.count == 1 && key.events[0].code == 'a' && !f.readers[0].box.held)
	testing.expect(t,route_read(t,&f,1).count == 0 && f.stream.selection == 0)
}

@(test)
history_recovery_rejects_stale_confirmation_batch :: proc(t: ^testing.T) {
	for stale in ([2]bool{false,true}) {
		f: Route_Trial
		route_start(t,&f)
		p := &f.stream
		r := &p.recovery
		notice(p,.Checking)
		testing.expect(t,confirm_state(p,.Pause,{protocol.POINT_BARRIER_VERSION,.Pause,1,1,1}))
		testing.expect(t,r.cue.state == .Release && !acknowledge_invitation(r,r.cue))
		route_accept(t,&f,LEFT_RELEASE)
		filter_recovery(p)
		testing.expect(t,r.cue.state == .Resume && acknowledge_invitation(r,r.cue))
		route_key(t,&f,87,1)
		finish_key_check(r)
		route_key(t,&f,87,0)
		testing.expect(t,r.armed && !r.confirmed && p.count == 0)
		b := protocol.Key_Batch{generation=2 if stale else 3}
		b.keys[0], b.keys[1], b.keys[2] = {87,1},{30,1},{87,0}
		m: abi.Message
		testing.expect(t,protocol.encode_keys(&m,&b,3))
		_ = input_reports(&f.services[0],&m,true,f.clock,r)
		keys := route_read(t,&f,0)
		testing.expect(t,keys.count == u32(!stale))
		if !stale { testing.expect(t,keys.events[0].code == 'a') }
		testing.expectf(t,r.confirmed == !stale,"key generation=%d active=3 confirmed=%v",b.generation,r.confirmed)
	}
}

@(test)
history_recovery_requires_f11_in_one_keyboard_interval :: proc(t: ^testing.T) {
	// Saving refreshes the editor's keyboard interval without replacing
	// its visible pointer invitation. Only a complete fresh gesture counts.
	for state in ([2]Pointer_Notice{.Resume,.Spare}) {
		for edges in 0..=2 {
			f: Route_Trial
			route_start(t,&f)
			s := &f.services[0]
			r := &f.stream.recovery
			notice(&f.stream,state)
			shown := r.cue
			testing.expect(t,acknowledge_invitation(r,shown))
			finish_key_check(r)
			route_key(t,&f,87,1)
			testing.expect(t,r.pressed && r.down && r.armed)
			if edges == 2 {
				route_key(t,&f,87,0)
				testing.expect(t,r.confirmed && !r.resuming)
			}
			// Zero is the uninterrupted control.
			if edges != 0 { testing.expect(t,refresh_target(s,s.generation+1)) }
			route_key(t,&f,30,1)
			route_key(t,&f,30,0)
			if edges != 2 { route_key(t,&f,87,0) }
			testing.expect(t,r.cue == shown && !r.down && !r.pressed)
			testing.expect(t,r.confirmed == (edges == 0) && r.armed == (edges != 0))
			if edges != 0 {
				route_key(t,&f,87,1)
				route_key(t,&f,87,0)
			}
			testing.expect(t,r.confirmed && !r.armed)
			keys := route_read(t,&f,0)
			testing.expect(t,keys.count == 1 && keys.events[0].code == 'a')
			testing.expect(t,route_read(t,&f,1).count == 0)
		}
	}
}

@(test)
history_busy_warning_preserves_unrelated_scroll :: proc(t: ^testing.T) {
	for pending in ([2]bool{false,true}) {
		f: Route_Trial
		route_start(t,&f)
		route_aim(t,&f,1020,505)
		s := &f.services[0]
		for _ in 0..<65 { reader_key(s,'x',false,f.clock) }
		testing.expect(t,s.lost && s.action == .Input_Lost)
		if !pending { testing.expect_value(t,next_shortcut(s),.Input_Lost) }
		route_report(t,&f,WHEEL_UP)
		if pending { testing.expect_value(t,next_shortcut(s),.Input_Lost) }
		b := route_read(t,&f,1)
		testing.expectf(t,b.count == 1 && b.events[0].mapping == 12 && b.events[0].y == 1,
		                "pending warning=%v background wheels=%d",pending,b.count)
		testing.expect(t,route_read(t,&f,0).count == 0 && s.lost && !s.active)
	}
}

@(test)
history_buffered_motion_keeps_first_crossing_and_release_coordinates :: proc(t: ^testing.T) {
	// One change per sample, collect six at a time. The reader is asleep
	// for the entire drag. Keep the thumb inside the same logical item.
	for relative in ([2]bool{false,true}) {
		f: Route_Trial
		route_start(t,&f,absolute= !relative)
		if relative {
			route_report(t,&f,{2,0,~u32(53)},{2,1,28})
		} else { route_aim(t,&f,906,568) }
		model := History_Model{back=20}
		raw: [242]History_Step
		y := 200
		for &s,i in raw {
			kind := Event_Kind.Absolute
			if i == 0 {
				kind = .Button_Down
				route_accept(t,&f,LEFT_PRESS)
			} else if i == len(raw)-1 {
				kind = .Button_Up
				route_accept(t,&f,LEFT_RELEASE)
			} else {
				step := 1 if (i-1)%120 < 60 else -1
				y += step
				if relative { route_accept(t,&f,{2,1,u32(step)}) }
				else { route_accept(t,&f,route_axis(1,y+368)) }
			}
			e := Input_Event{kind=kind,code=protocol.POINTER_LEFT,point={636,i64(y)},time_ns=u64(f.clock),
			                 generation=1,mapping=11,sequence=u64(i+1)}
			s = history_step(&model,0,e,true)
			if f.stream.count == 6 || i == len(raw)-1 {
				a := route_question(t,&f)
				route_finish(t,&f,&a)
			}
		}
		testing.expect(t,f.cursor.last.pixel == {906,568} && f.stream.buttons == {})
		testing.expect(t,f.readers[0].box.queues[.Pointer].combined > 0 && !f.services[0].lost)
		check_track(t,&f,0,raw[:],model,1)
	}
}

@(test)
history_scroll_regions_and_typing_with_independent_read_schedules :: proc(t: ^testing.T) {
	// Exact half-open edges, header, gap and desktop. Keep B stalled and
	// drain A after each operation, then reverse roles. A click is never
	// needed to read the other window's earlier output.
	for focus in 0..<2 {
		f: Route_Trial
		route_start(t,&f,focus)
		route_key(t,&f,42,1)
		raw: [2][48]History_Step
		count: [2]int
		model: [2]History_Model
		check: [2]History_Check
		seq: u64
		xs := [?]int{269,270,929,930,989,990,1649,1650}
		ys := [?]int{367,407,408,711,712}
		for y in ys {
			for x in xs {
				route_aim(t,&f,x,y)
				route_report(t,&f,WHEEL_UP)
				if y >= 408 && y < 712 && (x >= 270 && x < 930 || x >= 990 && x < 1650) {
					slot := 0 if x < 930 else 1
					seq += 1
					e := Input_Event{kind=.Wheel,code=8,point={0,1},time_ns=u64(f.clock),
					                 sequence=seq,generation=1,mapping=u64(11+slot)}
					raw[slot][count[slot]] = history_step(&model[slot],slot,e)
					count[slot] += 1
				}
				route_key(t,&f,30,1)
				seq += 1
				e := Input_Event{kind=.Key_Down,code='A',generation=3,sequence=seq,time_ns=u64(f.clock)}
				raw[focus][count[focus]] = history_step(&model[focus],focus,e)
				count[focus] += 1
				route_key(t,&f,30,0)
				check[focus].steps = raw[focus][:count[focus]]
				p := route_read(t,&f,focus)
				for r in p.events[:p.count] {
					testing.expect_value(t,history_check(&check[focus],focus,route_sample(r)),.OK)
				}
				testing.expect_value(t,history_done(check[focus]),.OK)
				testing.expect(t,f.group.selected == focus && f.services[focus].active && f.stream.selection == 0)
			}
		}
		other := 1-focus
		check[other].steps = raw[other][:count[other]]
		for {
			p := route_read(t,&f,other,1)
			if p.count == 0 { break }
			testing.expect_value(t,history_check(&check[other],other,route_sample(p.events[0])),.OK)
		}
		testing.expect_value(t,history_done(check[other]),.OK)
		testing.expect(t,seq == 48 && f.order.last == seq && !f.services[other].active)
	}
}
