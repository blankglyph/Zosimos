package field

// Private in-process representation. Stride and slice length count RGB pixels.
// The caller owns the writable rows, disjoint from the document, for this call.
RGB :: [3]u8
Canvas :: struct {
	width, height, stride: int,
	pixels: []RGB,
}
FONT :: #load("../../user/console/ascii.bin", string)
CW :: 13
CH :: 28
#assert(len(FONT) == 95*CW*CH)
PAD :: 20
STEP :: 32
BAR :: 40
MIN_WIDTH :: 2*PAD+20+len("Inactive")*CW
MIN_HEIGHT :: 2*PAD+STEP+BAR

PAPER :: RGB{253,251,245}
INK :: RGB{28,46,56}
TEAL :: RGB{0,99,83}
MUTED :: RGB{78,88,97}

fill :: proc "contextless" (c: Canvas, x,y,width,height: int, color: RGB) {
	for row in y..<y+height {
		for &p in c.pixels[row*c.stride+x:][:width] { p = color }
	}
}

glyph :: proc "contextless" (c: Canvas, x,y: int, ch: u8, fg,bg: RGB) {
	at := int(ch-32)*CW*CH
	font := FONT
	for row in 0..<CH {
		for &p,col in c.pixels[(row+y)*c.stride+x:][:CW] {
			a := int(font[at+row*CW+col])
			for k in 0..<3 { p[k] = u8((int(fg[k])*a + int(bg[k])*(255-a) + 127)/255) }
		}
	}
}

status :: proc "contextless" (c: Canvas, active: bool) {
	fg := TEAL if active else MUTED
	bg := RGB{224,241,232} if active else RGB{235,237,237}
	label := "Editing" if active else "Inactive"
	y := c.height-BAR
	fill(c,0,y,c.width,BAR,bg)
	fill(c,PAD,y+15,10,10,fg)
	if !active { fill(c,PAD+2,y+17,6,6,bg) }
	for ch,i in transmute([]u8)label {
		glyph(c,PAD+20+i*CW,y+(BAR-CH)/2,ch,fg,bg)
	}
}

// A hard break after a full row advances just once. At the end of a
// full row the trailing two pixels still belong to the insertion caret.
Position :: struct { column, row: int }

Positions :: [len(Window{}.bytes)+1]Position
layout :: proc "contextless" (w: ^Window,width,height: int,pos: ^Positions) -> (int,int) {
	columns := (width-2*PAD-2)/CW
	rows := (height-2*PAD-BAR)/STEP
	pen: Position
	for ch,i in w.bytes[:w.count] {
		if ch != '\n' && pen.column == columns { pen = {0,pen.row+1} }
		pos[i] = pen
		if ch == '\n' { pen = {0,pen.row+1} }
		else { pen.column += 1 }
	}
	pos[w.count] = pen
	return rows,max(0,pos[w.caret].row+1-rows)
}

place_caret :: proc "contextless" (w: ^Window,width,height,x,y: int) {
	if !w.focused || y < PAD || x < 0 || x >= width { return }
	pos: Positions
	rows,top := layout(w,width,height,&pos)
	row := (y-PAD)/STEP
	if row >= rows { return }
	column := max(0,x-PAD+CW/2)/CW
	for p,i in pos[:w.count+1] {
		if p.row > row+top || p.row == row+top && p.column > column { break }
		w.caret = i
	}
}

paint :: proc "contextless" (w: ^Window, c: Canvas, anchor := -1) -> Result {
	if !w.open { return .Closed }
	if c.width < MIN_WIDTH || c.height < MIN_HEIGHT { return .Too_Small }
	// Prove the final addressed pixel exists without multiplying caller sizes.
	if c.stride < c.width || len(c.pixels) < c.width ||
	   c.height-1 > (len(c.pixels)-c.width)/c.stride { return .Bad_Buffer }
	pos: Positions
	rows,top := layout(w,c.width,c.height,&pos)
	caret := pos[w.caret]
	fill(c,0,0,c.width,c.height-BAR,PAPER)
	for ch,i in w.bytes[:w.count] {
		p := pos[i]
		if ch == '\n' || p.row < top || p.row-top >= rows { continue }
		bg := PAPER
		if anchor >= 0 && i >= min(anchor,w.caret) && i < max(anchor,w.caret) { bg = {181,225,215} }
		glyph(c,PAD+p.column*CW,PAD+(p.row-top)*STEP,ch,INK,bg)
	}
	if w.focused {
		fill(c,PAD+caret.column*CW-1,PAD+(caret.row-top)*STEP+1,2,CH-4,TEAL)
	}
	status(c,w.focused)
	return .OK
}
