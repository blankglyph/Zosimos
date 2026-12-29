#+build !freestanding
package compositor

import "core:testing"
import "os:abi"
import "os:protocol"
import term "os:terminal"

// Use the actual rectangle codec, staging swap and composition path.
// Only the endpoints are replaced with in-memory sinks.
Test_Display :: struct {
	output: Surface,
	calls: int,
	last: protocol.Rect,
}

test_tile :: proc "contextless" (screen: int, r: protocol.Rect, pixels: []protocol.RGB) {
	d := cast(^Test_Display)uintptr(screen)
	context = {}
	m: abi.Message
	assert(protocol.encode_rect(&m, r, pixels))
	area, colors, ok := protocol.decode_rect(&m, {d.output.area.width,d.output.area.height})
	assert(ok && paint(&d.output, area, colors))
	d.calls += 1
	d.last = area
}

Test_Grid :: struct {
	front, reference: Surface,
	screen: Test_Display,
	frame: Copy_Frame,
	output: Frame_Output,
	display: term.Terminal,
	shown: term.Grid_Image,
	paints, full_paints: int,
}

test_grid_paint :: proc "contextless" (endpoint: int, m: ^abi.Message) -> int {
	g := cast(^Test_Grid)uintptr(endpoint)
	r, colors, ok := protocol.decode_rect(m, g.display.extent)
	if !ok { return abi.INVALID }
	packet: abi.Message
	if !encode_frame(&packet, 12, {.Paint,g.frame.sequence}, r, colors) { return abi.INVALID }
	g.paints += 1
	rc, _ := receive_frame(&g.output, &g.frame, &g.front, &packet)
	return rc
}

reference_paint :: proc "contextless" (endpoint: int, m: ^abi.Message) -> int {
	g := cast(^Test_Grid)uintptr(endpoint)
	r, colors, ok := protocol.decode_rect(m, g.display.extent)
	if !ok || !paint(&g.reference, r, colors) { return abi.INVALID }
	g.full_paints += 1
	return 0
}

check_grid :: proc(t: ^testing.T, g: ^Test_Grid, mode: term.Input_Mode) {
	doc := g.display.source
	d := &g.display
	ok: bool
	d.column, d.row, ok = term.line_position(doc.lines[:], doc.column, doc.row, doc.cursor_back)
	next: term.Grid_Image
	testing.expect(t, ok && term.grid_image(d, mode, &next))
	g.paints, g.full_paints, g.screen.calls = 0, 0, 0
	base := g.frame.published
	if base == 0 || next != g.shown {
		seq, rc := acquire(&g.frame, &g.front, base)
		testing.expect(t, rc == 0)
		d.submit = test_grid_paint
		if base == 0 { term.open_display(d, d.extent, mode) }
		else { term.redraw_grid(d, &g.shown, &next) }
		testing.expect(t, d.submit != nil && present_frame(&g.output, &g.frame, seq, &g.front) == 0)
		activate := mode == .Focused && (base == 0 || g.shown.mode != mode)
		compose_damage(int(uintptr(&g.screen)), []Surface{g.front}, 0, &g.frame.damage, {}, test_tile, activate)
		if activate { testing.expect(t, g.screen.last.y == 0) }
		testing.expect(t, acknowledged(&g.output, &g.frame, seq))
		g.shown = next
	}
	ref := d^
	ref.submit = reference_paint
	term.open_display(&ref, d.extent, mode)
	testing.expect(t, ref.submit != nil)
	for pixel, i in g.reference.pixels {
		if pixel != g.front.pixels[i] || pixel != g.screen.output.pixels[i] {
			testing.expectf(t, false, "full redraw mismatch at (%d,%d) in revision %d, mode %v",
			                i%protocol.WINDOW_WIDTH, i/protocol.WINDOW_WIDTH, doc.revision, mode)
			return
		}
	}
}

