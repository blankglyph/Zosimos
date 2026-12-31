package notepad

import ui "os:controls"

Canvas :: ui.Canvas
RGB :: ui.RGB
LINE :: ui.LINE
Positions :: [len(Text{}.bytes)+1]ui.Position
Action :: enum u16 { Edit, Menu, Save, Stay, Discard }

id :: proc "contextless" (c: Control) -> u16 { return u16(c)+1 }

body :: proc "contextless" (w,h: int) -> ui.Rect {
	area := ui.Rect{0,0,w,h}
	ui.row(&area,60,0)
	return ui.row(&area,h-108,0)
}

// Only stable identifiers cross updates. At minimum width Save comes
// before the title. In the prompt Discard occupies exactly Save's box.
describe :: proc "contextless" (w,h: int, focus: Control, enabled,closing,saving,dirty: bool) -> ui.Frame {
	f: ui.Frame
	bar := ui.Rect{16,10,w-32,40}
	left := ui.column(&bar,104,24)
	right := ui.Rect{w-120,10,104,40}
	if closing {
		ui.add(&f,{id(.Stay),u16(Action.Stay),.Answer,left,"Stay",true})
		ui.add(&f,{id(.Discard),u16(Action.Discard),.Answer,right,"Discard" if dirty else "Close",!saving})
		ui.add(&f,{20,0,.Label,{bar.x,16,208,28},"Close Notepad?",false})
		return f
	}
	ui.add(&f,{id(.File),u16(Action.Menu),.Menu,left,"File v",true})
	if w <= 704 {
		right = ui.column(&bar,104,24)
		ui.add(&f,{id(.Button),u16(Action.Save),.Button,right,"Save",enabled})
	}
	ui.add(&f,{20,0,.Label,{bar.x,16,104,28},"Notepad",false})
	if w > 704 { ui.add(&f,{id(.Button),u16(Action.Save),.Button,right,"Save",enabled}) }
	ui.add(&f,{id(.Body),u16(Action.Edit),.Text,body(w,h),"Document",true})
	if focus == .Item {
		ui.add(&f,{id(.Item),u16(Action.Save),.Item,{16,54,248,52},"Save     Ctrl+S",enabled})
	}
	return f
}

form :: proc "contextless" (v: View) -> ui.Frame {
	return describe(int(v.size[0]),int(v.size[1]),v.focus,v.enabled,v.closing!=0,v.saving,v.draft_dirty)
}

// Painting does not advance the editor or consume an event. Scratch
// positions are rebuilt from source bytes and logical scroll state.
paint :: proc "contextless" (c: Canvas, m: ^Editor, active: bool) -> bool {
	f := describe(c.width,c.height,m.focus,can_save(m),m.closing!=0,m.saving,m.dirty)
	pos: Positions
	return draw_controls(c,m,active,&f,pos[:])
}

draw_controls :: proc "contextless" (c: Canvas, m: ^Editor, active: bool, f: ^ui.Frame, scratch: []ui.Position) -> bool {
	w,h := c.width,c.height
	t := &m.text
	bytes := t.bytes[:t.length]
	l,ok := ui.measure(body(w,h),bytes,m.place.first,scratch)
	ui.fill(c,{0,0,w,h},ui.PAPER)
	if f.failed || !ok {
		ui.word(c,24,24,"Layout full. Draft kept",ui.INK,ui.PAPER)
		return false
	}
	ui.fill(c,{0,0,w,60},ui.BAR)
	ui.fill(c,{0,59,w,1},ui.LINE)
	if m.closing == 0 {
		title := ui.find(f,20)
		if m.dirty { ui.word(c,title.box.x+104,16,"*",ui.FOCUS,ui.BAR) }
		ui.word(c,w-112 if w <= 704 else w-248,16,"Ctrl+S",ui.MUTED,ui.BAR)
	}
	ui.paint_text(c,l,bytes,m.place,t.caret,active && m.focus == .Body && m.closing == 0 && (m.access == .Edit || m.access == .Ended))
	ui.fill(c,{0,h-48,w,48},ui.BAR)
	ui.fill(c,{0,h-48,w,1},ui.LINE)
	ui.fill(c,{16,h-29,10,10},ui.FOCUS if m.dirty else ui.ACCENT)
	ui.word(c,40,h-38,status(m),ui.INK,ui.BAR)
	ui.paint(c,f,id(m.focus) if active else 0)
	return true
}
