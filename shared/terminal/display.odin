package terminal_io

import "os:abi"
import "os:protocol"

// Keep text locally so a boot console or a window client can repaint into
// write-only storage without ever reading the display.
FONT :: #load("../../user/console/ascii.bin", string)
CELL_W :: 13
CELL_H :: 28
#assert(len(FONT) == 95*CELL_W*CELL_H)
Line :: [200]u8
Terminal :: struct {
	endpoint: int,
	submit: proc "contextless" (endpoint: int, msg: ^abi.Message) -> int,
	extent: protocol.Extent,
	left, top: int,
	columns, rows, column, row: int,
	lines: [64]Line,
	source: ^Text_Buffer, // Logical UTF-8 for the graphical view only.
	narrow: bool, // Flow reading width belongs to this view.
	// Optional diagnostic for an entire single-script line. A negative
	// y measures only. A negative result selects the bitmap preview.
	shaped_line: proc "contextless" (t: ^Terminal, text: string, y, limit: int) -> int,
	ink: [256]protocol.RGB,
	accent: protocol.RGB,
	mode: Input_Mode,
}

update :: proc "contextless" (t: ^Terminal, x, y, w, h: int, colors: []protocol.RGB) {
	if t.submit == nil { return }
	m: abi.Message
	if !protocol.encode_rect(&m, {u32(x), u32(y), u32(w), u32(h)}, colors) ||
	   t.submit(t.endpoint, &m) != 0 {
		// Losing a diagnostic display must not disable the serial console.
		t.submit = nil
	}
}

fill :: proc "contextless" (t: ^Terminal, x, y, width, height: int, color: protocol.RGB) {
	update(t, x, y, width, height, []protocol.RGB{color})
}

glyph :: proc "contextless" (t: ^Terminal, x, y: int, c: u8) {
	if c <= ' ' {
		fill(t, x, y, CELL_W, CELL_H, t.ink[0])
		return
	}
	draw_mask(t, x, y, c, 0, CELL_W)
}

draw_mask :: proc "contextless" (t: ^Terminal, x, y: int, c: u8, start, width: int, top := 0, bottom := CELL_H) {
	offset := int(c-' ')*CELL_W*CELL_H + start
	font := FONT
	// Keep the existing tile capacity, including space for the frame trailer.
	tile: [protocol.MAX_PIXELS/CELL_W*CELL_W]protocol.RGB
	rows := len(tile)/width
	for j := top; j < bottom; j += rows {
		h := min(rows, bottom-j)
		for &color, i in tile[:h*width] {
			color = t.ink[font[offset+(j+i/width)*CELL_W+i%width]]
		}
		update(t, x, y+j, width, h, tile[:h*width])
	}
}

// ☿ is a header graphic independent of the text font.
TITLE_Y :: (protocol.TITLE_HEIGHT-CELL_H)/2
CONSOLE_HEADER :: 64

// One system icon for window titles and Start, independent of the font.
TITLE_ICON_X :: 12
TITLE_X :: 36
WINDOW_TITLE :: "Zosimos Terminal"
window_mark :: proc "contextless" () -> [23]string {
	// A 12 × 12 ring below the horns, with the cross on its axis.
	return {
		"##        ##",
		"##        ##",
		" ##      ## ",
		"  ##    ##  ",
		"   ######   ",
		"  ########  ",
		" ###    ### ",
		" ##      ## ",
		"##        ##",
		"##        ##",
		"##        ##",
		"##        ##",
		" ##      ## ",
		" ###    ### ",
		"  ########  ",
		"   ######   ",
		"     ##     ",
		"     ##     ",
		"  ########  ",
		"  ########  ",
		"     ##     ",
		"     ##     ",
		"     ##     ",
	}
}

