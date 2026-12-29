// One continuous history. Each test runs the same opening and then
// chooses what the device reports for the cancelled resize.
package client_repaint

import "core:strings"
import "core:testing"
import "os:protocol"
import "os:render"
import term "os:terminal"
import ui "../../user/compositor"
import client "../../examples/field"

FIRST :: ui.Window_Binding{90,.Application,77}
SECOND :: ui.Window_Binding{91,.Application,78}
GUARD :: RGB{255,0,255}
PAD_OFFSET :: 64
PAD_COLUMNS :: 811 // client pitch counts pixels, the descriptor counts bytes

Story :: struct {
	desk: Desk,
	pad: client.Window,
	docs: [2]term.Text_Buffer,
	bytes: []u8, // the reusable writer
	frame: protocol.Frame_Id,
	images: [dynamic][]RGB,
	old,wide,newer: Picture,
	late: render.Output_Ticket,
	begun,collected: int,
}

keep_image :: proc(s: ^Story, pixels: []RGB) -> []RGB {
	append(&s.images,pixels)
	return pixels
}

snapshot :: proc(s: ^Story, name: string, width,height: int) -> Picture {
	return {name,keep_image(s,body_image(&s.pad,width,height)),width,height,s.old.left,s.old.right}
}

// The client owns the writer until it submits. At 800 x 512 its rows
// start 64 bytes in and carry 11 guard pixels each.
client_paint :: proc(t: ^testing.T, s: ^Story, size: protocol.Extent) -> render.Client_Image {
	ok: bool
	s.frame,ok = protocol.begin_frame_write(&s.desk.writer,EPOCH,WRITER)
	testing.expect(t,ok)
	s.begun += 1
	w,h := int(size[0]),int(size[1])
	columns,offset := w,0
	if size == protocol.CLIENT_INITIAL { columns,offset = PAD_COLUMNS,PAD_OFFSET }
	end := offset+((h-1)*columns+w)*3
	for i := offset; i+3 <= len(s.bytes); i += 3 { copy(s.bytes[i:],[]u8{255,0,255}) }
	rows := (cast([^]RGB)raw_data(s.bytes[offset:]))[:(h-1)*columns+w]
	testing.expect(t,client.paint(&s.pad,{w,h,columns,rows}) == .OK)
	for y in 0..<h-1 {
		for p in rows[y*columns+w:][:columns-w] { testing.expect(t,p == GUARD) }
	}
	return {size,u64(offset),u64(columns*3),u64(end),1,1,0,.RGB24_sRGB}
}

client_submit :: proc(t: ^testing.T, s: ^Story) { testing.expect(t,protocol.submit_frame(&s.desk.writer,s.frame)) }

// The exact release is available before anyone knows about the switch.
collect :: proc(t: ^testing.T, s: ^Story) {
	testing.expect(t,protocol.collect_frame_release(&s.desk.writer,s.frame))
	testing.expect(t,!protocol.collect_frame_release(&s.desk.writer,s.frame))
	s.collected += 1
}

// Two terminals with different drafts and a focused client that has not
// drawn anything yet.
set_scene :: proc(t: ^testing.T, s: ^Story, steps: Correction_Steps) {
	d := &s.desk
	open_desk(d,steps)
	s.bytes = make([]u8,protocol.CLIENT_BYTES)
	type_draft(&s.docs[0],"left draft")
	type_draft(&s.docs[1],"right draft")
	for &doc,i in s.docs { testing.expect(t,open_scene(d)); paint_terminal(&d.terminals[i],&doc) }
	s.old.left = keep_image(s,terminal_image(&s.docs[0]))
	s.old.right = keep_image(s,terminal_image(&s.docs[1]))
	testing.expect(t,string(render_bytes(s.old.left)) != string(render_bytes(s.old.right)))

	// The client's own document, focus and painter.
	testing.expect(t,open_client(d,FIRST))
	testing.expect(t,client.start(&s.pad) == .OK && client.edit(&s.pad,.Insert,"x") == .Inactive)
	testing.expect(t,client.focus(&s.pad,true) == .OK && client.edit(&s.pad,.Insert,"\nFirst.") == .OK)
}

