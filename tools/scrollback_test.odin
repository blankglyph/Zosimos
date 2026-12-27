// Staged by test_input_dispatch.py with the paired grid and synchronous transport.
package compositor

import "core:fmt"
import "core:testing"
import "os:abi"
import "os:protocol"
import term "os:terminal"
import rt "transport"

Scroll_Action :: enum { Page_Up, Page_Down, Wheel_Up, Wheel_Down, Top, Bottom, Middle }

scroll_targets: ^Input_Group

// Use the normal slot lookup even for a wheel directed to the inactive reader.
scroll_call :: proc "contextless" (handle: int, op: u64, payload: string) -> int {
	service, method := input_method(scroll_targets,op)
	require(service == source)
	return call(handle,method,payload)
}

scroll_dispatch :: proc(t: ^testing.T, f: ^Route_Trial, s: ^Session, slot,focus: int, typing := false) {
	request, wait := rt.request, rt.wait_events
	rt.request, rt.wait_events = scroll_call,quiet_poll
	defer rt.request, rt.wait_events = request,wait
	source, scroll_targets, polls = &f.services[slot],&f.group,0
	defer source, scroll_targets = nil,nil
	before := s.sequence
	sync_input(s)
	receive_events(s)
	testing.expect(t,s.sequence > before && s.position == s.packet.count && !reader_pending(source.reader))
	testing.expect(t,s.active == (slot == focus) && f.group.selected == focus && f.services[focus].active &&
	                 !f.services[1-focus].active && f.stream.selection == 0 && source.action == .None)
	testing.expect(t,s.input.count == int(typing) && can_deliver(s) == typing)
}

scroll_step :: proc(t: ^testing.T, f: ^Route_Trial, s: ^Session, action: Scroll_Action, back: int, slot := 0) {
	focus := f.group.selected
	before := s.doc.revision
	change := s.doc.history.back != back
	rt.ready[SCREEN_READ] = false
	switch action {
	case .Page_Up,.Page_Down:
		code: u16 = 104 if action == .Page_Up else 109
		route_key(t,f,42,1)
		route_key(t,f,code,1)
		route_key(t,f,code,0)
		route_key(t,f,42,0)
	case .Wheel_Up,.Wheel_Down:
		route_aim(t,f,300+720*slot,505)
		down := protocol.Pointer_Change{2,protocol.POINTER_WHEEL,max(u32)}
		route_report(t,f,WHEEL_UP if action == .Wheel_Up else down)
	case .Top,.Bottom,.Middle:
		y := 572 if action == .Middle else (476 if action == .Top else 668)
		route_aim(t,f,906,y)
		route_report(t,f,LEFT_PRESS,LEFT_RELEASE)
	}
	scroll_dispatch(t,f,s,slot,focus)
	testing.expectf(t,s.doc.history.back == back && s.doc.revision == before+u64(change) &&
	                rt.ready[SCREEN_READ] == change,"%v expected back=%d, got %d",action,back,s.doc.history.back)
	testing.expect(t,!reader_pending(&f.readers[1-slot]) && !unsettled_typing(&f.readers[slot]))
}

scroll_write :: proc(t: ^testing.T, s: ^Session, text: string) {
	m := abi.Message{op=protocol.WRITE,length=u64(len(text))}
	copy(m.bytes[:],transmute([]u8)text)
	rc, changed := term.session_request(&s.doc,&s.input,&m)
	testing.expect(t,rc == len(text) && changed)
}

scroll_edit :: proc(t: ^testing.T, s: ^Session, draft: string, cursor: int) {
	m: abi.Message
	testing.expect(t,protocol.encode_line(&m,transmute([]u8)draft,cursor))
	rc, changed := term.session_request(&s.doc,&s.input,&m)
	testing.expect(t,rc == 0 && changed)
}