draw_caption :: proc "contextless" (t: ^Terminal, text: string) {
	mark := window_mark()
	W :: 12
	ROWS :: 12
	#assert(W*ROWS <= protocol.MAX_PIXELS)
	tile: [W*ROWS]protocol.RGB
	for y := 0; y < len(mark); y += ROWS {
		h := min(ROWS,len(mark)-y)
		for &p,i in tile[:W*h] { p = t.accent if mark[y+i/W][i%W] == '#' else t.ink[0] }
		update(t,TITLE_ICON_X,(protocol.TITLE_HEIGHT-len(mark))/2+y,W,h,tile[:W*h])
	}
	title_text(t,TITLE_X,TITLE_Y,text)
}

// The boot console has its own larger, fixed-height banner.
draw_console_mark :: proc "contextless" (t: ^Terminal) {
	mark := [?]string{
		".##.           .##.",
		" ##.           .## ",
		" ###           ### ",
		" .##.         .##. ",
		"  ###.       .###  ",
		"  .###.     .###.  ",
		"   .###########.   ",
		"    .#########.    ",
		"    .#########.    ",
		"   .###########.   ",
		"  .###.     .###.  ",
		" .###         ###. ",
		" ###           ### ",
		".##.           .##.",
		".##             ##.",
		"###             ###",
		"###             ###",
		"###             ###",
		".##             ##.",
		".##.           .##.",
		" ###           ### ",
		" .###         ###. ",
		"  .###.     .###.  ",
		"   .###########.   ",
		"    .#########.    ",
		"      ..###..      ",
		"        ###        ",
		"        ###        ",
		"   #############   ",
		"   #############   ",
		"   #############   ",
		"        ###        ",
		"        ###        ",
		"        ###        ",
		"        ###        ",
	}
	W :: 19
	ROWS :: 7
	#assert(W*ROWS <= protocol.MAX_PIXELS && len(mark)%ROWS == 0)
	height :: CONSOLE_HEADER
	edge: protocol.RGB
	for &c, i in edge { c = u8((u16(t.ink[0][i])+u16(t.accent[i]))/2) }
	tile: [ROWS*W]protocol.RGB
	for y := 0; y < len(mark); y += ROWS {
		for &color, i in tile {
			switch mark[y+i/W][i%W] {
			case '#': color = t.accent
			case '.': color = edge
			case:     color = t.ink[0]
			}
		}
		update(t, t.left+2, (height-len(mark))/2+y, W, ROWS, tile[:])
	}
}

Input_Mode :: enum { Serial, Focused, Inactive, Interrupted, Waiting, Stopped, Retry_Shell }

BACKGROUND :: protocol.RGB{14,21,32}
FOREGROUND :: protocol.RGB{224,234,245}

title_background :: proc "contextless" (mode: Input_Mode) -> protocol.RGB {
	if mode == .Serial { return BACKGROUND }
	if mode == .Focused { return {19,110,111} }
	return {52,72,94}
}

GRID_CHROME_HEIGHT :: 120

dimensions :: proc "contextless" (extent: protocol.Extent) -> (int, int) {
	return min(len(Line), (int(extent[0])-80)/CELL_W), min(len(Terminal{}.lines), (int(extent[1])-GRID_CHROME_HEIGHT)/CELL_H)
}

title_accent :: proc "contextless" (mode: Input_Mode) -> protocol.RGB {
	if mode == .Inactive || mode == .Stopped { return {119,140,158} }
	if mode == .Interrupted || mode == .Waiting || mode == .Retry_Shell { return {255,180,72} }
	return {91,228,197}
}

set_accent :: proc "contextless" (t: ^Terminal, mode: Input_Mode) {
	t.mode,t.accent = mode,title_accent(mode)
}

status_text :: proc "contextless" (mode: Input_Mode) -> string {
	status := ""
	if mode == .Serial { status = "Serial input" }
	if mode == .Interrupted { status = "Input lost - Ctrl+]" }
	if mode == .Waiting { status = "Waiting - Ctrl+]" }
	if mode == .Stopped { status = "Stopped - Ctrl+]" }
	if mode == .Retry_Shell { status = "Retry with Ctrl+R" }
	return status
}

title_text :: proc "contextless" (t: ^Terminal, x, y: int, text: string) {
	for c,i in text { glyph(t,x+i*CELL_W,y,u8(c)) }
}