start_story :: proc(t: ^testing.T, s: ^Story, steps: Correction_Steps) {
	d := &s.desk
	set_scene(t,s,steps)
	s.old = snapshot(s,"old 800 x 512",800,512)
	image := client_paint(t,s,protocol.CLIENT_INITIAL)
	client_submit(t,s)

	// Pitch in pixels, a short span and the wrong size are all refused
	// before anything changes hands.
	for i in 0..<3 {
		bad := image
		switch i {
		case 0: bad.stride = PAD_COLUMNS
		case 1: bad.limit -= 1
		case 2: bad.size = protocol.CLIENT_MAX
		}
		_,taken := submit(d,d.turn.wanted,1,bad,s.bytes,s.frame)
		testing.expect(t,!taken && d.writer.phase == .Submitted && d.turn.pending == {})
	}
	ticket,ok := submit(d,d.turn.wanted,1,image,s.bytes,s.frame)
	testing.expect(t,ok && settle(d,ticket,.Shown))
	collect(t,s)
	testing.expect(t,d.live == d.shown && d.live.offer == d.turn.confirmed)
	look(t,d,"First picture confirmed",&s.old,{.App,.Right,.Left,true,1},"nothing waiting")
}

render_bytes :: proc(p: []RGB) -> []u8 { return (cast([^]u8)raw_data(p))[:len(p)*3] }

end_story :: proc(s: ^Story) {
	close_desk(&s.desk)
	delete(s.bytes)
	for p in s.images { delete(p) }
	delete(s.images)
}

LATER :: "\nLater edit, still only in the draft."

// Submit the wide picture, give the writer back, reuse it and reverse,
// all before the device has answered.
cancel_resize :: proc(t: ^testing.T, s: ^Story) {
	d := &s.desk
	wide := ui.Client_Offer{FIRST,EPOCH,2,protocol.CLIENT_MAX}
	testing.expect(t,ui.request_size(&d.turn,wide))
	testing.expect(t,client.edit(&s.pad,.Insert," Wide.") == .OK)
	s.wide = snapshot(s,"cancelled 960 x 576",960,576)
	image := client_paint(t,s,wide.size)
	client_submit(t,s)
	ok: bool
	s.late,ok = submit(d,wide,2,image,s.bytes,s.frame)
	testing.expect(t,ok)
	collect(t,s)

	// Same writer, visibly different content, still at the wide size.
	testing.expect(t,client.edit(&s.pad,.Insert,LATER) == .OK)
	image = client_paint(t,s,wide.size)
	client_submit(t,s)
	body := s.wide.body
	changed := 0
	for p,i in (cast([^]RGB)raw_data(s.bytes))[:len(body)] { if p != body[i] { changed += 1 } }
	testing.expect(t,changed > 1000)

	back := ui.Client_Offer{FIRST,EPOCH,3,protocol.CLIENT_INITIAL}
	testing.expect(t,ui.request_size(&d.turn,back) && d.turn.withdrawn)

	// The wide draft answers an offer that no longer stands. The client
	// repaints it for the new one and then stops responding.
	testing.expect(t,protocol.discard_frame(&d.writer,s.frame))
	collect(t,s)
	s.newer = snapshot(s,"later edit 800 x 512",800,512)
	_ = client_paint(t,s,back.size)
	client_submit(t,s)
	testing.expect(t,strings.count(client.text(&s.pad),LATER) == 1)

	// Nothing but an exact answer may change this. A lost reply is not one.
	before := d.turn
	testing.expect(t,!settle(d,s.late,.Uncertain))
	other := s.late
	other.frame.sequence += 1
	testing.expect(t,!settle(d,other,.Shown) && !settle(d,other,.Refused))
	_,again := redraw(d)
	testing.expect(t,!again && !open_scene(d) && d.turn == before)
	look(t,d,"Resize cancelled, answer outstanding",&s.old,{.None,.None,.None,true,0},"window refuses")
}

NEXT_IMAGE :: render.Client_Image{{800,512},PAD_OFFSET,PAD_COLUMNS*3,PAD_OFFSET+(511*PAD_COLUMNS+800)*3,1,1,0,.RGB24_sRGB}

