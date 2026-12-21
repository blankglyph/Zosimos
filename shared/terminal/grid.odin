package terminal_io

import "core:unicode/utf8"
import "os:protocol"

// Cache glyph choices, not pixels. A wide cluster occupies the first cell
// and leaves its following cell blank in the bitmap preview.
Grid_Cell :: struct {
	value: rune,
	fallback: bool,
}

grid_cell :: proc "contextless" (part: string) -> Grid_Cell {
	if len(part) == 1 && part[0] >= ' ' && part[0] <= '~' {
		if part[0] == ' ' { return {} }
		return {rune(part[0]),false}
	}
	c, _ := utf8.decode_rune(part)
	return {c,true}
}

draw_grid_cell :: proc "contextless" (t: ^Terminal, x, y: int, cell: Grid_Cell) {
	if cell.fallback { missing_glyph(t, x, y, cell.value) }
	else if cell.value != 0 { glyph(t, x, y, u8(cell.value)) }
}

Grid_Image :: struct {
	cells: [(protocol.WINDOW_HEIGHT-120)/CELL_H][(protocol.WINDOW_WIDTH-80)/CELL_W]Grid_Cell,
	mode: Input_Mode,
	column, row: int,
}

// Only the fixed bitmap grid has cell-local ink. Shaping and flow can
// affect neighbors outside the changed cells and use the full renderer.
grid_image :: proc "contextless" (t: ^Terminal, mode: Input_Mode, image: ^Grid_Image) -> bool {
	doc := t.source
	if doc == nil || doc.layout != .Grid || t.shaped_line != nil || mode == .Serial ||
	   t.extent != {protocol.WINDOW_WIDTH,protocol.WINDOW_HEIGHT} ||
	   doc.columns != len(image.cells[0]) || doc.rows != len(image.cells) { return false }
	image^ = {mode=mode}
	if mode == .Focused { image.column, image.row = min(t.column, t.columns-1), t.row }
	for &line, y in doc.lines[:doc.row+1] {
		it := Clusters{rest=row_text(&line)}
		x := 0
		for part, width in next_cluster(&it) {
			if x+width > doc.columns { return false }
			image.cells[y][x] = grid_cell(part)
			x += width
		}
	}
	return true
}

has_caret :: proc "contextless" (image: ^Grid_Image, x, y: int) -> bool {
	return image.mode == .Focused && image.column == x && image.row == y
}

// The changed span has already been cleared. Paint only the ink bounds
// of an ASCII cell. A full redraw still uses the entire bitmap as usual.
redraw_ink :: proc "contextless" (t: ^Terminal, x, y: int, cell: Grid_Cell) {
	if cell.fallback || cell.value == 0 { draw_grid_cell(t, x, y, cell); return }
	font := FONT
	c := u8(cell.value)
	base := int(c-' ')*CELL_W*CELL_H
	left, top, right, bottom := CELL_W, CELL_H, 0, 0
	for row in 0..<CELL_H {
		for column in 0..<CELL_W {
			if font[base+row*CELL_W+column] == 0 { continue }
			left, top = min(left, column), min(top, row)
			right, bottom = max(right, column+1), max(bottom, row+1)
		}
	}
	if left < right { draw_mask(t, x+left, y, c, left, right-left, top, bottom) }
}

// Clear old ink (including a vacated caret) before drawing the new span.
// Adjacent changes on one row share a background fill.
redraw_grid :: proc "contextless" (t: ^Terminal, old, next: ^Grid_Image, refresh_status := false) {
	set_accent(t, next.mode)
	// A refused third window rearms the same focused terminal. Give
	// that selection its own visible frame even if the cells match.
	if old.mode != next.mode || refresh_status {
		w := int(t.extent[0])
		fill(t, 0, 0, w, 2, t.accent)
		draw_mercury(t)
		width := max(len(status_text(old.mode)), len(status_text(next.mode)))*CELL_W+21
		fill(t, w-t.left-width, 19, width, CELL_H, t.ink[0])
		draw_status(t, w)
	}
	for &line, y in next.cells {
		start := -1
		for x in 0..=len(line) {
			if x < len(line) && (old.cells[y][x] != line[x] || has_caret(old,x,y) != has_caret(next,x,y)) {
				if start < 0 { start = x }
				continue
			}
			if start < 0 { continue }
			top := t.top+y*CELL_H
			fill(t, t.left+start*CELL_W, top, (x-start)*CELL_W, CELL_H, t.ink[0])
			for i in start..<x {
				redraw_ink(t, t.left+i*CELL_W, top, line[i])
				if has_caret(next,i,y) { draw_cursor(t) }
			}
			start = -1
		}
	}
}
