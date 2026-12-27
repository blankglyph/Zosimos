package compositor

import "os:abi"
import "os:protocol"
import term "os:terminal"

// Only the fixed bitmap view has cell-local ink and no baked-in caret.
// Find one contiguous run of changed rows with identical old pixels.
Row_Move :: struct { from, to, count: int }

find_rows :: proc "contextless" (old, next: ^term.Grid_Image) -> Row_Move {
	best: Row_Move
	if old.mode != .Inactive || next.mode != .Inactive { return best }
	n := len(old.cells)
	for delta in 1-n..<n {
		if delta == 0 || n-abs(delta) <= best.count { continue }
		run := 0
		for y in max(0,-delta)..<min(n,n-delta) {
			if old.cells[y+delta] != next.cells[y] || old.cells[y] == next.cells[y] {
				run = 0
				continue
			}
			run += 1
			if run >= 2 && run > best.count { best = {y+delta+1-run, y+1-run, run} }
		}
	}
	return best
}

move_rows :: proc "contextless" (s: ^Surface, damage: ^Damage, t: ^term.Terminal, old, next: ^term.Grid_Image, move: Row_Move) {
	if move.count == 0 { return }
	// Bound the move to changed columns. This also lets a matching
	// newly drawn row extend the band and supersede stale output damage.
	first, end := len(old.cells[0]), 0
	for i in move.to..<move.to+move.count {
		for cell, x in old.cells[i] {
			if cell != next.cells[i][x] { first, end = min(first,x), max(end,x+1) }
		}
	}
	left := t.left+first*term.CELL_W
	w, h := (end-first)*term.CELL_W, move.count*term.CELL_H
	y := t.top+move.to*term.CELL_H
	// Copy disjoint scanlines in overlap-safe order. Never move chrome.
	for i in 0..<h {
		line := i if move.from > move.to else h-1-i
		dst := (y+line)*protocol.WINDOW_WIDTH+left
		src := dst+(move.from-move.to)*term.CELL_H*protocol.WINDOW_WIDTH
		copy(s.pixels[dst:][:w], s.pixels[src:][:w])
	}
	for i in move.to..<move.to+move.count { old.cells[i] = next.cells[i] }
	record_damage(damage, s.area, {u32(left),u32(y),u32(w),u32(h)})
}

// Validate everything before changing the retained front. One CALL is
// the submission boundary. No partial paint is visible to the scene.
check_bulk :: proc "contextless" (output: ^Frame_Output, f: ^Copy_Frame, s: ^Surface, p: ^protocol.Bulk_Frame, large := false) -> int {
	if output.frame != nil || f.phase != .Free { return abi.BUSY }
	if p.selection != 0 && (abi.OFFLINE_KIT || p.selection != f.focus_request) { return abi.DENIED }
	size := protocol.Extent{s.area.width,s.area.height}
	if large {
		if !protocol.grid_fits(size) || len(s.pixels) != protocol.GRID_CAPACITY { return abi.INVALID }
	} else if size != protocol.GRID_DEFAULT || len(s.pixels) != protocol.WINDOW_PIXELS { return abi.INVALID }
	cols,rows := term.dimensions(size)
	if p.version != protocol.BULK_VERSION || f.sequence >= u64(max(int)) ||
	   int(p.column) >= cols || int(p.row) >= rows ||
	   (p.base != 0 && (p.base != f.published || !s.visible)) { return abi.INVALID }
	if size == protocol.GRID_DEFAULT {
		if !protocol.valid_regions(&p.damage,p.base == 0) { return abi.INVALID }
	} else if p.base != 0 || p.damage.count != 1 || p.damage.rects[0] != {0,0,size[0],size[1]} {
		return abi.INVALID
	}
	return 0
}

retain_bulk :: proc "contextless" (output: ^Frame_Output, f: ^Copy_Frame, s: ^Surface, p: ^protocol.Bulk_Frame, src: []protocol.RGB) {
	for r in p.damage.rects[:p.damage.count] {
		for y in r.y..<r.y+r.height {
			at := y*s.area.width+r.x
			copy(s.pixels[at:][:r.width], src[at:][:r.width])
		}
	}
	s.visible = true
	f.sequence += 1
	f.activation = p.selection
	if p.selection != 0 { f.focus_request = 0 }
	f.damage = p.damage
	f.caret = {GRID_PRESENT_VERSION,u8(p.column),u8(p.row)}
	f.phase = .Presenting
	output^ = {f, f.sequence}
}
