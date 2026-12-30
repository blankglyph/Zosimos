#+build !freestanding
package notepad

import "core:testing"
import "os:protocol"

@(test)
one_action :: proc(t: ^testing.T) {
	for target in ([]Control{.Button,.Item,.Body}) {
		m := Editor{access=.Edit,dirty=true}
		start: bool
		switch target {
		case .Button:
			held: Press
			v := View{sequence=3,size=protocol.CLIENT_MIN}
			q := protocol.Window_Point{view=3,position={580,20},kind=.Down}
			testing.expect(t,!point(&m,&held,v,q,true))
			q.kind = .Up
			start = point(&m,&held,v,q,true)
			testing.expect(t,!point(&m,&held,v,q,true))
		case .Item:
			testing.expect(t,!key(&m,protocol.KEY_TAB,true) && m.focus == .File)
			testing.expect(t,!key(&m,13,true) && m.focus == .Item)
			start = key(&m,13,true)
		case .Body: start = key(&m,protocol.KEY_CTRL_S,true)
		case .File: testing.expect(t,false)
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
		q := protocol.Window_Point{view=3,position={580,20},kind=.Down}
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
	m := Editor{text=body,base=body,access=.Edit}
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
	m := Editor{access=.Edit}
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
	m := Editor{access=.Edit}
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
		m := Editor{access=.Edit,focus=target}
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
			m := Editor{access=.Edit,focus=target}
			edit_key(&m,'a')
			testing.expect(t,key(&m,' ',valid,0,valid) == (valid && target != .File))
			v := View{sequence=8,focus=m.focus,size=protocol.CLIENT_MIN}
			q := protocol.Window_Point{view=8,position={170,120},kind=.Down}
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