scroll_start :: proc(t: ^testing.T, s: ^Session, rows: int, slot := 0) {
	s^ = {keys=1,status=2,route=protocol.input_route(slot)}
	s.job.stack.count, s.job.stack.jobs[0].phase = 1,.Reading
	s.doc.columns, s.doc.rows = term.dimensions({protocol.WINDOW_WIDTH,protocol.WINDOW_HEIGHT})
	testing.expect(t,s.doc.columns == 44 && s.doc.rows == 8)
	s.doc.revision, s.doc.history.enabled = 1,true
	buf: [256]u8
	for i in 0..<rows { fmt.bprintf(buf[4*i:],"r%02d\n",i) }
	if rows > 0 { scroll_write(t,s,string(buf[:4*rows])) }
}

// Check the receiver's rows, wraps and caret against the original ASCII text.
// first is the expected ID at the top, top is the live line's zero-based row.
scroll_view :: proc(t: ^testing.T, s: ^Session, count,back,first,top: int, line: string, x,y: int, clipped := false) {
	m: abi.Message
	pending: term.Screen_Transfer
	view := term.Text_Buffer{columns=44,rows=8}
	term.screen_request(&m,SCREEN_READ,&pending)
	ok, began := term.screen_reply(&s.frozen,&s.doc,&m)
	valid, done := term.accept_screen(&pending,&view,&m)
	if !testing.expect(t,ok && began && valid && done && view.revision == s.doc.revision) { return }
	testing.expect(t,view.track == term.Scroll_Position{u8(count),u8(back)} && view.history == {})
	cx, cy, fits := term.line_position(view.lines[:],view.column,view.row,view.cursor_back)
	testing.expectf(t,fits && cx == x && cy == y,"caret (%d,%d), want (%d,%d)",cx,cy,x,y)
	last := top+max(0,len(line)-1)/44
	testing.expect(t,view.row == last && view.column == len(line)-44*(last-top))
	for &row,i in view.lines[:8] {
		buf: [8]u8
		want := ""
		switch {
		case i >= top && i <= last:
			at := (i-top)*44
			want = line[at:min(at+44,len(line))]
		case i == top-1 && back > 0:
			want = "-- oldest kept / live below --" if clipped else "-- earlier output / live below --"
		case i < top:
			want = fmt.bprintf(buf[:],"r%02d",first+i)
		}
		testing.expectf(t,term.row_text(&row) == want && row.continued == (i > top && i <= last),
		                "back=%d row=%d got '%s' want '%s'",back,i,term.row_text(&row),want)
	}
}

SCROLL_PROMPT :: "zosimos> "
SCROLL_DRAFT :: "echo 12345678901234567890123456789012345678901234567890123456789012345678901234567890"

scroll_wrapped :: proc(t: ^testing.T, s: ^Session, back: int) {
	testing.expect(t,s.doc.edit_length == len(SCROLL_DRAFT))
	scroll_view(t,s,13,back,13-back,5,SCROLL_PROMPT+SCROLL_DRAFT,4,6)
}

@(test)
scroll_wrapped_draft :: proc(t: ^testing.T) {
	f: Route_Trial
	route_start(t,&f)
	s: Session
	scroll_start(t,&s,18)
	scroll_write(t,&s,SCROLL_PROMPT)
	scroll_edit(t,&s,SCROLL_DRAFT,39)
	scroll_wrapped(t,&s,0)

	// Four rows per page. Both directions include a partial page at the limit.
	for back,i in ([?]int{4,8,12,13,13,9,5,1,0,0}) {
		scroll_step(t,&f,&s,.Page_Up if i < 5 else .Page_Down,back)
		scroll_wrapped(t,&s,back)
	}
	for i in 1..=13 {
		scroll_step(t,&f,&s,.Wheel_Up,i)
		scroll_wrapped(t,&s,i)
	}
	for i in 1..=13 {
		scroll_step(t,&f,&s,.Wheel_Down,13-i)
		scroll_wrapped(t,&s,13-i)
	}
	for back,i in ([?]int{1,13,12,0}) {
		scroll_step(t,&f,&s,.Top if i < 2 else .Bottom,back)
		scroll_wrapped(t,&s,back)
	}
	// The middle of a 13-row range rounds to seven rows back. Return by key.
	scroll_step(t,&f,&s,.Middle,7)
	scroll_wrapped(t,&s,7)
	for back in ([2]int{3,0}) {
		scroll_step(t,&f,&s,.Page_Down,back)
		scroll_wrapped(t,&s,back)
	}
}

