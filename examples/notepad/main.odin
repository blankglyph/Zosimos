#+build freestanding
package notepad

import "os:abi"
import rt "os:native"
import "os:protocol"
import fs "os:storage"

// Link, stream, selector, current grant, pending creator, one
// overlapping adoption slot and independent save and frame replies.
#assert(abi.HANDLE_COUNT-abi.SELF-1 >= 6+2)
App :: struct {
	ui: rt.Window,
	choice: Choice,
	editor: Editor,
	file: int,
	identity: protocol.Window_File,
	snapshot: Text,
	save: fs.Selected_Save,
	deadline: int,
	shown,submitted: View,
	held: Press,
	keys: Key_Boundary,
	redraw,retry,lost: bool,
}

retire_keys :: proc "contextless" (p: ^App) {
	// A submitted frame might still show the old question or file.
	p.keys = {p.ui.sequence,true}
}

view :: proc "contextless" (p: ^App, sequence: u64) -> View {
	e,m := &p.ui.event,&p.editor
	return {sequence=sequence,epoch=e.epoch,draft=m.text,draft_dirty=m.dirty,place=m.place,proposal=e.proposal,size=e.size,active=e.active==1,
	        selection=p.identity.serial,revision=p.identity.revision,access=m.access,
	        closing=m.closing,focus=m.focus,enabled=can_save(m),saving=m.saving,message=status(m),
	        page=m.page,change=m.change,copy_only=copy_needed(m)}
}

draw :: proc "contextless" (p: ^App) -> int {
	w := &p.ui
	if !p.redraw || p.retry || w.frame > 0 || w.sequence != w.event.settled { return 0 }
	addr := rt.invoke(abi.BUFFER_SELF,protocol.CLIENT_PAGES)
	if addr <= 0 { return addr }
	pixels := (cast(^[protocol.CLIENT_BYTES/3]RGB)uintptr(addr))[:]
	width,height := int(w.event.size[0]),int(w.event.size[1])
	ready := paint({width,height,pixels},&p.editor,w.event.active == 1)
	ticket := rt.start_window_frame(w,0,u64(3*width),u64(3*width*height))
	if ticket <= 0 { return ticket }
	p.submitted,p.redraw = view(p,w.sequence+1),false
	p.submitted.failed = !ready
	return 0
}

respond :: proc "contextless" (p: ^App, accept: bool) -> int {
	if rc := rt.answer_close(&p.ui,accept); rc != 0 { return rc }
	if accept { rt.exit(0) }
	p.editor.closing,p.editor.interrupted,p.redraw = 0,false,true
	p.editor.focus,p.held = p.editor.prior,{}
	return 0
}

read_input :: proc "contextless" (p: ^App) -> int {
	w,m := &p.ui,&p.editor
	old := w.event
	d: protocol.Window_Input
	if rc := rt.try_next_window(w,&d); rc != 0 { return rc }
	e := &w.event
	if p.submitted.sequence != 0 && e.settled >= p.submitted.sequence {
		if e.presented == p.submitted.sequence { p.shown = p.submitted }
		else { p.redraw = true }
		p.submitted = {}
	}
	if old.epoch == 0 {
		checked: bool
		if !rt.enable_previews(w,&checked) || !checked { return abi.DENIED }
	}
	if old.proposal != e.proposal || old.active != e.active || old.close != e.close ||
	   old.document != e.document || old.interrupted != e.interrupted || d.cancelled != 0 {
		p.held,p.redraw = {},true
		cancel(m)
		if old.size != e.size { resize_view(m,int(e.size[0]),int(e.size[1])) }
		if e.active == 0 && menu(m.focus) { m.focus = .File }
		if (m.closing != 0 || m.change.stage == .Review) && (e.active == 0 || e.interrupted != 0) { m.focus = .Stay }
	}
	if e.interrupted != 0 {
		m.interrupted = true
		discard_choice(p)
		if p.choice.creator <= 0 { end_copy(p) }
	}
	else if e.close == 0 && e.count != 0 { m.interrupted = false }
	if m.change.stage == .Saving || m.change.stage == .Confirmed {
		if old.active == 1 && e.active == 0 { discard_choice(p) }
	}
	switched := old.document != e.document
	if switched {
		retire_keys(p)
		m.notice = receive(p)
		p.shown,p.held = {},{}
		m.focus = .Stay if m.closing != 0 || m.change.stage == .Review else .Body
	} else { picker_result(p) }
	// Never apply the previous document's queued input to a new target.
	// Pending close answers require the actual confirmed question.
	if !switched && e.active == 1 && e.interrupted == 0 {
		at := 0
		for i in 0..=int(e.count) {
			for at < int(d.count) && d.points[at].after == u8(i) {
				q := d.points[at]
				at += 1
				ok := matches_point(e,p.shown,view(p,p.shown.sequence),q)
				if e.close != 0 || m.change.stage == .Review {
					if m.closing != e.close { continue }
					if choice := clicked(m,&p.held,p.shown,q,ok); choice != 0 {
						retire_keys(p)
						return answer(p,Control(choice-1))
					}
					continue
				}
				from_control := m.focus != .Body
				dispatch_action(p,point(m,&p.held,p.shown,q,ok))
				if from_control && m.focus == .Body { retire_keys(p) }
				// A button press keeps its picture until release. A text
				// drag must show each selection change, including cancellation.
				if q.kind == .Up || m.drag.held || q.kind == .Wheel ||
				   q.kind == .Down && p.held == {} { p.redraw = true }
			}
			if i == int(e.count) { break }
			k := e.keys[i]
			ok := matches(e,p.shown,view(p,p.shown.sequence),d.key_view,k == protocol.KEY_CTRL_S)
			if m.closing != 0 || m.change.stage == .Review {
				if m.closing != e.close { continue }
				// Answers require an exact view, including the question.
				return answer_key(p,k,d.modifiers[i],matches(e,p.shown,view(p,p.shown.sequence),d.key_view))
			}
			if !accept_keys(&p.keys,e,d.key_view,p.shown.sequence) { continue }
			p.held,p.redraw = {},true
			if m.change.intent != .None && k == protocol.KEY_ESCAPE {
				discard_choice(p)
				continue
			}
			if d.modifiers[i] & protocol.KEY_CONTROL != 0 && (k == 'o' || k == 'n') {
				m.invoked,m.focus = .Open if k == 'o' else .New,.Body
				dispatch_action(p,false)
				continue
			}
			if k == protocol.KEY_SAVE_AS {
				m.invoked,m.focus = .Copy,.Body
				dispatch_action(p,false)
				continue
			}
			dispatch_action(p,key(m,k,ok,d.modifiers[i],d.key_view != 0))
		}
	}
	if e.close != 0 && m.closing == 0 {
		discard_choice(p)
		if p.choice.creator <= 0 { end_copy(p) }
		if !m.dirty && !m.saving && !m.uncertain && !m.interrupted { return respond(p,true) }
		m.prior = .Body if menu(m.focus) else m.focus
		m.closing,m.focus,p.redraw = e.close,.Stay,true
	}
	return continue_after_save(p)
}

