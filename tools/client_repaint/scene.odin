// Host-only caller around the production window helpers. It owns the one
// outstanding switch and rebuilds the scene from retained content. Grant
// numbers, clock readings and device results are supplied by the test.
// Nothing here maps memory, revokes access or reaches a display.
package client_repaint

import "os:abi"
import "os:protocol"
import "os:render"
import ui "../../user/compositor"

RGB :: protocol.RGB
SCREEN :: protocol.Extent{1920,1080}
WORK :: protocol.Extent{1920,1024}
EPOCH :: 10
WRITER,SCENE,OUTPUT :: 70,80,2 // allocation names
APP :: 2 // slots 0 and 1 stay with the terminals
OWNERS :: ui.FLOATING_LIMIT
Reply :: ui.Point_Reply(OWNERS)
APP_AT :: 2*protocol.GRID_CAPACITY+4096+protocol.CLIENT_STRIP
APP_PIXELS :: 968*628
SCENE_PIXELS :: APP_AT+APP_PIXELS
#assert(SCENE_PIXELS*size_of(RGB) == protocol.CLIENT_SCENE_BYTES)
DESK :: RGB{14,21,32}
BORDER :: RGB{44,60,80}
HEADER :: RGB{104,221,207}
CLOSE :: RGB{255,190,82}

// One placement of the application. Its offer names the lifetime and the
// interpretation of the content. Empty means no application.
View :: struct {
	offer: ui.Client_Offer,
	area: protocol.Rect,
}

// The device answer. A lost reply says nothing about the screen.
Outcome :: enum { Uncertain, Refused, Shown }

Flight :: struct {
	ticket: render.Output_Ticket,
	app: View,
	order: ui.Window_Order,
	frame: protocol.Frame_Id, // client submission, empty for retained content
	corrects: ui.Window_Binding,
}

// How the window's submission state learns about a corrective redraw.
// Preparation A has no such step, so both are nil there.
Correction_Steps :: struct {
	arm: proc "contextless" (s: ^ui.Client_Turn, output: protocol.Frame_Id, renderer: u64) -> bool,
	settle: proc "contextless" (s: ^ui.Client_Turn, output: protocol.Frame_Id, shown: bool) -> bool,
}

Desk :: struct {
	steps: Correction_Steps,
	members: ui.Window_Set,
	turn, retired: ui.Client_Turn, // a closed lifetime waits here for its switch
	writer, scene: protocol.Frame_Lease,
	storage, keep, final: []RGB,
	pair: render.Output_Pair,
	flight: Flight,
	shown, live, slot: View, // on screen, last confirmed, held in the scene
	// Placement is unchanged by an ordinary edit. Track the actual pixels separately.
	shown_frame, live_frame, slot_frame: protocol.Frame_Id,
	mirrored: bool, // keep holds the live body
	terminals: [2]ui.Surface,
	cursor: ui.Scene_Cursor(OWNERS), // one history for all three owners
	order: ui.Window_Order, // on screen. members.order can run ahead.
	resolved: int,
	x,y: i32,
	grant: int,
	serial,clock: u64,
	accepted,switched: int,
}

open_desk :: proc(d: ^Desk, steps: Correction_Steps) {
	d^ = {steps=steps,members={order={APP,0,1}},order={APP,0,1},x=400,y=150,mirrored=true}
	d.storage = make([]RGB,SCENE_PIXELS)
	d.keep = make([]RGB,960*576)
	d.final = make([]RGB,1920*1080)
	ok: bool
	d.pair,ok = render.start_output(EPOCH,SCREEN,make([]RGB,1920*1080),make([]RGB,1920*1080))
	assert(ok)
	areas := [2]protocol.Rect{{700,560,660,344},{1100,300,660,344}}
	for &s,i in d.terminals {
		s = {area=areas[i],pixels=d.storage[i*protocol.GRID_CAPACITY:][:protocol.GRID_CAPACITY]}
		assert(ui.attach_window(&d.members,i,{ui.Window_Id(11+i),.Terminal,50+i}))
	}
}

close_desk :: proc(d: ^Desk) {
	delete(d.storage); delete(d.keep); delete(d.final)
	delete(d.pair.front); delete(d.pair.hidden)
}