draw_status :: proc "contextless" (t: ^Terminal, w: int, short := false) {
	status := status_text(t.mode)
	if status == "" { return }
	if t.mode == .Serial {
		x := w-t.left-len(status)*CELL_W
		fill(t,x-21,28,7,7,t.accent)
		title_text(t,x,19,status)
		return
	}
	if short && t.mode == .Retry_Shell { status = "Ctrl+R" }
	title_text(t,w-protocol.TITLE_CONTROLS-len(status)*CELL_W,TITLE_Y,status)
}

// The fixed grid and the scene agree on the exact outer edges of the
// cells, including blanks. The header and margins are outside this box.
cell_area :: proc "contextless" (extent: protocol.Extent) -> protocol.Rect {
	w, h := int(extent[0]), int(extent[1])
	columns, rows := dimensions(extent)
	if columns <= 0 || rows <= 0 { return {} }
	x, y := columns*CELL_W, rows*CELL_H
	// Keep the text, scroll controls and caret anchored across title changes.
	return {u32((w-x)/2),u32(GRID_CHROME_HEIGHT-28+(h-GRID_CHROME_HEIGHT-y)/2),u32(x),u32(y)}
}

// Blend the glyph masks against the surface they will actually cover.
set_ink :: proc "contextless" (t: ^Terminal, paper: protocol.RGB, ink := FOREGROUND) {
	for &color, i in t.ink {
		for &channel, k in color {
			channel = u8((int(paper[k])*(255-i)+int(ink[k])*i)/255)
		}
	}
}

prepare_display :: proc "contextless" (t: ^Terminal, extent: protocol.Extent, mode: Input_Mode, paper := BACKGROUND) {
	t.extent = extent
	t.columns, t.rows = dimensions(extent)
	area := cell_area(extent)
	t.left, t.top = int(area.x), int(area.y)
	set_ink(t, paper)
	set_accent(t, mode)
}

draw_title :: proc "contextless" (t: ^Terminal, flow: bool) {
	label := "Zosimos  /  Flow" if flow else WINDOW_TITLE
	if t.mode == .Serial {
		draw_console_mark(t)
		title_text(t,t.left+40,19,label)
	} else { draw_caption(t,label) }
}

// Standalone views own both the header and the text below it.
draw_header :: proc "contextless" (t: ^Terminal, flow: bool) {
	w := int(t.extent[0])
	paper := title_background(t.mode)
	if t.mode != .Serial { fill(t, 1, 2, w-2, protocol.TITLE_HEIGHT-3, paper) }
	if paper != BACKGROUND { set_ink(t, paper) }
	draw_title(t, flow)
	draw_status(t, w)
	if paper != BACKGROUND { set_ink(t, BACKGROUND) }
}

open_display :: proc "contextless" (t: ^Terminal, extent: protocol.Extent, mode: Input_Mode = .Serial, content_only := false) {
	w, h := int(extent[0]), int(extent[1])
	// Recovery reuses the boot mode. Keep the old grid intact if it changed.
	min_height := 480 if mode == .Serial else 240
	if w < 640 || h < min_height || u64(w)*u64(h) > abi.DISPLAY_LIMIT/4 ||
	   (t.extent != {} && t.extent != extent) {
		t.submit = nil
		return
	}
	prepare_display(t, extent, mode)
	fill(t, 0, 0, w, h, t.ink[0])
	if mode != .Serial {
		fill(t, 0, 0, w, 2, t.accent)
		fill(t, 0, h-1, w, 1, {55,72,92})
		fill(t, 0, 2, 1, h-3, {55,72,92})
		fill(t, w-1, 2, 1, h-3, {55,72,92})
	}
	flow := t.source != nil && t.source.layout == .Flow
	if !content_only {
		header := CONSOLE_HEADER if mode == .Serial else protocol.TITLE_HEIGHT
		fill(t, 0, header-1, w, 1, {41, 55, 72})
		draw_header(t, flow)
	}
	if flow {
		draw_flow(t)
		return
	}
	redraw_cells(t)
	draw_cursor(t)
}

