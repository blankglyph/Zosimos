#+build !freestanding
package notepad

import "core:testing"
import "base:runtime"
import "os:protocol"
import ui "os:controls"
import sel "os:selection"

@(test)
one_action :: proc(t: ^testing.T) {
	for target in ([]Control{.Button,.Item,.Body}) {
		m := Editor{access=.Edit,dirty=true}
		start: bool
		switch target {
		case .Button:
			held: Press
			v := View{sequence=3,size=protocol.CLIENT_MIN,enabled=true}
			q := protocol.Window_Point{view=3,position={180,20},kind=.Down}
			testing.expect(t,!point(&m,&held,v,q,true))
			q.kind = .Up
			start = point(&m,&held,v,q,true)
			testing.expect(t,!point(&m,&held,v,q,true))
		case .Item:
			testing.expect(t,!key(&m,protocol.KEY_TAB,true) && m.focus == .File)
			testing.expect(t,!key(&m,13,true) && m.focus == .Item)
			start = key(&m,13,true)
		case .Body: start = key(&m,protocol.KEY_CTRL_S,true)
		case .File,.Stay,.Discard,.New,.Open,.Copy,.Save_Answer,.Back,.More: testing.expect(t,false)
		}
		testing.expect(t,start && m.saving && !can_save(&m) && status(&m) == "Saving...")
		testing.expect(t,!key(&m,protocol.KEY_CTRL_S,true))
		testing.expect(t,!activate(&m,.Button) && m.focus == .Body)
	}
}

@(test)
visible_action :: proc(t: ^testing.T) {
	e := protocol.Window_Event{active=1,presented=3}
	v := View{sequence=3,active=true,selection=1,revision=2,size=protocol.CLIENT_MIN,access=.Edit}
	testing.expect(t,matches(&e,v,v,3))
	for sample in ([]u64{0,2,4}) { testing.expect(t,!matches(&e,v,v,sample)) }
	for i in 0..<6 {
		live := v
		switch i {
		case 0: live.selection += 1
		case 1: live.revision += 1
		case 2: live.closing += 1
		case 3: live.access = .Read
		case 4: live.focus = .Item
		case 5: live.enabled = true
		}
		testing.expect(t,!matches(&e,v,live,3))
		testing.expect(t,matches(&e,v,live,3,true) == (i >= 4))
	}
	m := Editor{access=.Edit,dirty=true}
	for i in 0..<4 {
		held: Press
		q := protocol.Window_Point{view=3,position={180,20},kind=.Down}
		testing.expect(t,!point(&m,&held,v,q,true))
		q.kind = .Up
		switch i {
		case 0: q.view += 1
		case 1: q.position[0] = 40
		case 2: q.outside = 1
		case 3: e.interrupted = 1
		}
		testing.expect(t,!point(&m,&held,v,q,matches(&e,v,v,q.view)))
		testing.expect(t,held == {} && !m.saving && can_save(&m))
	}
}

@(test)
selection_and_limits :: proc(t: ^testing.T) {
	data: [257]u8
	for &b in data { b = 'a' }
	_,ok := decode(data[:])
	testing.expect(t,!ok)
	data[0] = 128
	_,ok = decode(data[:2])
	testing.expect(t,!ok)
	data[0] = '\n'
	body,valid := decode(data[:256])
	testing.expect(t,valid)
	for access in ([]Access{.Read,.None}) {
		m := Editor{text=body,base=body,access=access}
		edit_key(&m,8)
		testing.expect(t,!key(&m,protocol.KEY_CTRL_S,true) && m.text == body && !m.dirty)
	}
	log: History
	log.entries.allocator = context.allocator
	defer delete(log.entries)
	m := Editor{history=&log,text=body,base=body,access=.Edit,place={anchor=body.caret}}
	edit_key(&m,'x')
	testing.expect(t,m.text == body && status(&m) == "Full at 256 bytes")
	edit_key(&m,8)
	testing.expect(t,can_save(&m))
	edit_key(&m,'a')
	testing.expect(t,!can_save(&m) && !m.dirty)
	edit_key(&m,1)
	testing.expect(t,m.text.caret == 1)
	edit_key(&m,4)
	edit_key(&m,13)
	testing.expect(t,m.text.bytes[1] == '\n' && can_save(&m))
	m.closing,m.failed = 1,true
	testing.expect(t,!activate(&m,.Button) && status(&m) == "Save failed. Y discard / Esc stay")
	m.uncertain = true
	testing.expect(t,status(&m) == "Save unconfirmed. Y discard / Esc stay")
}

