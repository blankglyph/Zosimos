// One resolver for three owners, driven through real composition. The
// input queue, its question, the scene decision and the press rules are the
// production ones. Device reports, clock readings, grants and the step that
// consumes an answer are simulated.
package client_repaint

import "core:testing"
import "os:abi"
import "os:protocol"
import ui "../../user/compositor"
import client "../../examples/field"

Input :: struct {
	stream: ui.Point_Stream,
	services: [2]ui.Input_Service, // the live service knows two terminals
	group: ui.Input_Group,
}

open_input :: proc(t: ^testing.T, in_: ^Input) {
	in_.group = {targets=in_.services[:],desktop=1,scene=1}
	m := abi.Message{op=protocol.POINTER_READ}
	testing.expect(t,ui.accept_points(&in_.stream,0,&m,1,&in_.group))
}

report :: proc(t: ^testing.T, in_: ^Input, now: u64, changes: ..protocol.Pointer_Change) {
	m := abi.Message{op=protocol.POINTER_READ,length=u64(len(changes)*size_of(protocol.Pointer_Change))}
	copy(m.bytes[:],(cast([^]u8)raw_data(changes))[:m.length])
	testing.expect(t,ui.accept_points(&in_.stream,0,&m,int(now),&in_.group))
}

// Stand in for finish_points, whose table has two terminals. Consume one
// exact answer before its deadline. Anything else leaves the queue alone.
consume :: proc(p: ^ui.Point_Stream, a: ^Reply, now: u64) -> bool {
	if p.deadline == 0 || int(now) >= p.deadline || a.version != ui.POINT_VERSION ||
	   a.ticket != p.ticket || a.count != u32(p.issued) { return false }
	p.head,p.count = (p.head+p.issued)%len(p.samples),p.count-p.issued
	p.issued,p.deadline = 0,0
	return true
}

turn :: proc(t: ^testing.T, d: ^Desk, in_: ^Input, loc := #caller_location) -> (Reply, [ui.POINT_TURN]Target) {
	q: ui.Point_Question
	a: Reply
	hits: [ui.POINT_TURN]Target
	before := d.resolved
	testing.expect(t,ui.ask_scene(&in_.stream,&in_.group,int(d.clock),&q) && resolve(d,&q,&a),loc=loc)
	testing.expect(t,d.resolved == before+1 && a.ticket == q.ticket && a.count == q.count,loc=loc)
	testing.expect(t,consume(&in_.stream,&a,d.clock) && !consume(&in_.stream,&a,d.clock),loc=loc)
	for i in 0..<a.count { hits[i] = receive(d,a.results[i],&a) }
	return a,hits
}

move_to :: proc(t: ^testing.T, d: ^Desk, in_: ^Input, x,y: u32) {
	at := d.cursor.last.pixel
	report(t,in_,tick(d),{2,0,u32(i32(x)-i32(at[0]))},{2,1,u32(i32(y)-i32(at[1]))})
	turn(t,d,in_)
	show_cursor(d)
	testing.expect(t,d.cursor.shown.pixel == {x,y})
}

WHEEL :: protocol.Pointer_Change{2,protocol.POINTER_WHEEL,1}
DOWN :: protocol.Pointer_Change{1,protocol.POINTER_LEFT,1}
UP :: protocol.Pointer_Change{1,protocol.POINTER_LEFT,0}

// The queue fills while the cancelled wide picture is on screen. It is
// answered after the correction. The order, one cursor and every owner's
// place in the same answer decide each report.
@(test)
one_answer_settles_a_batch_across_the_correction :: proc(t: ^testing.T) {
	for stable in ([2]bool{true,false}) {
		s := new(Story)
		in_ := new(Input)
		defer { end_story(s); free(s); free(in_) }
		start_story(t,s,RECEIPT)
		cancel_resize(t,s)
		d := &s.desk
		open_input(t,in_)
		report(t,in_,tick(d),{2,0,1}); turn(t,d,in_) // place the cursor
		testing.expect(t,settle(d,s.late,.Shown))
		x,y: u32 = 1600,500
		if !stable { x,y = 1300,420 }
		move_to(t,d,in_,x,y)
		retry,ok := redraw(d)
		testing.expect(t,ok)
		left := u32(1<<32-300)
		report(t,in_,tick(d),WHEEL,{2,0,left},WHEEL,{2,0,300},DOWN,{2,1,7})
		testing.expect(t,settle(d,retry,.Shown))
		show_cursor(d)
		reply,hits := turn(t,d,in_)
		// Wheel and press count only at the pixel where the cursor was
		// visible. Motion in between still moves it, exactly once.
		here := Target{.Right,{x-1100,y-300},22,false}
		action := here if stable else Target{}
		away := Target{.Right,{200,200},22,false} if stable else Target{.App,{600,270},1,false}
		want := [ui.POINT_TURN]Target{action,away,{},here,action,{.Right,{x-1100,y-293},22,false}}
		testing.expectf(t,hits == want,"stable %v: got %v, expected %v",stable,hits,want)
		testing.expect(t,d.cursor.last == {protocol.CURSOR_TEXT,{x,y+7}})
		testing.expect(t,reply.windows == {11,12,90} && reply.mappings == {21,22,1})
		testing.expect(t,reply.origins == {{700,560},{1100,300},{400,150}} && reply.sizes == {{660,344},{660,344},{816,560}})
		// The release belongs to the same queue. The next press is fresh.
		show_cursor(d)
		report(t,in_,tick(d),UP,DOWN,UP)
		_,hits = turn(t,d,in_)
		testing.expect(t,hits[1] == Target{.Right,{x-1100,y-293},22,false})
		testing.expect(t,draft(&s.docs[1]) == "right draft")
	}
}

