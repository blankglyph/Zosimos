// Preparation A as frozen. These pass without any change to it and show
// exactly where its path ends.
package client_repaint

import "core:testing"
import "os:protocol"
import ui "../../user/compositor"
import client "../../examples/field"

// The device definitely refused the cancelled resize. The old picture
// never left, a peer can redraw over it, and the later edit goes through.
@(test)
refused_resize_leaves_the_next_edit_free :: proc(t: ^testing.T) {
	s := new(Story)
	defer { end_story(s); free(s) }
	start_story(t,s,{})
	cancel_resize(t,s)
	d := &s.desk
	testing.expect(t,settle(d,s.late,.Refused) && !d.turn.correction && !settle(d,s.late,.Shown))
	look(t,d,"Cancelled resize refused",&s.old,{.App,.Right,.Left,true,1},"accepted")
	peer_types(t,s)
	ticket,ok := redraw(d)
	testing.expect(t,ok && settle(d,ticket,.Shown))
	clean_scene(t,s,808*556)
	look(t,d,"Peer redraw over the old picture",&s.old,{.App,.Right,.Left,true,1},"accepted")
	finish_story(t,s,"Later edit confirmed")
}

// The cancelled resize reached the screen. Preparation A can repair the
// picture and the targets. Its submission state has no way to hear that,
// so the waiting edit stays blocked.
@(test)
preparation_a_corrects_the_screen_then_stays_blocked :: proc(t: ^testing.T) {
	s := new(Story)
	defer { end_story(s); free(s) }
	start_story(t,s,{})
	cancel_resize(t,s)
	d := &s.desk
	testing.expect(t,settle(d,s.late,.Shown) && !settle(d,s.late,.Shown))
	look(t,d,"Cancelled resize reached the screen",&s.wide,{.None,.None,.None,true,0},"window refuses")
	correct_screen(t,s)
	look(t,d,"Right correction confirmed",&s.old,{.App,.Right,.Left,true,1},"window refuses")
	turn,lease,shown := d.turn,d.writer,d.switched
	_,ok := submit(d,d.turn.wanted,3,NEXT_IMAGE,s.bytes,s.frame)
	testing.expect(t,!ok && d.turn == turn && d.writer == lease && d.switched == shown && turn.correction)
	testing.expect(t,client.text(&s.pad) == client.INITIAL+"\nFirst. Wide."+LATER)
	testing.expect(t,draft(&s.docs[0]) == "left draft" && draft(&s.docs[1]) == "right draft, still typing")
}

@(test)
reused_slot_inherits_nothing_from_a_late_switch :: proc(t: ^testing.T) {
	s := new(Story)
	defer { end_story(s); free(s) }
	reuse_slot(t,s,{})
}

@(test)
reused_slot_inherits_nothing_from_a_late_correction :: proc(t: ^testing.T) {
	s := new(Story)
	defer { end_story(s); free(s) }
	reuse_during_correction(t,s,{})
}

// A replacement renderer has a newer generation. Preparation A ties the
// output of a client picture to the generation of its offer and arms it
// once. The caller must decide how an interrupted submission is retired.
@(test)
a_client_picture_cannot_move_to_a_replacement_renderer :: proc(t: ^testing.T) {
	first := ui.Client_Offer{FIRST,EPOCH,1,protocol.CLIENT_INITIAL}
	turn := ui.Client_Turn{confirmed=first,wanted=first}
	lease: protocol.Frame_Lease
	frame,ok := protocol.begin_frame_write(&lease,EPOCH,WRITER)
	testing.expect(t,ok && protocol.submit_frame(&lease,frame) && ui.take_submission(&turn,first,1,&lease,frame,5))
	testing.expect(t,!ui.arm_submission(&turn,frame,{EPOCH+1,OUTPUT,1}))
	testing.expect(t,ui.arm_submission(&turn,frame,{EPOCH,OUTPUT,1}) && !ui.arm_submission(&turn,frame,{EPOCH+1,OUTPUT,1}))
}