// The later edit is already waiting in the writer. Show it once, then
// make one more edit at the same size.
finish_story :: proc(t: ^testing.T, s: ^Story, event: string) {
	d := &s.desk
	back := ui.Client_Offer{FIRST,EPOCH,3,protocol.CLIENT_INITIAL}
	ticket,ok := submit(d,back,3,NEXT_IMAGE,s.bytes,s.frame)
	testing.expect(t,ok)
	if !ok { return }
	collect(t,s)
	s.newer.left,s.newer.right = s.old.left,s.old.right
	// The frame has not moved, so neither terminal is in doubt.
	look(t,d,"Later edit staged",&s.old,{.None,.Right,.Left,true,0},"nothing waiting")
	switched := d.switched
	testing.expect(t,settle(d,ticket,.Shown) && d.switched == switched+1)
	testing.expect(t,!settle(d,ticket,.Shown) && d.switched == switched+1)
	look(t,d,event,&s.newer,{.App,.Right,.Left,true,3},"nothing waiting")

	// The spent revision cannot be shown again, even in a fresh frame.
	_ = client_paint(t,s,back.size)
	client_submit(t,s)
	_,replayed := submit(d,back,3,NEXT_IMAGE,s.bytes,s.frame)
	testing.expect(t,!replayed && protocol.discard_frame(&d.writer,s.frame))
	collect(t,s)

	testing.expect(t,client.edit(&s.pad,.Insert," Last.") == .OK)
	last := snapshot(s,"same-size edit 800 x 512",800,512)
	_ = client_paint(t,s,back.size)
	client_submit(t,s)
	ticket,ok = submit(d,back,4,NEXT_IMAGE,s.bytes,s.frame)
	testing.expect(t,ok)
	look(t,d,"Same-size edit staged",&s.newer,{.App,.Right,.Left,true,3},"nothing waiting")
	testing.expect(t,settle(d,ticket,.Shown))
	collect(t,s)
	look(t,d,"Same-size edit confirmed",&last,{.App,.Right,.Left,true,3},"nothing waiting")

	testing.expect(t,client.text(&s.pad) == client.INITIAL+"\nFirst. Wide."+LATER+" Last.")
	balance(t,s,4)
}

// Every begun write came back exactly once, whatever the screen did.
balance :: proc(t: ^testing.T, s: ^Story, accepted: int) {
	d := &s.desk
	testing.expect(t,s.begun == s.collected && d.writer.phase == .Free && u64(s.begun) == d.writer.id.sequence)
	testing.expect(t,d.scene.phase == .Free && d.scene.id.sequence == d.serial && d.accepted == accepted)
	testing.expect(t,d.writer.readers == {} && d.scene.readers == {} && d.flight == {} && d.retired == {})
	testing.expect(t,draft(&s.docs[0]) == "left draft")
}

// The peer keeps typing while the application's picture is wrong. Its
// own document changes at once. Its pixels wait for a free scene.
peer_types :: proc(t: ^testing.T, s: ^Story) {
	d := &s.desk
	type_draft(&s.docs[1],"right draft, still typing")
	testing.expect(t,open_scene(d))
	paint_terminal(&d.terminals[1],&s.docs[1])
	s.old.right = keep_image(s,terminal_image(&s.docs[1]))
}

// The tail of a cancelled larger picture must not reach the next reader.
clean_scene :: proc(t: ^testing.T, s: ^Story, used: int) {
	for p in s.desk.storage[APP_AT+used:] {
		if p != {} { testing.expect(t,false,"cancelled pixels left in the scene"); return }
	}
	testing.expect(t,!render.overlap(s.desk.keep,s.desk.storage))
}

// The wrong picture is on screen and the client is silent. Correct it
// from the private body, refuse the first attempt, then deliver that
// attempt's answer again at every later point.
correct_screen :: proc(t: ^testing.T, s: ^Story) {
	d := &s.desk
	quiet := s.pad
	writer := d.writer
	first,ok := redraw(d)
	testing.expect(t,ok)
	clean_scene(t,s,808*556)
	look(t,d,"First correction staged",&s.wide,{.None,.None,.None,true,0},"window refuses")
	testing.expect(t,!settle(d,s.late,.Shown) && settle(d,first,.Refused))
	look(t,d,"First correction refused",&s.wide,{.None,.None,.None,true,0},"window refuses")
	testing.expect(t,!settle(d,first,.Shown) && !settle(d,first,.Refused))

	peer_types(t,s)
	second: render.Output_Ticket
	second,ok = redraw(d)
	testing.expect(t,ok && second.sequence > first.sequence)
	before := d.turn
	testing.expect(t,!settle(d,first,.Shown) && !settle(d,s.late,.Shown) && !settle(d,second,.Uncertain))
	testing.expect(t,d.turn == before)
	look(t,d,"Old answer during the retry",&s.wide,{.None,.None,.None,true,0},"window refuses")

	aimed := tick(d) // a press at what is still the wrong picture
	testing.expect(t,settle(d,second,.Shown))
	testing.expect(t,!settle(d,second,.Shown) && !settle(d,first,.Shown))
	testing.expect(t,press(d,1300,420,aimed) == {} && press(d,1250,690,aimed) == {} && press(d,600,400,aimed) == {})
	testing.expect(t,s.pad == quiet && d.writer == writer)
	testing.expect(t,d.live == d.shown && d.turn.confirmed == d.live.offer && d.live.offer.proposal == 1)
}
