package notepad

import ui "os:controls"
import sel "os:selection"

Canvas :: ui.Canvas
RGB :: ui.RGB
LINE :: ui.LINE
Positions :: [len(Text{}.bytes)+1]ui.Position
Action :: enum u16 { Edit, Menu, Save, Stay, Discard, Open, Copy, New, Back, More }

id :: proc "contextless" (c: Control) -> u16 { return u16(c)+1 }

body :: proc "contextless" (w,h: int) -> ui.Rect {
	area := ui.Rect{0,0,w,h}
	ui.row(&area,60,0)
	return ui.row(&area,h-108,0)
}

// Only stable identifiers cross updates. At minimum width Save comes
// before the title. In the prompt Discard occupies exactly Save's box.
describe :: proc "contextless" (w,h: int, focus: Control, enabled,closing,saving,dirty: bool, reviewing := false, copy_only := false, empty := false) -> ui.Frame {
	f: ui.Frame
	bar := ui.Rect{16,10,w-32,40}
	left := ui.column(&bar,104,24)
	right := ui.Rect{w-120,10,104,40}
	if closing || reviewing {
		ui.add(&f,{id(.Stay),u16(Action.Stay),.Answer,left,"Stay" if closing else "Cancel",true})
		ui.add(&f,{id(.Discard),u16(Action.Discard),.Answer,right,"Discard" if dirty || reviewing else "Close",!saving})
		if closing { ui.add(&f,{20,0,.Label,{bar.x,16,208,28},"Close Notepad?",false}) }
		if dirty || reviewing {
			button := ui.Rect{w-296,10,152,40}
			ui.add(&f,{id(.Save_Answer),u16(Action.Save),.Answer,button,"Save As" if copy_only else "Save",!saving})
		}
		if reviewing {
			ui.add(&f,{id(.Back),u16(Action.Back),.Button,{24,248,128,40},"Previous",true})
			ui.add(&f,{id(.More),u16(Action.More),.Button,{168,248,128,40},"Next",true})
		}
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
	if menu(focus) {
		ui.add(&f,{id(.Item),u16(Action.Save),.Item,{16,54,248,52},"Save     Ctrl+S",enabled})
		ui.add(&f,{id(.Copy),u16(Action.Copy),.Item,{16,106,248,52},"Save As  Ctrl+K",!saving && !empty})
		ui.add(&f,{id(.Open),u16(Action.Open),.Item,{16,158,248,52},"Open     Ctrl+O",!saving})
		ui.add(&f,{id(.New),u16(Action.New),.Item,{16,210,248,52},"New      Ctrl+N",!saving})
	}
	return f
}

form :: proc "contextless" (v: View) -> ui.Frame {
	return describe(int(v.size[0]),int(v.size[1]),v.focus,v.enabled,v.closing!=0,v.saving,v.draft_dirty,v.change.stage == .Review && v.closing == 0,v.copy_only,v.access == .None)
}

NAME_WIDTH :: 36

review_pages :: proc "contextless" (m: ^Editor) -> int {
	a,b: sel.Label
	from,_ := sel.label(&a,&m.name)
	to,_ := sel.label(&b,&m.next)
	return max(1,(max(len(from),len(to))+NAME_WIDTH-1)/NAME_WIDTH)
}

review_text :: proc "contextless" (c: Canvas,m: ^Editor) {
	ui.word(c,24,78,"Save changes before opening?" if m.change.intent == .Open else "Save changes before New?",ui.INK,ui.PAPER)
	ui.word(c,24,130,"From",ui.MUTED,ui.PAPER)
	ui.word(c,24,178,"To",ui.MUTED,ui.PAPER)
	for name,i in ([]^sel.Name{&m.name,&m.next}) {
		label: sel.Label
		text,_ := sel.label(&label,name)
		if name.count == 0 { text = "(untitled)" if i == 0 else "(new)" }
		start := min(m.page*NAME_WIDTH,len(text))
		ui.word(c,112,130+48*i,text[start:min(start+NAME_WIDTH,len(text))],ui.INK,ui.PAPER)
	}
	page,total := m.page+1,review_pages(m)
	t := [5]u8{'0'+u8(page/10),'0'+u8(page%10),'/','0'+u8(total/10),'0'+u8(total%10)}
	ui.word(c,320,254,"Names",ui.MUTED,ui.PAPER)
	ui.word(c,410,254,string(t[:]),ui.INK,ui.PAPER)
}

description :: proc "contextless" (m: ^Editor,w,h: int) -> ui.Frame {
	return describe(w,h,m.focus,can_save(m),m.closing!=0,m.saving,m.dirty,
	                m.change.stage == .Review && m.closing == 0,copy_needed(m),m.access == .None)
}

// Painting does not advance the editor or consume an event. Scratch
// positions are rebuilt from source bytes and logical scroll state.
paint :: proc "contextless" (c: Canvas, m: ^Editor, active: bool) -> bool {
	f := description(m,c.width,c.height)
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
	reviewing := m.change.stage == .Review && m.closing == 0
	if m.closing == 0 && !reviewing {
		title := ui.find(f,20)
		if m.dirty { ui.word(c,title.box.x+104,16,"*",ui.FOCUS,ui.BAR) }
		ui.word(c,w-112 if w <= 704 else w-248,16,"Ctrl+S",ui.MUTED,ui.BAR)
	}
	if reviewing { review_text(c,m) }
	else { ui.paint_text(c,l,bytes,m.place,t.caret,active && m.focus == .Body && m.closing == 0 && m.access != .None) }
	ui.fill(c,{0,h-48,w,48},ui.BAR)
	ui.fill(c,{0,h-48,w,1},ui.LINE)
	ui.fill(c,{16,h-29,10,10},ui.FOCUS if m.dirty else ui.ACCENT)
	ui.word(c,40,h-38,status(m),ui.INK,ui.BAR)
	ui.paint(c,f,id(m.focus) if active else 0)
	return true
}