@(test)
repeat_paint :: proc(t: ^testing.T) {
	log: History
	log.entries.allocator = context.allocator
	defer delete(log.entries)
	m := Editor{history=&log,access=.Edit}
	for i in 0..<256 { edit_key(&m,13) }
	pixels := make([]RGB,640*384+2)
	defer delete(pixels)
	pixels[0],pixels[len(pixels)-1] = LINE,LINE
	c := Canvas{640,384,pixels[1:len(pixels)-1]}
	before := m
	for i in 0..<3 { paint(c,&m,true) }
	testing.expect(t,before == m && can_save(&m))
	testing.expect(t,key(&m,protocol.KEY_CTRL_S,true))
	before = m
	for i in 0..<3 { paint(c,&m,true) }
	testing.expect(t,before == m && m.saving)
	testing.expect(t,pixels[0] == LINE && pixels[len(pixels)-1] == LINE)
}

@(test)
commands_are_not_text :: proc(t: ^testing.T) {
	log: History
	log.entries.allocator = context.allocator
	defer delete(log.entries)
	m := Editor{history=&log,access=.Edit}
	for k in ' '..='~' {
		testing.expect(t,!key(&m,u8(k),true,protocol.KEY_CONTROL))
		testing.expect(t,!key(&m,u8(k),true,protocol.KEY_CONTROL|protocol.KEY_SHIFT))
	}
	testing.expect(t,!m.dirty && m.text == {} && !m.saving)
	testing.expect(t,!key(&m,'C',true,protocol.KEY_SHIFT) && m.text.bytes[0]=='C')
	testing.expect(t,key(&m,protocol.KEY_CTRL_S,true,protocol.KEY_CONTROL))
}

@(test)
space_stays_on_control :: proc(t: ^testing.T) {
	for target in ([]Control{.File,.Button,.Item}) {
		log: History
		log.entries.allocator = context.allocator
		defer delete(log.entries)
		m := Editor{history=&log,access=.Edit,focus=target}
		edit_key(&m,'a')
		testing.expect(t,key(&m,' ',true) == (target != .File))
		expected := Control.Button
		if target == .File { expected = .Item }
		if target == .Item { expected = .File }
		testing.expect(t,m.focus == expected)
		m.saving = false
		for i in 0..<12 { testing.expect(t,!key(&m,' ',false,0,false)) }
		testing.expect(t,m.focus == expected && m.text.length == 1)
		testing.expect(t,!key(&m,protocol.KEY_ESCAPE,true))
		for i in 0..<3 { testing.expect(t,!key(&m,' ',i == 0)) }
		testing.expect(t,m.text.length == 4 && m.text.bytes[3] == ' ')
	}
}

@(test)
click_during_space :: proc(t: ^testing.T) {
	for target in ([]Control{.File,.Button,.Item}) {
		for valid in ([]bool{false,true}) {
			log: History
			log.entries.allocator = context.allocator
			defer delete(log.entries)
			m := Editor{history=&log,access=.Edit,focus=target}
			edit_key(&m,'a')
			testing.expect(t,key(&m,' ',valid,0,valid) == (valid && target != .File))
			v := View{sequence=8,focus=m.focus,size=protocol.CLIENT_MIN}
			q := protocol.Window_Point{view=8,position={310,120},kind=.Down}
			h: Press
			testing.expect(t,!point(&m,&h,v,q,true))
			q.kind = .Up
			testing.expect(t,!point(&m,&h,v,q,true) && m.focus == .Body)
			for i in 0..<12 { testing.expect(t,!key(&m,' ',false,0,false)) }
			testing.expect(t,m.text.length == 1)
			// A fresh press or intervening key permits ordinary repeat.
			if valid { testing.expect(t,!key(&m,' ',true,0,true)) }
			else { testing.expect(t,!key(&m,'b',false,0,false)) }
			for i in 0..<3 { testing.expect(t,!key(&m,' ',false,0,false)) }
			testing.expect(t,m.text.length == 5 && m.text.bytes[4]==' ')
		}
	}
}

