// Staged by test_input_reverse.py alongside the paired routing fixtures.
// Script only availability, IPC results and the two foreground line sinks.
package compositor

import "base:intrinsics"
import "core:os"
import "core:fmt"
import "core:testing"
import "os:abi"
import "os:protocol"
import term "os:terminal"
import d "user:display"
import rt "transport"

#assert(abi.OFFLINE_KIT)
points: Point_Stream
require :: proc "contextless" (ok: bool) { if !ok { intrinsics.trap() } }

complete :: proc(t: ^testing.T, name: string) {
	dir :: #config(REVERSE_DIR, "")
	#assert(dir != "")
	testing.expect(t,os.write_entire_file(fmt.tprintf("%s/%s",dir,name),[]u8{1}) == nil)
}

// Script the parked keyboard at read_keys, including the drains before
// accepting input, after an interruption and after a completed gesture.
COUNT :: protocol.KEY_RING
Ring :: struct { drains: int, no_retry, match_during_retry: bool }
key_room :: proc "contextless" (_: ^Ring) -> bool { intrinsics.trap() }
read_keys :: proc "contextless" (ring: ^Ring, dst: []protocol.Key) -> int {
	if len(dst) == 0 { ring.drains += 1; return 0 }
	switch rt.state.turn {
	case 0:
		// Cleanup of F12 and Shift from the stopped interval, blind
		// Enter, then the start of a deliberate F12.
		return copy(dst,[]protocol.Key{{88,0},{42,0},{28,1},{28,0},{88,1}})
	case 1: return copy(dst,[]protocol.Key{{88,0}})
	case 2:
		if ring.match_during_retry { rt.state.available = true }
		return copy(dst,[]protocol.Key{{87,1},{87,0},{88,2},{88,0}})
	case 3: return copy(dst,[]protocol.Key{{88,2 if ring.no_retry else 1}})
	case 4: return copy(dst,[]protocol.Key{{88,0},{28,1},{28,0}})
	case: return -1
	}
}

// Check the actual in-memory emergency banner against the documented
// strings. No screen capture, fonts from the host or guest execution.
banner :: proc(t: ^testing.T, gate: ^d.Display_Gate, action: protocol.Recovery_Action, detail: string) {
	testing.expect(t,d.advance_display(gate,{protocol.RECOVERY_VERSION,action,.Standby}))
	screen := d.Scanout{layout={width=800,height=400,stride=800,format=abi.RGBX},pixels=make([]u32,800*400)}
	defer delete(screen.pixels)
	testing.expect(t,d.stopped_notice(&screen,u8(protocol.Stopped.Standby),action))
	font := transmute([]u8)term.FONT
	w :: term.CELL_W
	h :: term.CELL_H
	for line,i in ([3]string{"Keyboard driver stopped",detail,"Resetting the VM can lose unsaved changes."}) {
		left := (800-len(line)*w)/2
		top := (400-h)/2+(i-1)*48
		for c,j in transmute([]u8)line {
			offset := int(c-' ')*w*h
			for a,k in font[offset:offset+w*h] {
				p := screen.pixels[(top+k/w)*800+left+w*j+k%w]
				for base,channel in ([3]int{14,21,32}) {
					if !testing.expect(t,u8(p>>uint(8*channel)) == u8(base+(234-base)*int(a)/255)) { return }
				}
			}
		}
	}
}

Line :: struct {
	text: [32]u8,
	size, cursor, submitted: int,
	command: [32]u8,
	length: int,
}
Journey :: struct {
	f: Route_Trial,
	lines: [2]Line,
	keys, pointer: Device_Input,
	spare: int,
}