tick :: proc(d: ^Desk) -> u64 { d.clock += 1; return d.clock }
fresh_grant :: proc(d: ^Desk) -> int { d.grant += 1; return 100+d.grant }

// A fresh turn names its first offer as confirmed before any picture has
// appeared. Only d.live says whether there is a usable body.
open_client :: proc(d: ^Desk, key: ui.Window_Binding) -> bool {
	if !ui.attach_window(&d.members,APP,key) { return false }
	first := ui.Client_Offer{key,EPOCH,1,protocol.CLIENT_INITIAL}
	d.turn = {confirmed=first,wanted=first}
	return true
}

// Retire the name, the input target and the private body at once. A
// submitted switch keeps its own record until the exact result arrives.
close_client :: proc(d: ^Desk) -> bool {
	key := d.turn.confirmed.window
	if !ui.detach_window(&d.members,APP,key) { return false }
	if d.flight.frame != {} && d.flight.app.offer.window == key { d.retired = d.turn }
	d.live_frame = {}
	d.turn,d.live = {},{}
	for &p in d.keep { p = {} }
	d.mirrored = true
	return true
}

// The scene belongs to the controller except during a job. One pending
// presentation also holds back unrelated repaints, as in the paired path.
open_scene :: proc(d: ^Desk) -> bool {
	if d.flight != {} { return false }
	if d.scene.phase == .Free {
		_,ok := protocol.begin_frame_write(&d.scene,EPOCH,SCENE)
		assert(ok)
	}
	return d.scene.phase == .Writing
}

place :: proc(d: ^Desk, offer: ui.Client_Offer) -> View {
	area,ok := render.place_client(offer.size,WORK,d.x,d.y)
	assert(ok)
	return {offer,area}
}

fill :: proc(slot: []RGB, width: int, r: protocol.Rect, color: RGB) {
	for y in int(r.y)..<int(r.y+r.height) {
		for &p in slot[y*width+int(r.x):][:r.width] { p = color }
	}
}

// Withdraw the whole slot, including the tail of a larger picture, then
// draw the trusted frame. Returns the exact outer image.
clear_slot :: proc(d: ^Desk, view: View) -> []RGB {
	slot := d.storage[APP_AT:][:APP_PIXELS]
	for &p in slot { p = {} }
	d.slot = view
	if view == {} { return nil }
	w,h := view.area.width,view.area.height
	slot = slot[:w*h]
	fill(slot,int(w),{0,0,w,h},BORDER)
	fill(slot,int(w),{4,4,w-8,protocol.TITLE_HEIGHT-4},HEADER)
	fill(slot,int(w),{w-36,(protocol.TITLE_HEIGHT-28)/2,28,28},CLOSE)
	return slot
}

// Work in bounded steps. No producer or renderer takes part.
MIRROR_ROWS :: 48
mirror :: proc(d: ^Desk, restore: bool) {
	size := d.live.offer.size
	slot := d.storage[APP_AT:][:d.live.area.width*d.live.area.height]
	for y := 0; y < int(size[1]); y += MIRROR_ROWS {
		assert(render.mirror_rows(slot,d.keep,size,y,min(y+MIRROR_ROWS,int(size[1])),restore))
	}
}

// Build a complete picture and stage it. The read of the scene ends here.
// Whether the picture appears is a separate, later answer.
stage :: proc(d: ^Desk, app: View) -> render.Output_Ticket {
	id := d.scene.id
	assert(protocol.submit_frame(&d.scene,id))
	held,read := fresh_grant(d),fresh_grant(d)
	assert(protocol.accept_frame(&d.scene,id,[]int{held,read}))
	d.serial += 1
	job := render.Job{version=render.VERSION,extent=SCREEN}
	job.id = {scene=EPOCH,revision=d.serial,output={EPOCH,OUTPUT,d.serial}}
	job.id.reads[0] = u64(read)
	for rank := len(d.members.order)-1; rank >= 0; rank -= 1 {
		i := int(d.members.order[rank])
		if i == APP {
			if app != {} { assert(render.append_layer(&job,{area=app.area,offset=APP_AT})) }
		} else {
			assert(render.append_layer(&job,{area=d.terminals[i].area,offset=u32(i*protocol.GRID_CAPACITY)}))
		}
	}
	m: abi.Message
	render.encode(&m,&job)
	received,ok := render.decode(&m)
	layers: [len(job.layers)]render.Bound_Layer
	assert(ok && render.bind_layers(&received,[]render.Source{{u64(read),id,d.storage}},d.final,&layers))
	for y in 0..<SCREEN[1] {
		render.compose_row(layers[:received.count],0,y,d.final[y*SCREEN[0]:][:SCREEN[0]],DESK)
	}
	assert(protocol.finish_frame_read(&d.scene,id,read))
	ticket := render.Output_Ticket{d.pair.generation,d.serial,job.id.output}
	whole := protocol.Regions{count=1}
	whole.rects[0] = {0,0,SCREEN[0],SCREEN[1]}
	assert(render.stage_output(&d.pair,ticket,0,d.final,SCREEN[0],&whole))
	assert(protocol.finish_frame_read(&d.scene,id,held) && protocol.collect_frame_release(&d.scene,id))
	d.flight = {ticket=ticket,app=app,order=d.members.order}
	return ticket
}

