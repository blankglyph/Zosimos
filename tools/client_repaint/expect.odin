// What a person should see and be able to click, written down separately
// from the code that composes and targets. Rectangles here are literal
// numbers. Sources are painted into storage no production helper touches.
package client_repaint

import "core:log"
import "core:testing"
import "os:abi"
import "os:protocol"
import term "os:terminal"
import ui "../../user/compositor"
import client "../../examples/field"

#assert(client.RGB == protocol.RGB)

Picture :: struct {
	name: string,
	body: []RGB, // tight application content, nil without an application
	width,height: int,
	left,right: []RGB, // 660 x 344 terminals
}

// Front to back, one pixel at a time. The application content starts 4
// pixels in and 40 down from its frame at (400,150).
pixel :: proc(p: ^Picture, x,y: int) -> RGB {
	if p.body != nil {
		u,v := x-404,y-190
		if u >= 0 && v >= 0 && u < p.width && v < p.height { return p.body[v*p.width+u] }
		right,bottom := 408+p.width,194+p.height
		if x >= 400 && y >= 150 && x < right && y < bottom {
			if x >= right-36 && x < right-8 && y >= 156 && y < 184 { return {255,190,82} }
			if x >= 404 && x < right-4 && y >= 154 && y < 190 { return {104,221,207} }
			return {44,60,80}
		}
	}
	if x >= 700 && x < 1360 && y >= 560 && y < 904 { return p.left[(y-560)*660+x-700] }
	if x >= 1100 && x < 1760 && y >= 300 && y < 644 { return p.right[(y-300)*660+x-1100] }
	return {14,21,32}
}

same_picture :: proc(front: []RGB, p: ^Picture) -> (int,int,bool) {
	for y in 0..<1080 {
		for x in 0..<1920 {
			if front[y*1920+x] != pixel(p,x,y) { return x,y,false }
		}
	}
	return 0,0,true
}

// The five places a person might press.
//   body   application in every picture, at a different size
//   upper  application in the wide picture, right terminal otherwise
//   lower  application in the wide picture, left terminal otherwise
//   peers  parts of each terminal no application picture ever covers
Targets :: struct { body,upper,lower: Owner, peers: bool, mapping: u64 }

aim :: proc(t: ^testing.T, d: ^Desk, want: Targets, time: u64, loc := #caller_location) {
	Spot :: struct { x,y: u32, owner: Owner, local,inside: ui.Point, mapping: u64 }
	spots := [5]Spot{
		{600,400,want.body,{},{200,250},0},
		{1300,420,want.upper,{200,120},{900,270},22},
		{1250,690,want.lower,{550,130},{850,540},21},
		{1600,500,.Right if want.peers else .None,{500,200},{},22},
		{900,850,.Left if want.peers else .None,{200,290},{},21},
	}
	for s in spots {
		got := press(d,s.x,s.y,time)
		wanted := Target{}
		if s.owner == .App { wanted = {.App,s.inside,want.mapping,false} }
		else if s.owner != .None { wanted = {s.owner,s.local,s.mapping,false} }
		testing.expectf(t,got == wanted,"press at (%d,%d) gave %v, expected %v",s.x,s.y,got,wanted,loc=loc)
	}
}

// Would the controller take the frame the client has already submitted?
// Ask the window's own state first, on copies so that looking changes
// nothing. The scene can still hold back what the window would allow.
takes_next :: proc(d: ^Desk) -> string {
	turn,lease := d.turn,d.writer
	if lease.phase != .Submitted { return "nothing waiting" }
	if !ui.take_submission(&turn,turn.wanted,turn.last_revision+1,&lease,lease.id,999) { return "window refuses" }
	return "scene holds" if d.flight != {} || disputed(d) else "accepted"
}

// Every checkpoint compares the whole screen, five presses and the fate
// of the next submission. The log line is the table in the handoff.
look :: proc(t: ^testing.T, d: ^Desk, event: string, p: ^Picture, want: Targets, next: string, loc := #caller_location) {
	x,y,ok := same_picture(d.pair.front,p)
	testing.expectf(t,ok,"%s: screen differs from %s at (%d,%d)",event,p.name,x,y,loc=loc)
	aim(t,d,want,tick(d),loc)
	got := takes_next(d)
	testing.expectf(t,got == next,"%s: next submission %s, expected %s",event,got,next,loc=loc)
	log.infof("ROW| %s | %s | %v / %v / %v / %s | %s",event,p.name,want.body,want.upper,want.lower,
	          "both peers" if want.peers else "none",got)
}

// Two real terminal documents. The painter and its write path are the
// production ones. Only the tile endpoint is replaced by a slice.
@(thread_local) canvas: ^ui.Surface
tile :: proc "contextless" (endpoint: int, m: ^abi.Message) -> int {
	r,colors,ok := protocol.decode_rect(m,{canvas.area.width,canvas.area.height})
	return 0 if ok && ui.paint(canvas,r,colors) else abi.INVALID
}

paint_terminal :: proc(s: ^ui.Surface, doc: ^term.Text_Buffer) {
	canvas = s
	view := new(term.Terminal)
	defer free(view)
	view.submit,view.source = tile,doc
	term.open_display(view,{s.area.width,s.area.height},.Inactive)
	assert(view.submit != nil)
	canvas = nil
}

PROMPT :: "zosimos> "
type_draft :: proc(doc: ^term.Text_Buffer, text: string) {
	input: term.Queue
	m := abi.Message{op=protocol.WRITE,length=len(PROMPT)}
	if doc.revision == 0 {
		w,h := term.dimensions({660,344})
		doc^ = {revision=1,columns=w,rows=h}
		copy(m.bytes[:],PROMPT)
		n,_ := term.session_request(doc,&input,&m)
		assert(n == len(PROMPT))
	}
	assert(protocol.encode_line(&m,transmute([]u8)text,len(text)))
	rc,_ := term.session_request(doc,&input,&m)
	assert(rc == 0)
}

draft :: proc(doc: ^term.Text_Buffer) -> string {
	return term.row_text(&doc.lines[doc.row])[len(PROMPT):]
}

terminal_image :: proc(doc: ^term.Text_Buffer) -> []RGB {
	s := ui.Surface{area={0,0,660,344},pixels=make([]RGB,660*344)}
	paint_terminal(&s,doc)
	return s.pixels
}

// The client's own painter on a tight canvas, away from the writer.
body_image :: proc(w: ^client.Window, width,height: int) -> []RGB {
	pixels := make([]RGB,width*height)
	assert(client.paint(w,{width,height,width,pixels}) == .OK)
	return pixels
}
