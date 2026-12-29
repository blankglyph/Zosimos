// The application closes with a switch outstanding and another one takes
// its slot before the device answers.
package client_repaint

import "core:testing"
import "os:protocol"
import "os:render"
import ui "../../user/compositor"
import client "../../examples/field"

// Close the first window and open another in the same slot. It starts
// from its own document, without focus, and submits a first picture.
replace_client :: proc(t: ^testing.T, s: ^Story) -> (render.Client_Image,Picture) {
	d := &s.desk
	stale := s.frame
	testing.expect(t,close_client(d) && !close_client(d))
	testing.expect(t,protocol.discard_frame(&d.writer,stale))
	collect(t,s)
	for &b in s.bytes { b = 0 } // cleared before reassignment
	testing.expect(t,!open_client(d,{91,.Application,50})) // a terminal's endpoint
	testing.expect(t,open_client(d,SECOND))
	testing.expect(t,client.text(&s.pad) == client.INITIAL+"\nFirst. Wide."+LATER)
	s.pad = {}
	testing.expect(t,client.start(&s.pad) == .OK && client.edit(&s.pad,.Enter) == .Inactive)
	body := snapshot(s,"replacement 800 x 512",800,512)
	image := client_paint(t,s,protocol.CLIENT_INITIAL)
	client_submit(t,s)
	testing.expect(t,!protocol.collect_frame_release(&d.writer,stale) && !protocol.finish_frame_read(&d.writer,stale,1))
	return image,body
}

// What is on screen belongs to a window that no longer exists. Clear it
// from the terminals alone, then let the successor in.
admit_successor :: proc(t: ^testing.T, s: ^Story, image: render.Client_Image, body, wrong: ^Picture, old: []render.Output_Ticket) {
	d := &s.desk
	fresh := d.turn
	_,early := submit(d,d.turn.wanted,1,image,s.bytes,s.frame)
	testing.expect(t,!early && d.turn == fresh && d.writer.phase == .Submitted)
	first,ok := redraw(d)
	testing.expect(t,ok && settle(d,first,.Refused))
	clean_scene(t,s,0)
	second: render.Output_Ticket
	second,ok = redraw(d)
	testing.expect(t,ok && !settle(d,first,.Shown))
	for ticket in old { testing.expect(t,!settle(d,ticket,.Shown) && !settle(d,ticket,.Refused)) }
	look(t,d,"Redraw without the closed window",wrong,{.None,.None,.None,true,0} if wrong.width == 960 else {.None,.Right,.Left,true,0},"scene holds")
	aimed := tick(d)
	testing.expect(t,settle(d,second,.Shown))
	// Either picture covered this part of the right terminal. Only the wide
	// one reached the second point. Beside the narrow picture the terminal
	// was already in view, so a press there was meant for it.
	testing.expect(t,press(d,1150,420,aimed) == {})
	testing.expect(t,press(d,1300,420,aimed) == ({} if wrong.width == 960 else Target{.Right,{200,120},22,false}))
	bare := Picture{"two terminals",nil,0,0,s.old.left,s.old.right}
	look(t,d,"Closed window gone",&bare,{.None,.Right,.Left,true,0},"accepted")
	testing.expect(t,d.turn == fresh)

	_,taken := submit(d,{FIRST,EPOCH,3,protocol.CLIENT_INITIAL},9,image,s.bytes,s.frame)
	testing.expect(t,!taken && !ui.request_size(&d.turn,{FIRST,EPOCH,2,protocol.CLIENT_MAX}))
	ticket: render.Output_Ticket
	ticket,ok = submit(d,d.turn.wanted,1,image,s.bytes,s.frame)
	testing.expect(t,ok && settle(d,ticket,.Shown))
	collect(t,s)
	look(t,d,"Replacement confirmed",body,{.App,.Right,.Left,true,1},"nothing waiting")
	testing.expect(t,d.members.records[APP] == SECOND && d.live.offer.window == SECOND)
	testing.expect(t,client.text(&s.pad) == client.INITIAL)
	balance(t,s,3)
}

// The cancelled resize itself arrives late.
reuse_slot :: proc(t: ^testing.T, s: ^Story, steps: Correction_Steps) {
	d := &s.desk
	start_story(t,s,steps)
	cancel_resize(t,s)
	image,body := replace_client(t,s)
	fresh := d.turn
	look(t,d,"Closed and reused, answer outstanding",&s.old,{.None,.None,.None,true,0},"scene holds")
	testing.expect(t,settle(d,s.late,.Shown) && !settle(d,s.late,.Shown))
	testing.expect(t,d.turn == fresh && d.live == {} && d.retired == {} && d.shown.offer.window == FIRST)
	look(t,d,"Closed window's resize arrives",&s.wide,{.None,.None,.None,true,0},"scene holds")
	admit_successor(t,s,image,&body,&s.wide,{s.late})
}

// The close comes one step later. The correction arrives, and the picture
// it restores is of a window that has gone.
reuse_during_correction :: proc(t: ^testing.T, s: ^Story, steps: Correction_Steps) {
	d := &s.desk
	start_story(t,s,steps)
	cancel_resize(t,s)
	testing.expect(t,settle(d,s.late,.Shown))
	fix,ok := redraw(d)
	testing.expect(t,ok)
	image,body := replace_client(t,s)
	fresh := d.turn
	look(t,d,"Closed and reused, correction outstanding",&s.wide,{.None,.None,.None,true,0},"scene holds")
	testing.expect(t,settle(d,fix,.Shown) && !settle(d,fix,.Shown))
	testing.expect(t,d.turn == fresh && d.live == {} && d.shown.offer.window == FIRST)
	look(t,d,"Closed window's correction arrives",&s.old,{.None,.Right,.Left,true,0},"scene holds")
	admit_successor(t,s,image,&body,&s.old,{s.late,fix})
}