// Is something on screen that no live window stands behind? A window that
// opened later in the same slot cannot know this. The scene has to.
disputed :: proc(d: ^Desk) -> bool { return d.shown != d.live || d.shown_frame != d.live_frame }

// An ordinary client picture. A refusal changes neither the scene nor
// the writer.
submit :: proc(d: ^Desk, offer: ui.Client_Offer, revision: u64, img: render.Client_Image,
               bytes: []u8, frame: protocol.Frame_Id) -> (render.Output_Ticket,bool) {
	if _,ok := render.visible_end(img,offer.size,u64(len(bytes))); !ok || !open_scene(d) { return {},false }
	if disputed(d) { return {},false }
	if !d.mirrored {
		assert(d.slot == d.live && d.slot_frame == d.live_frame)
		mirror(d,false)
		d.mirrored = true
	}
	read := fresh_grant(d)
	if !ui.take_submission(&d.turn,offer,revision,&d.writer,frame,read) { return {},false }
	view := place(d,offer)
	assert(render.copy_client(clear_slot(d,view),offer.size,img,bytes))
	assert(protocol.finish_frame_read(&d.writer,frame,read))
	d.slot_frame = frame
	ticket := stage(d,view)
	assert(ui.arm_submission(&d.turn,frame,ticket.frame))
	d.flight.frame = frame
	d.accepted += 1
	return ticket,true
}

// A complete picture from retained content. The client is not consulted.
// This is also the only way to correct a picture that should not be there.
redraw :: proc(d: ^Desk) -> (render.Output_Ticket,bool) {
	if !open_scene(d) { return {},false }
	if d.slot != d.live || d.slot_frame != d.live_frame {
		clear_slot(d,d.live)
		d.slot_frame = d.live_frame
		if d.live != {} { mirror(d,true) }
	}
	ticket := stage(d,d.live)
	if d.turn.correction && d.steps.arm != nil {
		assert(d.steps.arm(&d.turn,ticket.frame,EPOCH))
		d.flight.corrects = d.turn.confirmed.window
	}
	return ticket,true
}

// The only place a device answer is consumed. The output pair accepts one
// exact ticket once. Everything else follows from what became visible.
settle :: proc(d: ^Desk, ticket: render.Output_Ticket, result: Outcome) -> bool {
	shown := result == .Shown
	if result == .Uncertain || !render.finish_output(&d.pair,ticket,shown) { return false }
	f := d.flight
	d.flight = {}
	if shown {
		// open_scene prevents any change to the staged slot until settlement.
		d.shown_frame = d.slot_frame
		d.switched += 1
		appeared(d,f.app,f.order)
	}
	current := d.turn.confirmed.window
	if f.frame != {} {
		mine := f.app.offer.window == current
		turn := &d.turn if mine else &d.retired
		assert(ui.settle_submission(turn,f.frame,ticket.frame,shown,&d.writer))
		if !mine { d.retired = {} }
		else if shown && !turn.correction { d.live,d.mirrored,d.live_frame = f.app,false,f.frame }
	} else if f.corrects != {} && f.corrects == current {
		assert(d.steps.settle(&d.turn,ticket.frame,shown))
	}
	return true
}