// Every owner answers in one reply, in the order of one relative path. A
// second pass over the same reports would move the pointer again.
@(test)
one_path_crosses_every_owner_once :: proc(t: ^testing.T) {
	s := new(Story)
	in_ := new(Input)
	defer { end_story(s); free(s); free(in_) }
	start_story(t,s,RECEIPT)
	d := &s.desk
	open_input(t,in_)
	report(t,in_,tick(d),{2,0,1}); turn(t,d,in_)
	move_to(t,d,in_,1600,500)
	back,up := u32(1<<32-1000),u32(1<<32-640)
	before := d.resolved
	report(t,in_,tick(d),WHEEL,{2,0,back},WHEEL,{2,1,300},{2,0,200},{2,1,up})
	_,hits := turn(t,d,in_)
	// The second wheel report finds the application before the cursor has
	// been seen there, so nobody receives it.
	want := [ui.POINT_TURN]Target{{.Right,{500,200},22,false},{.App,{200,350},1,false},{},{},{.Left,{100,240},21,false},{.App,{400,10},0,true}}
	testing.expectf(t,hits == want,"got %v, expected %v",hits,want)
	testing.expect(t,d.cursor.last == {protocol.CURSOR_ARROW,{800,160}} && d.resolved == before+1)

	// A report that waited too long is never asked. The interval after it
	// starts without a cursor and keeps the record of what moved.
	kept := d.cursor
	report(t,in_,tick(d),DOWN)
	d.clock += ui.POINT_LIMIT_NS
	q: ui.Point_Question
	testing.expect(t,!ui.ask_scene(&in_.stream,&in_.group,int(d.clock),&q))
	ui.withdraw_points(&in_.stream)
	reply,_ := turn(t,d,in_)
	testing.expect(t,reply.count == 0 && d.cursor.last.shape == protocol.CURSOR_HIDE && !d.cursor.known[0])
	testing.expect(t,d.cursor.confirmed_at == kept.confirmed_at && d.cursor.vacated == kept.vacated && d.cursor.earlier == kept.earlier)
	report(t,in_,tick(d),DOWN)
	_,hits = turn(t,d,in_)
	testing.expect(t,hits == {})
}

pixel_at :: proc(d: ^Desk, x,y: int) -> RGB { return d.pair.front[y*1920+x] }

// The left terminal comes forward over the application.
@(test)
raised_terminal_takes_only_fresh_presses :: proc(t: ^testing.T) {
	s := new(Story)
	defer { end_story(s); free(s) }
	start_story(t,s,RECEIPT)
	d := &s.desk
	app,left := s.old.body[(650-190)*800+(800-408)],s.old.left[(650-560)*660+(800-700)]
	testing.expect(t,pixel_at(d,800,650) == app && press(d,800,650,tick(d)) == {.App,{400,500},1,false})
	ui.raise_window(&d.members.order,0)
	refused,ok := redraw(d)
	testing.expect(t,ok && press(d,800,650,tick(d)) == {})
	testing.expect(t,press(d,600,400,tick(d)).owner == .App && press(d,900,850,tick(d)).owner == .Left && press(d,1600,500,tick(d)).owner == .Right)
	testing.expect(t,settle(d,refused,.Refused) && press(d,800,650,tick(d)).owner == .App)
	raised: type_of(refused)
	raised,ok = redraw(d)
	aimed := tick(d)
	testing.expect(t,ok && settle(d,raised,.Shown) && pixel_at(d,800,650) == left && left != app)
	testing.expect(t,press(d,800,650,aimed) == {} && press(d,800,650,tick(d)) == {.Left,{100,90},21,false})
	testing.expect(t,press(d,600,400,aimed) == {.App,{200,250},1,false} && press(d,1600,500,aimed) == {.Right,{500,200},22,false})
	// The application now changes behind it. Its own exposed area needs a
	// fresh press. The terminal in front never left the screen.
	aimed = tick(d)
	testing.expect(t,close_client(d))
	raised,ok = redraw(d)
	testing.expect(t,ok && settle(d,raised,.Shown))
	testing.expect(t,press(d,800,650,aimed) == {.Left,{100,90},21,false} && press(d,1150,420,aimed) == {})
	testing.expect(t,press(d,1150,420,tick(d)) == {.Right,{50,120},22,false})
	balance(t,s,1)
}