@(test)
resize_and_replace :: proc(t: ^testing.T) {
	log: History
	log.entries.allocator = context.allocator
	defer delete(log.entries)
	m := Editor{history=&log,access=.Edit,width=800,height=512}
	for i in 0..<150 { edit_key(&m,'x') }
	edit_key(&m,2,true)
	m.focus = .Button
	first := describe(m.width,m.height,m.focus,true,false,false,true)
	resize_view(&m,640,384)
	next := describe(m.width,m.height,m.focus,true,false,false,true)
	testing.expect(t,ui.find(&first,id(.Button)).box.x != ui.find(&next,id(.Button)).box.x)
	testing.expect(t,m.place.anchor==150 && m.text.caret==149 && m.focus==.Button)
	old := m.text
	m.drag = {true,90,{anchor=5,first=10}}
	m.last.time_ns = 33
	new_doc,ok := decode([]u8{'n','e','w'})
	open_text(&m,new_doc,.Read)
	cancel(&m)
	testing.expect(t,ok && m.text==new_doc && m.text!=old && m.focus==.Body && m.place==ui.Selection{anchor=3})
	testing.expect(t,m.last=={} && m.drag=={} && m.width==640 && m.height==384)
}

@(test)
scratch_failure_and_rebuild :: proc(t: ^testing.T) {
	log: History
	log.entries.allocator = context.allocator
	defer delete(log.entries)
	m := Editor{history=&log,access=.Edit,width=640,height=384}
	for i in 0..<18 { edit_key(&m,13) }
	edit_key(&m,protocol.KEY_UP,true)
	before := m
	pixels := make([]RGB,640*384)
	defer delete(pixels)
	copy_of_pixels := make([]RGB,len(pixels))
	defer delete(copy_of_pixels)
	c := Canvas{640,384,pixels}
	f := describe(640,384,m.focus,true,false,false,true)
	scratch: Positions
	testing.expect(t,draw_controls(c,&m,true,&f,scratch[:]))
	copy(copy_of_pixels,pixels)
	scratch = {}
	testing.expect(t,!draw_controls(c,&m,true,&f,scratch[:2]))
	testing.expect(t,m==before && m.dirty && m.place.first>0 && !m.saving)
	visible := View{failed=true,sequence=1,active=true}
	event := protocol.Window_Event{active=1,presented=1}
	testing.expect(t,!matches(&event,visible,visible,1) && !matches(&event,visible,visible,1,true))
	testing.expect(t,paint(c,&m,true) && m==before)
	equal := true
	for pixel,i in pixels { if pixel != copy_of_pixels[i] { equal = false } }
	testing.expect(t,equal)
}

@(test)
same_bounds_new_action :: proc(t: ^testing.T) {
	log: History
	log.entries.allocator = context.allocator
	defer delete(log.entries)
	m := Editor{history=&log,access=.Edit,width=800,height=512}
	edit_key(&m,'z')
	v := View{active=true,sequence=42,size={800,512},enabled=true,draft_dirty=true}
	p := protocol.Window_Point{kind=.Down,view=42,position={730,30}}
	h: Press
	testing.expect(t,clicked(&m,&h,v,p,true)==0 && h.key==id(.Button))
	m.focus,m.closing = .Stay,1
	p.kind = .Up
	testing.expect(t,clicked(&m,&h,v,p,true)==0 && h=={})
	v.focus,v.closing,v.enabled = .Stay,1,false
	testing.expect(t,clicked(&m,&h,v,p,true)==0)
	p.kind = .Down
	testing.expect(t,clicked(&m,&h,v,p,true)==0)
	p.kind = .Up
	testing.expect(t,clicked(&m,&h,v,p,true)==id(.Discard))
	testing.expect(t,clicked(&m,&h,v,p,true)==0 && !m.saving && m.dirty)
}

@(test)
text_press_after_caret_change :: proc(t: ^testing.T) {
	e := protocol.Window_Event{active=1,presented=12}
	v := View{sequence=12,active=true,size={800,512},draft={length=8,caret=8},place={anchor=8}}
	q := protocol.Window_Point{kind=.Down,view=12,position={50,88}}
	for i in 0..<10 {
		live,p := v,q
		live.draft.caret,live.place.anchor = 2,2
		switch i {
		case 1: live.draft.bytes[0] = 'x'
		case 2: live.place.first = 1
		case 3: live.selection += 1
		case 4: live.epoch += 1
		case 5: live.closing += 1
		case 6: p.position = {730,30}
		case 7: p.view -= 1
		case 8: live.size[0] = 640
		case 9: p.view = 0
		}
		testing.expect(t,matches_point(&e,v,live,p) == (i==0))
		testing.expect(t,!matches(&e,v,live,p.view))
	}
}