// Consume only bytes that actually crossed the selected reader interface.
// The fixture counts command submissions. It never executes a command.
drain :: proc(t: ^testing.T, x: ^Journey, slot: int, expected: string) {
	packet := route_read(t,&x.f,slot)
	if !testing.expect(t,int(packet.count) == len(expected)) { return }
	line := &x.lines[slot]
	for e,i in packet.events[:packet.count] {
		testing.expect(t,e.kind == u16(Event_Kind.Key_Down) && e.code == u16(expected[i]))
		if e.code == 13 {
			line.submitted += 1
			line.length = copy(line.command[:],line.text[:line.size])
			line.size,line.cursor = 0,0
		} else {
			testing.expect(t,protocol.edit_key(line.text[:],&line.size,&line.cursor,u8(e.code)) == 0)
		}
	}
	if packet.count != 0 {
		last := packet.events[packet.count-1]
		a := Reader_Receipt{READER_VERSION,0,last.generation,last.sequence}
		m: abi.Message
		bytes := transmute([size_of(a)]u8)a
		copy(m.bytes[:],bytes[:])
		testing.expect(t,reader_reply(&x.f.services[slot],&m,size_of(a)) == 0)
	}
	for i in 0..<2 { testing.expect(t,route_read(t,&x.f,i).count == 0) }
}

drafts :: proc(t: ^testing.T, x: ^Journey, left,right: string) {
	for want,i in ([2]string{left,right}) {
		s := &x.lines[i]
		testing.expect(t,string(s.text[:s.size]) == want && s.cursor == s.size && s.submitted == 0)
	}
}

activate :: proc(t: ^testing.T, f: ^Route_Trial, target: int, generation: u64) {
	route_key(t,f,29,1)
	route_key(t,f,27,1)
	route_key(t,f,27,0)
	route_key(t,f,29,0)
	testing.expect(t,next_shortcut(&f.services[f.group.selected]) == .Toggle_Focus)
	// The fixture supplies the scene's completed activation.
	testing.expect(t,select_input(&f.group,target,generation))
	testing.expect(t,f.group.selected == target-1 && f.services[target-1].active)
}

keyboard_first :: proc(t: ^testing.T, x: ^Journey, signal: int, match_during_retry := false) {
	route_start(t,&x.f)
	for initial,i in ([2]string{"echo lef","echo righ"}) {
		line := &x.lines[i]
		line.size = copy(line.text[:],transmute([]u8)initial)
		line.cursor = line.size
	}
	route_key(t,&x.f,20,1)
	route_key(t,&x.f,20,0)
	drain(t,x,0,"t")
	activate(t,&x.f,2,4)
	route_key(t,&x.f,20,1)
	route_key(t,&x.f,20,0)
	drain(t,x,1,"t")
	drafts(t,x,"echo left","echo right")
	route_key(t,&x.f,42,1)
	route_key(t,&x.f,88,1)
	testing.expect(t,x.f.services[1].keys.held[42])
	// Simulate keyboard loss with modifier and text state at risk.
	rt.state = {signal=signal}
	gate: d.Display_Gate
	banner(t,&gate,.Freeze,"Checking the standby keyboard...")
	testing.expect(t,!d.advance_display(&gate,{protocol.RECOVERY_VERSION,.Resume,.Standby}))
	banner(t,&gate,.Offer,"Press and release F12 to use the spare keyboard.")
	ring := Ring{match_during_retry=match_during_retry}
	testing.expect(t,await_retry(&ring,16))
	leave := signal&3 == protocol.HOST_LEAVE
	testing.expect(t,rt.state.ack == signal && rt.state.turn == (1 if leave else 4))
	testing.expect(t,ring.drains == (2 if leave else 3))
	banner(t,&gate,.Resume,"Restoring the desktop...")
	testing.expect(t,gate == {})

	// A newly constructed input owner, with surviving client drafts.
	route_start(t,&x.f)
	points = {}
	rt.state.now = x.f.clock
	x.keys, x.spare = {endpoint=3},9
	testing.expect(t,select_input(&x.f.group,0,4))
	testing.expect(t,!x.f.services[1].keys.held[42])
	route_key(t,&x.f,28,1)
	route_key(t,&x.f,28,0)
	testing.expect(t,!x.f.services[0].active && !x.f.services[1].active && x.f.order.last == 0)
	drain(t,x,0,"")
	drafts(t,x,"echo left","echo right")
}