// Read one typed 'a', acknowledge it and use the same line edit as the shell.
scroll_type :: proc(t: ^testing.T, f: ^Route_Trial, s: ^Session, draft: string, at: int) {
	route_key(t,f,30,1)
	route_key(t,f,30,0)
	scroll_dispatch(t,f,s,0,0,true)
	m := abi.Message{op=protocol.READ,length=1}
	rc, _ := term.session_request(&s.doc,&s.input,&m)
	testing.expect(t,rc == 0 && m.length == 1 && m.bytes[0] == 'a' && s.input.count == 0)
	ack := Reader_Receipt{READER_VERSION,0,s.generation,s.receipt}
	data := transmute([size_of(ack)]u8)ack
	answer: abi.Message
	copy(answer.bytes[:],data[:])
	testing.expect(t,reader_reply(&f.services[0],&answer,size_of(ack)) == 0 && !unsettled_typing(&f.readers[0]))
	s.receipt = 0
	buf: [protocol.LINE_MAX]u8
	n, cursor := copy(buf[:],transmute([]u8)draft),at
	testing.expect(t,protocol.edit_key(buf[:],&n,&cursor,m.bytes[0]) == 0)
	scroll_edit(t,s,string(buf[:n]),cursor)
}

@(test)
scroll_full_draft :: proc(t: ^testing.T) {
	f: Route_Trial
	route_start(t,&f)
	s: Session
	scroll_start(t,&s,18)
	scroll_write(t,&s,SCROLL_PROMPT)
	line: [265]u8
	copy(line[:],transmute([]u8)string(SCROLL_PROMPT))
	for &c,i in line[9:] { c = '0'+u8(i%10) }
	draft := string(line[9:264])
	scroll_edit(t,&s,draft,255)
	scroll_step(t,&f,&s,.Page_Up,1)
	scroll_view(t,&s,16,1,15,2,string(line[:264]),44,7)

	// One more character needs a seventh row. The separator would leave no history.
	scroll_type(t,&f,&s,draft,255)
	line[264] = 'a'
	scroll_view(t,&s,0,0,17,1,string(line[:]),1,7)
	for action in Scroll_Action {
		scroll_step(t,&f,&s,action,0)
		scroll_view(t,&s,0,0,17,1,string(line[:]),1,7)
		testing.expect(t,s.doc.edit_length == 256 && s.doc.history.count == 17)
	}

	// Backspace leaves an empty row at the bottom. Only the reviewed
	// snapshot borrows it. The writer, prompt and ring stay in place.
	scroll_edit(t,&s,draft,255)
	scroll_view(t,&s,17,0,17,1,string(line[:264]),44,6)
	for action in ([3]Scroll_Action{.Page_Up,.Wheel_Up,.Top}) {
		scroll_step(t,&f,&s,action,1)
		scroll_view(t,&s,17,1,16,2,string(line[:264]),44,7)
		testing.expect(t,s.doc.row == 6 && s.doc.edit_length == 255 && term.row_text(&s.doc.lines[0]) == "r17")
		scroll_step(t,&f,&s,.Page_Down,0)
		scroll_view(t,&s,17,0,17,1,string(line[:264]),44,6)
	}
	scroll_edit(t,&s,draft,0)
	scroll_step(t,&f,&s,.Page_Up,1)
	scroll_view(t,&s,17,1,16,2,string(line[:264]),9,2)
	scroll_edit(t,&s,string(line[9:]),0)
	scroll_view(t,&s,0,0,17,1,string(line[:]),9,1)
	scroll_edit(t,&s,"",0)
	scroll_view(t,&s,17,0,17,1,SCROLL_PROMPT,9,1)
	scroll_step(t,&f,&s,.Wheel_Up,1)
	scroll_view(t,&s,17,1,16,3,SCROLL_PROMPT,9,3)
	scroll_step(t,&f,&s,.Page_Up,7)
	scroll_view(t,&s,17,7,10,7,SCROLL_PROMPT,9,7)
	scroll_step(t,&f,&s,.Page_Down,1)
	scroll_step(t,&f,&s,.Page_Down,0)
	scroll_view(t,&s,17,0,17,1,SCROLL_PROMPT,9,1)
}