@(test)
review_controls_and_identity :: proc(t: ^testing.T) {
	m := Editor{width=640,height=384,access=.Edit,dirty=true,focus=.Stay,change=sel.review(.Open,19)}
	for i in 0..<255 { m.next.bytes[i] = ' ' }
	m.next.count = 255
	testing.expect(t,review_pages(&m)==29)
	m.page = 28
	pixels := make([]RGB,640*384)
	defer delete(pixels)
	testing.expect(t,paint({640,384,pixels},&m,true))
	f := description(&m,640,384)
	testing.expect(t,!f.failed && f.count==5 && ui.next(&f,id(.Stay),true)==id(.More))
	for item in f.items[:f.count] {
		b := item.box
		testing.expect(t,b.x>=0 && b.y>=0 && b.x+b.w<=640 && b.y+b.h<=336)
		testing.expect(t,ui.hit(&f,b.x+b.w/2,b.y+b.h/2)==item)
	}
	shown := View{sequence=4,active=true,change=m.change,focus=m.focus,page=m.page,size={640,384}}
	e := protocol.Window_Event{active=1,presented=4}
	testing.expect(t,matches(&e,shown,shown,4))
	for i in 0..<5 {
		live := shown
		switch i {
		case 0: live.page = 1
		case 1: live.change.serial += 1
		case 2: live.change.intent = .New
		case 3: live.copy_only = true
		case 4: live.focus = .Discard
		}
		testing.expect(t,!matches(&e,shown,live,4))
	}
}

@(test)
discard_repeat_after_switch :: proc(t: ^testing.T) {
	h: History
	h.entries.allocator = context.allocator
	defer delete(h.entries)
	m := Editor{history=&h,control_key=control_key('Y')}
	open_text(&m,{},.Untitled)
	key(&m,'y',false,0,false)
	key(&m,'Y',false,protocol.KEY_SHIFT,false)
	testing.expect(t,!m.dirty && m.text == {})
	key(&m,'y',true)
	testing.expect(t,m.dirty && m.text.length==1 && m.text.bytes[0]=='y')
}

@(test)
fresh_document_input :: proc(t: ^testing.T) {
	// Sequence 7 may still be in flight at the boundary. Even when
	// presented later it belongs to the outgoing document.
	e := protocol.Window_Event{active=1,presented=7}
	b := Key_Boundary{7,true}
	testing.expect(t,!accept_keys(&b,&e,7,7))
	e.presented = 8
	testing.expect(t,!accept_keys(&b,&e,0,8) && !accept_keys(&b,&e,7,8))
	testing.expect(t,!accept_keys(&b,&e,8,7))
	e.active = 0
	testing.expect(t,!accept_keys(&b,&e,8,8))
	e.active,e.interrupted = 1,1
	testing.expect(t,!accept_keys(&b,&e,8,8) && b.waiting)
	e.interrupted = 0
	testing.expect(t,accept_keys(&b,&e,8,8) && !b.waiting)
	e.presented = 9
	testing.expect(t,accept_keys(&b,&e,0,9))
}

@(test)
refused_during_check :: proc(t: ^testing.T) {
	h: History
	h.entries.allocator = runtime.nil_allocator()
	m := Editor{history=&h,access=.Edit,text={length=256,caret=256},place={anchor=256},saving=true,checking=true}
	key(&m,'x',true)
	testing.expect(t,m.refused == .Limit && status(&m) == "Checking save. Full at 256 bytes")
	testing.expect(t,m.text.caret == 256 && m.place.anchor == 256 && h.used == 0)
	key(&m,8,true)
	testing.expect(t,m.refused == .Memory && status(&m) == "Checking save. Free memory and retry edit")
	testing.expect(t,m.text.caret == 256 && m.place.anchor == 256 && h.used == 0)
	h.entries.allocator = context.allocator
	defer delete(h.entries)
	key(&m,8,true)
	testing.expect(t,m.refused == .None && m.text.length == 255 && status(&m) == "Checking save...")
}

@(test)
after_confirmation_before_switch :: proc(t: ^testing.T) {
	h: History
	h.entries.allocator = runtime.nil_allocator()
	for n in ([2]int{1,256}) {
		m := Editor{access=.Edit,history=&h}
		doc := Text{length=n,caret=n}
		open_text(&m,doc,.Edit)
		m.change = sel.review(.Open,11)
		sel.saving(&m.change)
		testing.expect(t,can_continue(&m))
		sel.confirm(&m.change,true)
		testing.expect(t,sel.pending(m.change,11))
		key(&m,'b',false,0,false)
		testing.expect(t,!m.dirty && same_text(&m.text,&m.base) && !can_continue(&m))
		testing.expect(t,m.refused == (.Memory if n==1 else .Limit))
	}
}