barrier_reply :: proc(t: ^testing.T, x: ^Journey, action: protocol.Point_Barrier, buttons, spent: u8) {
	testing.expect(t,x.pointer.request == 6 && x.pointer.barrier == action)
	testing.expect(t,rt.state.wire.length == 2 && rt.state.wire.bytes[1] == u8(action))
	s := protocol.Point_State{protocol.POINT_BARRIER_VERSION,action,buttons,1,spent}
	rt.state.payload = {op=protocol.POINTER_READ,length=size_of(s)}
	copy(rt.state.payload.bytes[:],(cast(^[size_of(s)]u8)&s)[:])
	rt.state.result = {.Replied,0}
	point_turn(&x.f.group,&x.pointer)
	testing.expect(t,x.pointer.request == 0)
}

// Observe the cue through a scene question. The display acknowledgement is
// supplied separately, as the real controller does after presenting it.
title :: proc(t: ^testing.T, x: ^Journey, want: string) -> Pointer_Cue {
	q: Point_Question
	a: Point_Answer
	f := &x.f
	testing.expect(t,ask_scene(&points,&f.group,f.clock,&q))
	testing.expect(t,q.count == 0 && q.reset == 1 && point_title(q.cue.state) == want)
	testing.expect(t,resolve_points(&f.cursor,{1920,1080},&f.scene,7,&q,&a))
	testing.expect(t,finish_points(&points,&f.group,&a,f.clock+1))
	return q.cue
}

confirm_pointer :: proc(t: ^testing.T, x: ^Journey, shown: Pointer_Cue) {
	r := &points.recovery
	// During an invitation the keyboard still edits A. F12 and an
	// unpresented F11 do not authorize either pointer path.
	f := &x.f
	for key in ([]protocol.Key{{88,1},{88,0},{87,1},{87,0},{45,1},{45,0}}) {
		key_report(t,x,key,5)
	}
	drain(t,x,0,"x")
	drafts(t,x,"echo leftx","echo right")
	testing.expect(t,!r.confirmed && !r.armed && !f.services[0].keys.held[42])
	testing.expect(t,!acknowledge_invitation(r,{shown.serial+1,shown.state}))
	testing.expect(t,acknowledge_invitation(r,shown))
	step(x)
	testing.expect(t,x.keys.snapshot && x.keys.request == 4 && x.pointer.request == 0)

	// An F11 down already pending at acknowledgement cannot pair with a
	// later release. Ordinary text in the same snapshot must be retained.
	b := protocol.Key_Batch{generation=5}
	b.keys[0],b.keys[1],b.keys[2] = {87,1},{44,1},{44,0}
	rt.state.payload = {op=protocol.KEY_EVENT}
	testing.expect(t,protocol.encode_keys(&rt.state.payload,&b,3))
	rt.state.result = {.Replied,0}
	testing.expect(t,key_turn(&f.group,&x.keys,&x.pointer,false))
	drain(t,x,0,"z")
	drafts(t,x,"echo leftxz","echo right")
	for key in ([]protocol.Key{{87,2},{87,0},{44,2},{42,0}}) { key_report(t,x,key,5) }
	// Defensive stale-batch controls within the rebuilt owner.
	for key in ([]protocol.Key{{28,1},{87,1},{87,0}}) { key_report(t,x,key,4) }
	s := &f.services[0]
	f.clock += REPEAT_DELAY_NS
	repeat_input(s,f.clock)
	testing.expect(t,s.due == 0 && !s.keys.held[44] && !s.keys.held[42])
	drain(t,x,0,"")
	step(x)
	testing.expect(t,r.armed && !r.confirmed && x.pointer.request == 0 && rt.state.claims == 0)
	key_report(t,x,{87,1},5)
	step(x)
	testing.expect(t,r.pressed && !r.confirmed && x.pointer.request == 0 && rt.state.claims == 0)
	key_report(t,x,{87,0},5)
	testing.expect(t,r.confirmed && !r.armed && !r.down)
	step(x)
	drain(t,x,0,"")
}