// Presses sampled up to this moment were aimed at the previous picture.
// Only the window that changed carries the record. A terminal that was in
// view all along keeps its earlier presses.
appeared :: proc(d: ^Desk, app: View, order: ui.Window_Order) {
	if d.shown != app {
		ui.retire_place(&d.cursor,APP,d.shown.area,tick(d))
	}
	if d.order != order {
		ui.retire_order(&d.cursor,d.order,order,tick(d))
		d.order = order
	}
	d.shown = app
}

Owner :: enum { None, Left, Right, App }
Target :: struct {
	owner: Owner,
	local: ui.Point,
	mapping: u64,
	frame: bool,
}

// Everything the resolver may know, in one scene. Names and kinds come
// from the same records. A picture whose window has gone, or is in doubt,
// has no name. It still covers whatever is underneath.
confirmed_scene :: proc(d: ^Desk, surfaces: ^[OWNERS]ui.Surface) -> ui.Hit_Scene(OWNERS) {
	surfaces^ = {d.terminals[0],d.terminals[1],{area=d.shown.area,visible=d.shown != {}}}
	scene := ui.Hit_Scene(OWNERS){surfaces=surfaces[:],floating=true,order=d.order,layouts={21,22,0}}
	for key,i in d.members.records[:APP] { scene.windows.ids[i],scene.owners[i] = key.id,key.owner }
	if d.flight != {} { scene.reordering,scene.next = d.flight.order != d.order,d.flight.order }
	settled := !disputed(d) && (d.flight == {} || d.flight.app == d.shown)
	key := d.members.records[APP]
	if !settled {
		scene.disputed[4*APP],scene.disputed[4*APP+1],scene.disputed[4*APP+2] = d.shown.area,d.live.area,d.flight.app.area
	} else if d.shown.offer.window == key {
		scene.windows.ids[APP],scene.owners[APP],scene.layouts[APP] = key.id,key.owner,d.shown.offer.proposal
	}
	return scene
}

// The only call to the production resolver. One question gets one answer
// from one scene and one cursor history, whoever owns the pixels.
resolve :: proc(d: ^Desk, q: ^ui.Point_Question, a: ^Reply) -> bool {
	surfaces: [OWNERS]ui.Surface
	scene := confirmed_scene(d,&surfaces)
	d.resolved += 1
	return ui.resolve_points(&d.cursor,SCREEN,&scene,1,q,a)
}

// Simulated display. The cursor becomes visible where the scene last put
// it, in the shape that the picture under it calls for.
show_cursor :: proc(d: ^Desk) {
	surfaces: [OWNERS]ui.Surface
	scene := confirmed_scene(d,&surfaces)
	at := d.cursor.last.pixel
	ui.scene_hover(&d.cursor,&scene,at,ui.grid_hit(&scene,at))
	d.cursor.shown,d.cursor.pending = d.cursor.last,{}
}

// Simulated receiver. It trusts its own window records, not the reply, and
// finds the owner there before looking at any terminal.
receive :: proc(d: ^Desk, r: ui.Point_Result, a: ^Reply) -> Target {
	if r.slot == 0 { assert(r.hit == {}); return {} }
	key,ok := ui.bound_hit(&d.members,r,a)
	assert(ok)
	owner := Owner.App if key.owner == .Application else Owner(r.slot)
	return {owner,r.hit.local,r.hit.mapping,r.hit.frame}
}

// Move to the pixel, let the cursor appear there, then press.
press :: proc(d: ^Desk, x,y: u32, time: u64) -> Target {
	q := ui.Point_Question{version=ui.POINT_VERSION,absolute=1,ticket=1,count=2}
	extent := SCREEN
	for value,i in ([2]u32{x,y}) {
		last := extent[i]-1
		q.samples[i] = {time_ns=time,change={3,u16(i),(value*32767+last/2)/last}}
	}
	a: Reply
	assert(resolve(d,&q,&a) && d.cursor.last.pixel == {x,y})
	show_cursor(d)
	q.count,q.ticket = 1,2
	q.samples = {}
	q.samples[0] = {time_ns=time,change={1,protocol.POINTER_LEFT,1}}
	assert(resolve(d,&q,&a) && a.results[0].pixel == {x,y})
	return receive(d,a.results[0],&a)
}