// A closes and B appears elsewhere before one old press is answered. Two
// switches have passed. The press must not reach what A was covering, nor
// B, and a press beside both of them still counts.
@(test)
quick_replacement_keeps_an_old_press_from_everyone :: proc(t: ^testing.T) {
	s := new(Story)
	defer { end_story(s); free(s) }
	start_story(t,s,RECEIPT)
	d := &s.desk
	aimed := tick(d)
	testing.expect(t,close_client(d))
	ticket,ok := redraw(d)
	testing.expect(t,ok && settle(d,ticket,.Shown))
	between := tick(d)
	d.x,d.y = 0,0
	testing.expect(t,open_client(d,SECOND))
	s.pad = {}
	testing.expect(t,client.start(&s.pad) == .OK)
	image := client_paint(t,s,protocol.CLIENT_INITIAL)
	client_submit(t,s)
	ticket,ok = submit(d,d.turn.wanted,1,image,s.bytes,s.frame)
	testing.expect(t,ok && settle(d,ticket,.Shown))
	collect(t,s)
	testing.expect(t,press(d,1150,420,aimed) == {} && press(d,600,400,aimed) == {} && press(d,200,300,aimed) == {})
	testing.expect(t,press(d,1600,500,aimed) == {.Right,{500,200},22,false} && press(d,900,850,aimed) == {.Left,{200,290},21,false})
	// A had gone by now. Only B's own place is new.
	testing.expect(t,press(d,1150,420,between) == {.Right,{50,120},22,false} && press(d,600,400,between) == {})
	testing.expect(t,press(d,600,400,tick(d)) == {.App,{600,400},1,false})
	balance(t,s,2)
}

// Selecting a window and pressing inside it are separate gestures. A hit
// carries no permission. The route here is invented, and v0.2.0 grants an
// application none until its launcher does.
@(test)
a_hit_selects_or_delivers_and_grants_nothing :: proc(t: ^testing.T) {
	s := new(Story)
	defer { end_story(s); free(s) }
	start_story(t,s,RECEIPT)
	d := &s.desk
	hit :: proc(d: ^Desk, x,y: u32, time: u64) -> ui.Pointer_Hit {
		got := press(d,x,y,time)
		ids := [Owner]ui.Window_Id{.None=0,.Left=11,.Right=12,.App=d.members.records[APP].id}
		return {ids[got.owner],got.local,got.frame,got.mapping}
	}
	app,terminal := ui.Pointer_Route{90,5},ui.Pointer_Route{12,3}
	b: ui.Primary_Button
	Case :: struct { x,y: u32, focused: ui.Window_Id, route: ui.Pointer_Route, want: ui.Press_Action }
	for c in ([?]Case{
		{600,400,90,app,.Deliver},
		{600,400,90,{},.Ignore},       // focused but never authorized
		{600,400,90,terminal,.Ignore}, // another window's route
		{600,400,12,terminal,.Select},
		{600,189,90,app,.Frame},       // last header row
		{600,190,90,app,.Deliver},
		{1180,170,90,app,.Frame},      // close control
		{407,400,90,app,.Frame},
		{1600,500,90,app,.Select},
		{200,900,90,app,.Ignore},      // desktop
	}) {
		got := ui.primary_press(&b,hit(d,c.x,c.y,tick(d)),c.focused,c.route)
		testing.expectf(t,got == c.want,"%v gave %v",c,got)
		testing.expect(t,ui.primary_press(&b,hit(d,c.x,c.y,tick(d)),c.focused,c.route) == .Ignore)
		testing.expect(t,ui.primary_release(&b,c.route) == (c.want == .Deliver) && !ui.primary_release(&b,c.route))
	}
	// The window closes while the button is down.
	testing.expect(t,ui.primary_press(&b,hit(d,600,400,tick(d)),90,app) == .Deliver)
	old := tick(d)
	testing.expect(t,close_client(d) && open_client(d,SECOND))
	testing.expect(t,!ui.primary_release(&b,{91,6}))
	testing.expect(t,ui.primary_press(&b,hit(d,600,400,old),91,{91,6}) == .Ignore)
}