@(test)
scroll_new_output :: proc(t: ^testing.T) {
	f: Route_Trial
	route_start(t,&f)
	s: Session
	scroll_start(t,&s,61)
	scroll_step(t,&f,&s,.Page_Up,6)
	scroll_view(t,&s,54,6,48,7,"",0,7)
	scroll_write(t,&s,"r61\n")
	scroll_view(t,&s,55,7,48,7,"",0,7)
	for back in ([?]int{13,19,25,31,37,43,49,55}) {
		scroll_step(t,&f,&s,.Page_Up,back)
		scroll_view(t,&s,55,back,55-back,7,"",0,7)
	}
	scroll_write(t,&s,"r62\n")
	scroll_view(t,&s,56,56,0,7,"",0,7)
	scroll_write(t,&s,"r63\n")
	scroll_view(t,&s,56,56,1,7,"",0,7,true)
	scroll_step(t,&f,&s,.Page_Up,56)
	scroll_view(t,&s,56,56,1,7,"",0,7,true)
	for back in ([?]int{50,44,38,32,26,20,14,8,2,0}) {
		scroll_step(t,&f,&s,.Page_Down,back)
		scroll_view(t,&s,56,back,57-back,7,"",0,7)
	}
}

// The fixture supplies the completed desktop selection after Ctrl+].
scroll_switch :: proc(t: ^testing.T, f: ^Route_Trial, target: int) {
	old := &f.services[f.group.selected]
	route_key(t,f,29,1)
	route_key(t,f,27,1)
	route_key(t,f,27,0)
	route_key(t,f,29,0)
	testing.expect(t,next_shortcut(old) == .Toggle_Focus && !old.active)
	testing.expect(t,select_input(&f.group,target+1,old.generation+1))
	testing.expect(t,f.group.selected == target && f.services[target].active)
}

@(test)
scroll_while_editing_sibling :: proc(t: ^testing.T) {
	for keys in ([2]bool{false,true}) {
		f: Route_Trial
		route_start(t,&f)
		left,right: Session
		scroll_start(t,&left,7)
		scroll_write(t,&left,SCROLL_PROMPT)
		scroll_edit(t,&left,"echo ct",6)
		scroll_start(t,&right,18,1)
		scroll_write(t,&right,SCROLL_PROMPT)
		scroll_edit(t,&right,SCROLL_DRAFT,39)
		before := left.doc.revision
		// Both paths reveal r12. Only keyboard navigation needs a focus change.
		back := 4 if keys else 1
		if keys { scroll_switch(t,&f,1) }
		scroll_step(t,&f,&right,.Page_Up if keys else .Wheel_Up,back,1)
		scroll_wrapped(t,&right,back)
		if keys { scroll_switch(t,&f,0) }
		testing.expect(t,left.doc.revision == before)
		scroll_view(t,&left,0,0,0,7,"zosimos> echo ct",15,7)
		held := right.doc.revision
		scroll_type(t,&f,&left,"echo ct",6)
		testing.expect(t,right.doc.revision == held)
		scroll_wrapped(t,&right,back)
		scroll_view(t,&left,0,0,0,7,"zosimos> echo cat",16,7)
		if keys { scroll_switch(t,&f,1) }
		scroll_step(t,&f,&right,.Page_Down if keys else .Wheel_Down,0,1)
		if keys { scroll_switch(t,&f,0) }
		scroll_wrapped(t,&right,0)
		scroll_view(t,&left,0,0,0,7,"zosimos> echo cat",16,7)
	}
}