draw_cell :: proc "contextless" (t: ^Terminal, x, y: int) {
	if t.submit == nil { return }
	glyph(t, t.left+x*CELL_W, t.top+y*CELL_H, t.lines[y][x])
}

// The background is already cleared by open_display or a scroll.
redraw_cells :: proc "contextless" (t: ^Terminal) {
	if t.source != nil {
		draw_rows(t, t.source)
		return
	}
	for y in 0..<t.rows {
		if t.submit == nil { return }
		for x in 0..<t.columns {
			if t.lines[y][x] > ' ' { draw_cell(t, x, y) }
		}
	}
}

// A compact hex fallback keeps even an unsupported character inside its
// allocated columns. Each digit is five rows of three bits, top row first.
missing_glyph :: proc "contextless" (t: ^Terminal, x, y: int, c: rune) {
	digits := [16]u16{
		0o75557,0o26227,0o71747,0o71717,0o55711,0o74717,0o74757,0o71111,
		0o75757,0o75717,0o25755,0o65656,0o74447,0o65556,0o74647,0o74644,
	}
	for pair in 0..<3 {
		tile: [5*9]protocol.RGB
		for &pixel, i in tile {
			pixel = t.ink[0]
			if i%9%6 >= 3 { continue }
			index := pair*2+i%9/6
			digit := digits[(c>>u32((5-index)*4))&15]
			bit := 14-(i/9*3+i%9%6)
			if digit&(1<<u32(bit)) != 0 { pixel = t.ink[255] }
		}
		update(t, x+2, y+4+pair*7, 9, 5, tile[:])
	}
}

// Only the view selects glyphs. The eventual shaper can see the full
// logical row and its original byte offsets, including across WRITE calls.
draw_rows :: proc "contextless" (t: ^Terminal, source: ^Text_Buffer) {
	for &line, y in source.lines[:source.row+1] {
		if t.shaped_line != nil && t.shaped_line(t, row_text(&line), t.top+y*CELL_H, t.columns*CELL_W) >= 0 {
			continue
		}
		it := Clusters{rest=row_text(&line)}
		x := 0
		for part, width in next_cluster(&it) {
			if t.submit == nil { return }
			left, top := t.left+x*CELL_W, t.top+y*CELL_H
			draw_grid_cell(t, left, top, grid_cell(part))
			x += width
		}
	}
}

draw_cursor :: proc "contextless" (t: ^Terminal) {
	if t.mode != .Serial && t.mode != .Focused { return }
	x := t.left+min(t.column, t.columns-1)*CELL_W
	fill(t, x, t.top+t.row*CELL_H+CELL_H-4, CELL_W-1, 3, t.accent)
}

advance :: proc "contextless" (t: ^Terminal) -> bool {
	t.column = 0
	if t.row+1 < t.rows {
		t.row += 1
		return false
	}
	for i in 1..<t.rows { t.lines[i-1] = t.lines[i] }
	t.lines[t.row] = {}
	return true
}

draw_text :: proc "contextless" (t: ^Terminal, bytes: []u8) {
	if t.rows == 0 { return }
	draw_cell(t, min(t.column, t.columns-1), t.row)
	redraw := false
	for c in bytes {
		switch c {
		case '\r': t.column = 0
		case '\n': redraw |= advance(t)
		case '\b':
			if t.column > 0 {
				t.column -= 1
			} else if t.row > 0 {
				t.row -= 1
				t.column = t.columns-1
			}
		case:
			// Delay wrapping so CRLF at the right margin advances just once.
			if t.column == t.columns { redraw |= advance(t) }
			t.lines[t.row][t.column] = c >= 32 && c < 127 ? c : '?'
			if !redraw { draw_cell(t, t.column, t.row) }
			t.column += 1
		}
	}
	if redraw && t.submit != nil {
		fill(t, t.left, t.top, t.columns*CELL_W, t.rows*CELL_H, t.ink[0])
		redraw_cells(t)
	}
	draw_cursor(t)
}
