package notepad

RGB :: [3]u8
Canvas :: struct { width,height: int, pixels: []RGB }
FONT :: #load("../../user/console/ascii.bin", string)
CW :: 13
CH :: 28
#assert(len(FONT) == 95*CW*CH)
INK :: RGB{26,46,66}
PAPER :: RGB{255,254,250}
BAR :: RGB{237,243,247}
MUTED :: RGB{72,92,108}
ACCENT :: RGB{0,97,89}
FOCUS :: RGB{186,91,12}
LINE :: RGB{190,205,211}
WHITE :: RGB{255,255,255}

fill :: proc "contextless" (c: Canvas, r: Rect, bg: RGB) {
	for y in r.y..<r.y+r.h {
		for &p in c.pixels[y*c.width+r.x:][:r.w] { p = bg }
	}
}

word :: proc "contextless" (c: Canvas, x,y: int, s: string, fg,bg: RGB) {
	font := FONT
	for ch,i in transmute([]u8)s {
		if x+(i+1)*CW > c.width { break }
		mask := int(ch-32)*CW*CH
		for row in 0..<CH {
			for &p,col in c.pixels[(row+y)*c.width+x+i*CW:][:CW] {
				a := int(font[mask+row*CW+col])
				for k in 0..<3 { p[k] = u8((int(fg[k])*a+int(bg[k])*(255-a)+127)/255) }
			}
		}
	}
}

control :: proc "contextless" (c: Canvas, r: Rect, s: string, enabled,focused: bool) {
	bg := ACCENT if enabled else BAR
	fg := WHITE if enabled else MUTED
	fill(c,r,FOCUS if focused else LINE)
	fill(c,{r.x+2,r.y+2,r.w-4,r.h-4},bg)
	word(c,r.x+(r.w-len(s)*CW)/2,r.y+(r.h-CH)/2,s,fg,bg)
}

Position :: struct { col,row: int }
Positions :: [len(Text{}.bytes)+1]Position

lines :: proc "contextless" (t: ^Text, width: int, pos: ^Positions) {
	pen: Position
	for ch,i in t.bytes[:t.length] {
		if ch != '\n' && pen.col == (width-50)/CW { pen = {0,pen.row+1} }
		pos[i] = pen
		if ch == '\n' { pen = {0,pen.row+1} }
		else { pen.col += 1 }
	}
	pos[t.length] = pen
}

// The current draft and the supplied canvas are disjoint. Layout and
// painting never call storage or consume an input record.
paint :: proc "contextless" (c: Canvas, m: ^Editor, active: bool) {
	w,h := c.width,c.height
	l := layout(w)
	fill(c,{0,0,w,h},PAPER)
	fill(c,{0,0,w,60},BAR)
	fill(c,{0,59,w,1},LINE)
	word(c,144,16,"Notepad",INK,BAR)
	if m.dirty { word(c,248,16,"*",FOCUS,BAR) }
	word(c,w-248,16,"Ctrl+S",MUTED,BAR)
	control(c,l.file,"File v",true,active && m.focus == .File)
	control(c,l.button,"Save",can_save(m),active && m.focus == .Button)
	t := &m.text
	pos: Positions
	lines(t,w,&pos)
	caret := pos[t.caret]
	rows := (h-136)/32
	top := max(0,caret.row+1-rows)
	for ch,i in t.bytes[:t.length] {
		p := pos[i]
		if ch <= ' ' || p.row < top || p.row >= top+rows { continue }
		word(c,24+CW*p.col,76+32*(p.row-top),string(t.bytes[i:i+1]),INK,PAPER)
	}
	if active && m.focus == .Body && m.closing == 0 && (m.access == .Edit || m.access == .Ended) {
		fill(c,{23+CW*caret.col,78+32*(caret.row-top),2,24},ACCENT)
	}
	fill(c,{0,h-48,w,48},BAR)
	fill(c,{0,h-48,w,1},LINE)
	fill(c,{16,h-29,10,10},FOCUS if m.dirty else ACCENT)
	word(c,40,h-38,status(m),INK,BAR)
	if m.focus == .Item {
		fill(c,l.item,INK)
		control(c,{l.item.x+2,l.item.y+2,l.item.w-4,l.item.h-4},"Save     Ctrl+S",can_save(m),active)
	}
}