// A writer loan and a stream read use the same server. Finish the
// former before reading. Advance storage even on a busy input turn.
turn :: proc "contextless" (p: ^App) -> int {
	w := &p.ui
	loan := w.frame
	h := [2]int{loan if loan > 0 else w.stream,p.save.tx.request}
	n := 2 if p.editor.saving && h[1] > 0 && !p.lost else 1
	ev: rt.Events
	rc: int
	if p.deadline != 0 { ev,rc = rt.wait_until(h[:n],p.deadline) }
	else { ev,rc = rt.wait_events(h[:n]) }
	if rc != 0 { return rc }
	if n == 2 {
		if rt.is_ready(&ev,h[1]) { advance(p) }
		else if ev.expired || rt.is_closed(&ev,h[1]) { p.lost,p.deadline = true,0 }
		if p.save.tx.request <= 0 { p.deadline = 0 }
	}
	if rt.is_closed(&ev,h[0]) {
		if loan > 0 { rt.close(loan); w.frame = 0 }
		return abi.CLOSED
	}
	ready := rt.is_ready(&ev,h[0])
	if ready && loan > 0 {
		rc = rt.finish_window_frame(w)
		if rc == abi.CANCELLED || rc == abi.WOULD_BLOCK || rc == abi.NO_SPACE {
			p.submitted,p.retry,p.redraw = {},true,true
		} else if rc != 0 { return rc }
	}
	if w.frame == 0 && p.editor.saving {
		if p.lost { p.lost = false; abandon(p) }
		else if p.save.tx.request <= 0 { completed(p) }
	}
	if ready && loan == 0 {
		p.retry = false
		rc = read_input(p)
		if rc != 0 && rc != abi.WOULD_BLOCK { return rc }
	}
	rc = draw(p)
	if rc == abi.CANCELLED || rc == abi.NO_SPACE || rc == abi.WOULD_BLOCK { return 0 }
	return rc
}

@(export)
user_main :: proc "c" () -> ! {
	if rt.startup().version != abi.VERSION || rt.startup().display != {} { rt.exit(1) }
	count := 0
	for &g in rt.startup().grants {
		if g.length == 0 { continue }
		if string(g.bytes[:g.length]) != protocol.WINDOW_LINK { rt.exit(2) }
		count += 1
	}
	if count != 1 { rt.exit(3) }
	p: App
	context = rt.app_context()
	history: History
	history.entries.allocator = context.allocator
	p.editor.history = &history
	for {
		if rc := rt.connect_window(&p.ui,protocol.WINDOW_EDIT); rc != 0 { rt.exit(rc) }
		p.shown,p.submitted,p.held,p.keys = {},{},{},{}
		cancel(&p.editor)
		p.editor.focus,p.editor.closing = .Body,0
		p.redraw,p.retry,p.lost = true,false,false
		for {
			rc := turn(&p)
			if rc == abi.CLOSED {
				if p.editor.saving { abandon(&p) }
				end_copy(&p)
				p.choice = {}
				p.editor.change = {}
				release(&p)
				p.editor.notice = ""
				break
			}
			if rc != 0 { rt.exit(rc) }
		}
	}
}
