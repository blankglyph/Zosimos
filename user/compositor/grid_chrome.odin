#+build freestanding
package compositor

import "os:abi"
import "os:protocol"
import term "os:terminal"

// Keep the authoritative header and caret
// outside both renderer-owned images, even during a full replacement.
origin: protocol.Rect
indicators: [FLOATING_LIMIT]term.Input_Mode
stopped_shells: [FLOATING_LIMIT]bool

chrome_tile :: proc "contextless" (screen: int, m: ^abi.Message) -> int {
	r, colors, valid := protocol.decode_rect(m, {origin.width,origin.height})
	if !valid { return abi.INVALID }
	when abi.BULK {
		if header_target != nil {
			if r.y+r.height > FRAME_HEADER || !paint(header_target, r, colors) { return abi.INVALID }
			return 0
		}
	}
	r.x += origin.x
	r.y += origin.y
	display_tile(screen, r, colors)
	return 0
}

caret_area :: proc "contextless" (area: protocol.Rect, c: Grid_Caret) -> protocol.Rect {
	size := protocol.Extent{area.width,area.height}
	if size == {} { size = protocol.GRID_DEFAULT }
	box := term.cell_area(size)
	left,top := int(box.x),int(box.y)
	return {area.x+u32(left+int(c.column)*term.CELL_W),
	        area.y+u32(top+(int(c.row)+1)*term.CELL_H-4), term.CELL_W-1, 3}
}

erase_caret :: proc "contextless" (screen: int, s: ^Surface, c: Grid_Caret) {
	if !s.visible || c.version == 0 { return }
	r := caret_area(s.area, c)
	at := int(r.y-s.area.y)*int(s.area.width) + int(r.x-s.area.x)
	for y in 0..<int(r.height) {
		display_tile(screen, {r.x,r.y+u32(y),r.width,1}, s.pixels[at:][:r.width])
		at += int(s.area.width)
	}
}

draw_indicator :: proc "contextless" (screen, i: int, s: ^Surface, c: Grid_Caret, requested: term.Input_Mode, full := false) {
	mode := requested
	if stopped_shells[i] {
		if mode == .Focused { mode = .Retry_Shell }
		else if mode == .Inactive { mode = .Stopped }
	}
	old := indicators[i]
	if !s.visible || c.version == 0 && i != CLIENT_INDEX { return }
	when abi.BULK {
		// A direct patch on a covered header would draw through the front
		// window. Always include floating cues in the retained composition.
		queue := !synchronous_control
		when abi.OFFLINE_KIT { queue = queue || floating.factory > 0 }
		if !full && queue {
			// A pending frame owns the object. Only the logical cue may
			// change until its read loan returns.
			output_queue.cues[i] = mode
			return
		}
	}
	when abi.OFFLINE_KIT { if i == CLIENT_INDEX { indicators[i] = mode; return } }
	if !full && old == mode { return }
	origin = s.area
	// Only the compositor needs this scratch space. Keeping it on its
	// stack avoids charging every process that uses the grid executable.
	scratch := term.Terminal{endpoint=screen, submit=chrome_tile}
	t := &scratch
	width := int(s.area.width)
	term.prepare_display(t, {s.area.width,s.area.height}, mode, term.title_background(mode))
	if !full && old == .Focused { erase_caret(screen, s, c) }
	if full {
		term.fill(t, 0, 2, 1, FRAME_HEADER-3, {55,72,92})
		term.fill(t, width-1, 2, 1, FRAME_HEADER-3, {55,72,92})
		term.fill(t, 0, FRAME_HEADER-1, width, 1, {41,55,72})
	}
	// Switching focus changes the background behind every title glyph.
	term.fill(t, 1, 2, width-2, FRAME_HEADER-3, t.ink[0])
	when abi.OFFLINE_KIT {
		title := point_title(scene_cue.state)
		if scene_cue.state == .Normal {
			switch floating.windows[i].notice {
			case .None:
			case .Waiting: title = "Finishing resize"
			case .Capacity: title = "Window too large"
			case .Text: title = "Text will not fit"
			}
		}
		title = window_title(i,title,t)
		term.draw_caption(t,title)
		term.draw_status(t,width,window_controls.cue.mode != .None && i == window_controls.slot && scene_cue.state != .Normal)
	} else {
		term.draw_title(t,false)
		term.draw_status(t,width)
	}
	if mode == .Focused && !capturing_header() {
		t.column, t.row = int(c.column), int(c.row)
		term.draw_cursor(t)
	}
	// The selection cue is always the last display submission.
	term.fill(t, 0, 0, width, 2, t.accent)
	require(t.submit != nil)
	indicators[i] = mode
}

capturing_header :: proc "contextless" () -> bool {
	when abi.BULK { return header_target != nil }
	else { return false }
}

grid_present :: proc "contextless" (screen: int, surfaces: []Surface, i: int, f: ^Copy_Frame, previous: Grid_Caret) {
	s := &surfaces[i]
	submit_body(screen, i, s, &f.damage)
	if f.published == 0 || f.activation != 0 {
		mode := term.Input_Mode.Focused if f.activation != 0 else term.Input_Mode.Inactive
		draw_indicator(screen, i, s, f.caret, mode, f.published == 0)
	} else if indicators[i] == .Focused {
		if previous != f.caret { erase_caret(screen, s, previous) }
		require(submit(screen, protocol.PRESENT, caret_area(s.area, f.caret), {91,228,197}) == 0)
	}
}

clear_indicators :: proc "contextless" (screen: int, surfaces: []Surface, frames: []Copy_Frame) {
	for &s, i in surfaces {
		if abi.BULK || indicators[i] != .Inactive {
			draw_indicator(screen, i, &s, frames[i].caret, .Inactive)
		}
	}
	finish_output(screen)
}
