#+build freestanding
package field

import "os:abi"
import rt "os:native"
import "os:protocol"

EDITION :: #config(FIELD_EDITION,1)
#assert(EDITION == 1 || EDITION == 2)

Pad :: struct {
	body: Window,
	ui: rt.Window,
	dirty, changed, guarded, checked, cancelled: bool,
	closing: u64,
	notice: string,
	file: int,
	identity: protocol.Window_File,
}

draw :: proc "contextless" (p: ^Pad) -> int {
	w := &p.ui
	addr := rt.invoke(abi.BUFFER_SELF,protocol.CLIENT_PAGES)
	if addr <= 0 { return addr }
	// Exercise padded rows, a nonzero prefix and an exact final byte.
	// At the maximum every byte belongs to the picture.
	size := w.event.size
	width,height := int(size[0]),int(size[1])
	stride := min(width+3,960)
	prefix := 1 if stride*height < protocol.CLIENT_BYTES/3 else 0
	buffer := (cast(^[protocol.CLIENT_BYTES/3]RGB)uintptr(addr))[:]
	for &pixel in buffer { pixel = {} }
	c := Canvas{width,height,stride,buffer[prefix:]}
	if paint(&p.body,c) != .OK { return abi.INVALID }
	label := p.notice
	if p.closing != 0 {
		label = "Discard? Y yes / Esc stay" if p.dirty else "Key cancelled. Y close/Esc stay"
	}
	else if w.event.interrupted != 0 { label = "Input lost. Select again" }
	else if label == "" && p.dirty { label = "Modified" }
	edition := "One" if EDITION == 1 else "Two"
	bg := RGB{224,241,232} if p.body.focused else RGB{235,237,237}
	for ch,i in transmute([]u8)edition {
		glyph(c,width-PAD-3*CW+i*CW,height-BAR+(BAR-CH)/2,ch,TEAL,bg)
	}
	for ch,i in transmute([]u8)label {
		if PAD+(13+i)*CW > width-PAD-4*CW { break }
		glyph(c,PAD+(12+i)*CW,height-BAR+(BAR-CH)/2,ch,INK,bg)
	}
	// Small asymmetric marks make row orientation and exposure testable.
	c.pixels[0],c.pixels[width-1] = {17,83,211},{211,83,17}
	c.pixels[(height-1)*stride],c.pixels[(height-1)*stride+width-1] = TEAL,INK
	end := prefix+(height-1)*stride+width
	when CHECK_SCOPE {
		if w.sequence == 0 { check_previous(w,u64(3*prefix),u64(3*stride),u64(3*end)) }
	}
	return rt.submit_window(w,u64(3*prefix),u64(3*stride),u64(3*end))
}

input :: proc "contextless" (p: ^Pad,key: u8) -> Result {
	w := &p.body
	switch key {
	case 1: return edit(w,.Home)
	case 2: return edit(w,.Left)
	case 4: return edit(w,.Delete)
	case 5: return edit(w,.End)
	case 6: return edit(w,.Right)
	case 8: return edit(w,.Backspace)
	case 13: return edit(w,.Enter)
	case protocol.KEY_UP: return edit(w,.Up)
	case protocol.KEY_DOWN: return edit(w,.Down)
	}
	if key < 32 || key > 126 { return .Unsupported }
	b := [1]u8{key}
	return edit(w,.Insert,string(b[:]))
}

turn :: proc "contextless" (p: ^Pad) -> int {
	w := &p.ui
	previous := w.event
	if rc := rt.next_window(w); rc != 0 { return rc }
	paused := previous.proposal == 0
	if paused { p.guarded = rt.enable_previews(w,&p.checked) }
	when CHECK_SCOPE {
		if previous.proposal == 0 && w.event.size == {800,512} { check_submission(w) }
		if w.event.active != 0 && previous.active == 0 && previous.presented != 0 {
			// A real confirmed body must survive an out-of-offer frame.
			oversize := w^
			oversize.event.size = {961,576}
			if rt.submit_window(&oversize,0,2883,protocol.CLIENT_BYTES) != abi.CANCELLED { rt.exit(57) }
			paused = true
		}
	}
	e := w.event
	// A close arriving during a pause must still ask about cancelled
	// input even when the save left the document clean.
	if p.cancelled && e.close != 0 { e.interrupted = 1 }
	p.cancelled = false
	focus(&p.body,e.active == 1)
	if e.proposal != previous.proposal || e.active != previous.active || e.interrupted != previous.interrupted ||
	   e.close != previous.close || e.settled > previous.settled && e.settled != e.presented { p.changed = true }
	if e.document != previous.document {
		p.notice,p.changed = receive_file(p),true
		paused = true
	}
	for i in 0..=int(e.count) {
		if paused && (i < int(e.count) || e.click != 0 && i == int(e.click_at)) {
			if !rt.resume_window_input(w) {
				p.cancelled,e.interrupted = true,1
				break
			}
			paused = false
		}
		if e.click != 0 && i == int(e.click_at) && e.interrupted == 0 && p.closing == 0 && e.proposal == previous.proposal {
			place_caret(&p.body,int(e.size[0]),int(e.size[1]),int(e.point[0]),int(e.point[1]))
			p.changed = true
		}
		if i == int(e.count) { break }
		key := e.keys[i]
		if p.closing != 0 {
			if key == protocol.KEY_ESCAPE || key == 'y' || key == 'Y' {
				discard := key != protocol.KEY_ESCAPE
				if rc := rt.answer_close(w,discard); rc != 0 { return rc }
				if discard { rt.exit(0) }
				p.closing,e.close,p.changed = 0,0,true
				break
			}
			continue
		}
		if key == protocol.KEY_CTRL_S {
			p.notice,p.changed = save(p),true
			paused = true
			continue
		}
		before := p.body
		p.notice = ""
		if input(p,key) == .Full { p.notice = "Full at 256 bytes" }
		if before.bytes != p.body.bytes { p.dirty = true }
		p.changed = true
	}
	if p.closing == 0 && e.close != 0 {
		// A close can retire unread typing while the save is blocked.
		// Do not silently exit on the now clean submitted snapshot.
		if !p.dirty && e.interrupted == 0 {
			if rc := rt.answer_close(w,true); rc != 0 { return rc }
			rt.exit(0)
		}
		p.closing = e.close
	}
	if p.changed && w.sequence == e.settled {
		rc := draw(p)
		if rc == 0 { p.changed = false }
		else if rc != abi.WOULD_BLOCK && rc != abi.CANCELLED { return rc }
	}
	return 0
}

@(export)
user_main :: proc "c" () -> ! {
	if rt.startup().version != abi.VERSION || rt.startup().display != {} { rt.exit(1) }
	count := 0
	for &grant in rt.startup().grants {
		if grant.length == 0 { continue }
		if string(grant.bytes[:grant.length]) != protocol.WINDOW_LINK { rt.exit(2) }
		count += 1
	}
	if count != 1 { rt.exit(3) }
	p: Pad
	start(&p.body)
	for {
		if rc := rt.connect_window(&p.ui,protocol.WINDOW_EDIT); rc != 0 { rt.exit(rc) }
		when CHECK_SCOPE { check_start(&p.ui); p.notice = "Window only" }
		p.changed = true
		p.closing,p.cancelled = 0,false
		for {
			rc := turn(&p)
			if rc == abi.CLOSED {
				if p.file > 0 { release_file(&p); p.notice = "Access ended. Choose again" }
				break
			}
			if rc != 0 { rt.exit(rc) }
		}
	}
}