key_report :: proc(t: ^testing.T, x: ^Journey, key: protocol.Key, generation: u64) {
	x.f.clock += 1
	rt.state.now = x.f.clock
	b := protocol.Key_Batch{generation=generation}
	b.keys[0] = key
	m: abi.Message
	s := &x.f.services[x.f.group.selected]
	testing.expect(t,protocol.encode_keys(&m,&b,1) && input_reports(s,&m,false,x.f.clock,&points.recovery))
}

finish_pair :: proc(t: ^testing.T, x: ^Journey, pointing: bool) {
	f := &x.f
	testing.expect(t,f.group.selected == 0 && f.services[0].active && f.order.last == 2)
	drafts(t,x,"echo leftxz","echo right")
	// A new repeat boundary after the pointer decision must still be quiet.
	s := &f.services[0]
	f.clock += REPEAT_DELAY_NS
	repeat_input(s,f.clock)
	testing.expect(t,s.due == 0 && !s.keys.held[42] && !s.keys.held[44] &&
	                 !s.keys.held[45] && !s.keys.held[28])
	drain(t,x,0,"")
	if pointing {
		_ = title(t,x,"Zosimos  /  Terminal")
		testing.expect(t,!points.recovery.confirmed && points.buttons == {} && !points.primary)
		f.stream = points
		// A leftover up and motion alone cannot select B.
		route_report(t,f,LEFT_RELEASE)
		testing.expect(t,f.cursor.known == {} && f.cursor.shown.shape != protocol.CURSOR_ARROW)
		route_aim(t,f,1020,505)
		testing.expect(t,next_shortcut(&f.services[0]) == .None && f.stream.selection == 0)
		route_report(t,f,LEFT_PRESS)
		testing.expect(t,next_shortcut(&f.services[0]) == .Point_Window &&
		                 f.stream.selection == f.scene.windows.ids[1])
		f.stream.selection = 0
		testing.expect(t,select_input(&f.group,2,6))
		route_report(t,f,LEFT_RELEASE)
	} else {
		_ = title(t,x,"Pointer offline")
		activate(t,f,2,6)
	}
	drain(t,x,1,"")
	testing.expect(t,f.services[1].active && !f.services[0].active && f.order.last == 2)
	// Release without a press, then one fresh Enter with duplicate down
	// and device repeat. No second command or inherited modifier.
	route_key(t,f,28,0)
	drain(t,x,1,"")
	for value in ([4]u16{1,1,2,0}) { route_key(t,f,28,value) }
	repeat_input(&f.services[1],f.clock+REPEAT_DELAY_NS)
	drain(t,x,1,"\r")
	a,b := &x.lines[0],&x.lines[1]
	testing.expect(t,f.order.last == 3 && a.submitted == 0 && string(a.text[:a.size]) == "echo leftxz")
	testing.expect(t,b.submitted == 1 && string(b.command[:b.length]) == "echo right" && b.size == 0)
	testing.expect(t,!f.services[1].keys.held[28] && !f.services[1].keys.held[42] && f.services[1].due == 0)
}

spare_path :: proc(t: ^testing.T, available: bool) {
	x: Journey
	keyboard_first(t,&x,protocol.HOST_BLUR,match_during_retry=true)
	// Simulate a pointer exit during the parked interval. A match can
	// be ready on reconstruction. There is no original driver to resume.
	start_points(&x.f.group,&x.pointer)
	testing.expect(t,points.recovery.cue.state == .Unavailable)
	testing.expect(t,rt.state.available && rt.state.claims == 0)
	step(&x)
	shown := title(t,&x,"F11 spare pointer")
	activate(t,&x.f,1,5)
	rt.state.available = available
	confirm_pointer(t,&x,shown)
	if available {
		testing.expect(t,x.pointer.claiming && x.pointer.request == 10 && rt.state.claims == 1)
		point_turn(&x.f.group,&x.pointer)
		testing.expect(t,x.pointer.endpoint == 11 && points.recovery.cue.state == .Checking)
		barrier_reply(t,&x,.Start,0,0)
	} else {
		testing.expect(t,x.pointer == {} && rt.state.claims == 0 && !points.recovery.confirmed)
	}
	finish_pair(t,&x,available)
}