@(test)
selective_grid_matches_full_pixels_and_reduces_calls :: proc(t: ^testing.T) {
	w :: protocol.WINDOW_WIDTH
	h :: protocol.WINDOW_HEIGHT
	n :: w*h
	pixels := make([]protocol.RGB, 4*n)
	defer delete(pixels)
	doc := term.Text_Buffer{columns=44, rows=8, revision=1}
	g: Test_Grid
	area := protocol.Rect{0,0,w,h}
	g.front = {area,pixels[:n],false}
	g.frame.pending = {area,pixels[n:2*n],false}
	g.screen.output = {area,pixels[2*n:3*n],true}
	g.reference = {area,pixels[3*n:],false}
	g.display = {endpoint=int(uintptr(&g)), extent={w,h}, columns=44, rows=8, source=&doc}
	input: term.Queue
	banner := "Zosimos v0.1\r\nzosimos> "
	m := abi.Message{op=protocol.WRITE,length=u64(len(banner))}
	copy(m.bytes[:], banner)
	term.session_request(&doc, &input, &m)
	check_grid(t, &g, .Focused)
	testing.expectf(t, g.paints == 113 && g.screen.calls == 1376, "paints=%d calls=%d",g.paints,g.screen.calls)
	for offset in ([2]int{1,0}) {
		testing.expect(t, protocol.encode_line(&m, []u8{'e'}, offset))
		term.session_request(&doc, &input, &m)
		check_grid(t, &g, .Focused)
	}
	// Moving the caret still needs only three paints and five display spans.
	testing.expectf(t, g.full_paints == 116 && g.paints == 3 && g.screen.calls == 5,
	                "full=%d selective=%d display=%d", g.full_paints, g.paints, g.screen.calls)
	check_grid(t, &g, .Focused)
	testing.expect(t, g.paints == 0 && g.screen.calls == 0)
	for mode in ([]term.Input_Mode{.Inactive,.Interrupted,.Focused}) { check_grid(t, &g, mode) }
	line: [protocol.LINE_MAX]u8
	for &c in line { c = 'x' }
	for length in ([]int{35,36,90,256,34,0}) {
		testing.expect(t, protocol.encode_line(&m, line[:length], min(34,length)))
		rc, _ := term.session_request(&doc, &input, &m)
		testing.expect(t, rc == 0)
		check_grid(t, &g, .Focused)
	}
	// Exercise every ink bound and then erase it. The full reference
	// still draws the entire cell, including its blank margins.
	for i in 0..<95 { line[i] = u8(' '+i) }
	for length in ([2]int{95,0}) {
		testing.expect(t, protocol.encode_line(&m, line[:length], length))
		rc, _ := term.session_request(&doc, &input, &m)
		testing.expect(t, rc == 0)
		check_grid(t, &g, .Focused)
	}
	for text in ([]string{"a", "\u0301中🚀", "\n1\n2\n3\n4\n5\n6\n7", "\n8", "\n9\n10"}) {
		m = abi.Message{op=protocol.WRITE,length=u64(len(text))}
		copy(m.bytes[:], text)
		rc, _ := term.session_request(&doc, &input, &m)
		testing.expect(t, rc == len(text))
		check_grid(t, &g, .Focused)
	}
}

@(test)
overlapping_damage_and_exposure_match_full_composition :: proc(t: ^testing.T) {
	pixels: [12*8]protocol.RGB
	lower: [8*6]protocol.RGB
	cover: [4*4]protocol.RGB
	stack := [2]Surface{{{2,1,8,6},lower[:],true}, {{5,2,4,4},cover[:],true}}
	screen := Test_Display{output={{0,0,12,8},pixels[:],true}}
	sink := int(uintptr(&screen))
	for &p in lower { p = {1,2,3} }
	for &p in cover { p = {4,5,6} }
	compose_region(sink, stack[:], screen.output.area, {}, test_tile)
	r := protocol.Rect{1,1,6,3}
	testing.expect(t, paint(&stack[0], r, []protocol.RGB{{7,8,9}}))
	d: Damage
	record_damage(&d, stack[0].area, r)
	compose_damage(sink, stack[:], 0, &d, {}, test_tile)
	for covered in ([2]bool{true,false}) {
		if !covered {
			stack[1].visible = false
			compose_region(sink, stack[:], stack[1].area, {}, test_tile)
		}
		expected: [12*8]protocol.RGB
		for y in 0..<8 { compose_row(stack[:], 0, u32(y), expected[y*12:][:12], {}) }
		testing.expect(t, expected == pixels)
	}
}

// Use the complete compositor as the reference, including its background
// for an attached view which has not yet published a frame.
@(test)
grid_body_matches_full_composition :: proc(t: ^testing.T) {
	w :: protocol.WINDOW_WIDTH
	h :: protocol.WINDOW_HEIGHT
	extent := protocol.Rect{0,0,w+17,h+11}
	n := int(extent.width*extent.height)
	pixels := make([]protocol.RGB, 3*n)
	defer delete(pixels)
	front := Surface{{7,5,w,h},pixels[:w*h],false}
	actual := Test_Display{output={extent,pixels[n:2*n],true}}
	reference := Test_Display{output={extent,pixels[2*n:],true}}
	bg := protocol.RGB{27,40,57}
	for pattern in 0..<4 {
		front.visible = pattern != 0
		for &p, i in front.pixels {
			p = {21,32,47}
			if pattern == 3 || (pattern == 2 && (i%w < 311 || i%w == w-1)) {
				p = {u8(i),u8(i/w),92}
			}
		}
		for damage in ([]protocol.Rect{
			{0,0,w,h}, {0,0,w,48}, {9,43,337,21}, {1,67,165,7},
			{1,67,166,8}, {2,70,26,28}, {w-1,48,1,h-48}, {w-1,h-1,1,1},
		}) {
			for &p in pixels[n:] { p = {1,2,3} }
			actual.calls, reference.calls = 0, 0
			compose_grid_body(int(uintptr(&actual)), &front, damage, bg, test_tile)
			body, visible := grid_content(damage)
			if visible {
				body.x += front.area.x
				body.y += front.area.y
				compose_region(int(uintptr(&reference)), []Surface{front}, body, bg, test_tile)
			} else {
				testing.expect(t, actual.calls == 0)
			}
			if pattern == 1 && damage.height == h {
				testing.expect(t, actual.calls > 0 && actual.calls*10 < reference.calls)
			}
			for p, i in reference.output.pixels {
				if p != actual.output.pixels[i] {
					testing.expectf(t, false, "pattern %d, damage %v, pixel %d", pattern, damage, i)
					return
				}
			}
		}
	}
}
