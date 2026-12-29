// The same histories with the optional correction receipt in place.
package client_repaint

import "core:testing"
import "os:protocol"
import ui "../../user/compositor"
import client "../../examples/field"

RECEIPT :: Correction_Steps{ui.arm_correction,ui.settle_correction}

@(test)
waiting_edit_appears_once_after_the_correction :: proc(t: ^testing.T) {
	s := new(Story)
	defer { end_story(s); free(s) }
	start_story(t,s,RECEIPT)
	cancel_resize(t,s)
	d := &s.desk
	testing.expect(t,settle(d,s.late,.Shown) && !settle(d,s.late,.Shown))
	look(t,d,"Cancelled resize reached the screen",&s.wide,{.None,.None,.None,true,0},"window refuses")
	correct_screen(t,s)
	look(t,d,"Right correction confirmed",&s.old,{.App,.Right,.Left,true,1},"accepted")
	finish_story(t,s,"Later edit confirmed")
	testing.expect(t,draft(&s.docs[1]) == "right draft, still typing")
}

@(test)
receipt_never_reaches_a_replacement_window :: proc(t: ^testing.T) {
	for i in 0..<2 {
		s := new(Story)
		defer { end_story(s); free(s) }
		if i == 0 { reuse_slot(t,s,RECEIPT) } else { reuse_during_correction(t,s,RECEIPT) }
	}
}

// A person resizes before the first picture appears, and that picture
// arrives late. No earlier body exists. Take the window away until the
// client answers, without treating the placeholder offer as a picture.
@(test)
first_picture_can_be_cancelled_too :: proc(t: ^testing.T) {
	s := new(Story)
	defer { end_story(s); free(s) }
	d := &s.desk
	set_scene(t,s,RECEIPT)
	image := client_paint(t,s,protocol.CLIENT_INITIAL)
	client_submit(t,s)
	shown := snapshot(s,"cancelled first picture",800,512)
	ticket,ok := submit(d,d.turn.wanted,1,image,s.bytes,s.frame)
	testing.expect(t,ok)
	collect(t,s)
	wide := ui.Client_Offer{FIRST,EPOCH,2,protocol.CLIENT_MAX}
	testing.expect(t,ui.request_size(&d.turn,wide) && settle(d,ticket,.Shown) && d.live == {})
	look(t,d,"Cancelled first picture arrives",&shown,{.None,.Right,.Left,true,0},"nothing waiting")
	ticket,ok = redraw(d)
	testing.expect(t,ok && settle(d,ticket,.Shown) && !d.turn.correction)
	bare := Picture{"two terminals",nil,0,0,s.old.left,s.old.right}
	look(t,d,"No body to restore",&bare,{.None,.Right,.Left,true,0},"nothing waiting")
	image = client_paint(t,s,wide.size)
	client_submit(t,s)
	full := snapshot(s,"first picture 960 x 576",960,576)
	ticket,ok = submit(d,wide,2,image,s.bytes,s.frame)
	testing.expect(t,ok && settle(d,ticket,.Shown))
	collect(t,s)
	look(t,d,"First picture confirmed at the new size",&full,{.App,.App,.App,true,2},"nothing waiting")
	balance(t,s,2)
}