@(test)
keyboard_then_spare_pointer :: proc(t: ^testing.T) {
	spare_path(t,true)
	complete(t,"keyboard_then_spare_pointer")
}

@(test)
keyboard_then_withdrawn_pointer_offer :: proc(t: ^testing.T) {
	spare_path(t,false)
	complete(t,"keyboard_then_withdrawn_pointer_offer")
}

@(test)
keyboard_then_stalled_pointer :: proc(t: ^testing.T) {
	x: Journey
	keyboard_first(t,&x,protocol.HOST_LEAVE)
	x.pointer = {endpoint=5}
	start_points(&x.f.group,&x.pointer)
	barrier_reply(t,&x,.Start,0,0)
	_ = title(t,&x,"Zosimos  /  Terminal")
	activate(t,&x.f,1,5)
	// Leave a visible aim on B. Recovery must ask to hide it and
	// forget its coordinates even though B stays in the same place.
	x.f.stream = points
	route_aim(t,&x.f,1020,505)
	points = x.f.stream
	testing.expect(t,x.f.cursor.last.shape == protocol.CURSOR_ARROW)
	// An unknown ordinary read, followed by the same driver's actual
	// Pause/Resume exchange. Simulate its button state at the boundary.
	rt.state.now = x.f.clock
	point_turn(&x.f.group,&x.pointer)
	testing.expect(t,x.pointer.request == 6 && x.pointer.due > x.f.clock)
	x.f.clock = x.pointer.due
	rt.state.now = x.f.clock
	rt.state.result = {.Unknown,abi.CANCELLED}
	point_turn(&x.f.group,&x.pointer)
	testing.expect(t,rt.state.expired && points.recovery.cue.state == .Checking && x.pointer.endpoint == 5)
	barrier_reply(t,&x,.Pause,1,1)
	held := title(t,&x,"Release buttons")
	testing.expect(t,x.f.cursor.last.shape == protocol.CURSOR_HIDE && x.f.cursor.known == {})
	testing.expect(t,!acknowledge_invitation(&points.recovery,held))
	key_report(t,&x,{87,1},5)
	key_report(t,&x,{87,0},5)
	step(&x)
	testing.expect(t,!points.recovery.confirmed && x.pointer.request == 0)
	point_turn(&x.f.group,&x.pointer)
	rt.state.payload = {op=protocol.POINTER_READ,length=size_of(LEFT_RELEASE)}
	release := transmute([size_of(LEFT_RELEASE)]u8)LEFT_RELEASE
	copy(rt.state.payload.bytes[:],release[:])
	rt.state.result = {.Replied,1}
	point_turn(&x.f.group,&x.pointer)
	shown := title(t,&x,"F11 resume pointer")
	testing.expect(t,x.f.order.last == 0 && x.f.services[0].active)
	confirm_pointer(t,&x,shown)
	testing.expect(t,points.recovery.resuming && rt.state.claims == 0)
	barrier_reply(t,&x,.Resume,0,1)
	testing.expect(t,points.recovery.spent && x.pointer.endpoint == 5)
	finish_pair(t,&x,true)
	complete(t,"keyboard_then_stalled_pointer")
}

@(test)
interrupted_retry_without_new_press :: proc(t: ^testing.T) {
	rt.state = {signal=protocol.HOST_RESET}
	ring := Ring{no_retry=true}
	// End the synthetic input after the cleanup release, F11 and repeats.
	testing.expect(t,!await_retry(&ring,16))
	testing.expect(t,rt.state.turn == 4 && rt.state.ack == protocol.HOST_RESET && ring.drains == 2)
	complete(t,"interrupted_retry_without_new_press")
}
