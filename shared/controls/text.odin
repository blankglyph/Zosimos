package controls

// The application owns bytes and insertion point. Keep both endpoints
// and the first visible byte independent of disposable line metrics.
Selection :: struct { anchor, first: int }
Position :: struct { col,row: int }
Layout :: struct { box: Rect, pos: []Position, rows,top: int }
Drag :: struct {
	held: bool,
	caret: int,
	saved: Selection,
}
STEP :: 32
INSET :: 24
PAD :: 16

measure :: proc "contextless" (box: Rect, bytes: []u8, first: int, scratch: []Position) -> (Layout,bool) {
	cols := (box.w-2*INSET-2)/CW
	rows := (box.h-2*PAD)/STEP
	if len(scratch) <= len(bytes) || cols < 1 || rows < 1 { return {},false }
	pos := scratch[:len(bytes)+1]
	pen: Position
	for ch,i in bytes {
		if ch != '\n' && pen.col == cols { pen = {0,pen.row+1} }
		pos[i] = pen
		if ch == '\n' { pen = {0,pen.row+1} }
		else { pen.col += 1 }
	}
	pos[len(bytes)] = pen
	top := min(pos[clamp(first,0,len(bytes))].row,max(0,pen.row+1-rows))
	return {box,pos,rows,top},true
}

index :: proc "contextless" (l: Layout, col,row: int) -> int {
	if row < 0 { return 0 }
	for p,i in l.pos {
		if p.row > row { return i-1 }
		if p.row == row && p.col >= col { return i }
	}
	return len(l.pos)-1
}

scroll :: proc "contextless" (l: Layout, s: ^Selection, delta: int) {
	end := max(0,l.pos[len(l.pos)-1].row+1-l.rows)
	s.first = index(l,0,clamp(l.top+clamp(delta,-end,end),0,end))
}

reveal :: proc "contextless" (l: Layout, s: ^Selection, caret: int) {
	r := l.pos[caret].row
	if r < l.top { scroll(l,s,r-l.top) }
	else if r >= l.top+l.rows { scroll(l,s,r+1-l.top-l.rows) }
}

pick :: proc "contextless" (l: Layout, x,y: int) -> int {
	col := max(0,x-l.box.x-INSET+CW/2)/CW
	line := clamp((y-l.box.y-PAD)/STEP,0,l.rows-1)
	return index(l,col,l.top+line)
}

cancel :: proc "contextless" (drag: ^Drag, s: ^Selection, caret: ^int) {
	if drag.held { s^,caret^ = drag.saved,drag.caret }
	drag^ = {}
}

paint_text :: proc "contextless" (c: Canvas, l: Layout, bytes: []u8, selection: Selection, caret: int, focused: bool) {
	left,top := l.box.x+INSET,l.box.y+PAD
	lo,hi := min(caret,selection.anchor),max(caret,selection.anchor)
	for ch,i in bytes {
		p := l.pos[i]
		if p.row < l.top || p.row >= l.top+l.rows { continue }
		x,y := left+CW*p.col,top+STEP*(p.row-l.top)
		bg := PAPER
		if lo <= i && i < hi {
			bg = SELECTED
			fill(c,{x,y,CW if ch != '\n' else CW/2,CH},bg)
		}
		if ch > ' ' { word(c,x,y,string(bytes[i:i+1]),INK,bg) }
	}
	p := l.pos[caret]
	if focused && p.row >= l.top && p.row < l.top+l.rows {
		fill(c,{left-1+CW*p.col,top+2+STEP*(p.row-l.top),2,24},ACCENT)
	}
}
