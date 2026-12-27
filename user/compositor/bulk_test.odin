#+build !freestanding
package compositor

import "core:slice"
import "core:testing"
import "os:abi"
import "os:protocol"
import term "os:terminal"

@(test)
bulk_validates_before_replacing_a_retained_image :: proc(t: ^testing.T) {
	pixels := make([]protocol.RGB, 2*protocol.WINDOW_PIXELS)
	defer delete(pixels)
	src := pixels[protocol.WINDOW_PIXELS:]
	front := Surface{{88,27,protocol.WINDOW_WIDTH,protocol.WINDOW_HEIGHT},pixels[:protocol.WINDOW_PIXELS],false}
	expected := make([]protocol.RGB, protocol.WINDOW_PIXELS)
	defer delete(expected)
	output: Frame_Output
	frame := Copy_Frame{focus_request=9}
	p := protocol.Bulk_Frame{version=protocol.BULK_VERSION,selection=9}
	p.damage.count = 1
	p.damage.rects[0] = {0,0,1,1}
	when abi.OFFLINE_KIT {
		// Even a matching tag is denied before damage validation.
		testing.expect_value(t, check_bulk(&output, &frame, &front, &p), abi.DENIED)
		p.selection = 0
	}
	testing.expect(t, check_bulk(&output, &frame, &front, &p) == abi.INVALID)
	p.damage.count = 0
	testing.expect_value(t, check_bulk(&output, &frame, &front, &p), abi.INVALID)
	p.damage.count = 1
	p.damage.rects[0] = {0,0,protocol.WINDOW_WIDTH,protocol.WINDOW_HEIGHT}
	p.selection = 8
	testing.expect(t, check_bulk(&output, &frame, &front, &p) == abi.DENIED)
	p.selection = 9
	when abi.OFFLINE_KIT {
		testing.expect_value(t, check_bulk(&output, &frame, &front, &p), abi.DENIED)
		p.selection = 0
	}
	testing.expect(t, !front.visible && slice.equal(front.pixels, expected) && output == {})
	testing.expect(t, frame.phase == .Free && frame.sequence == 0 && frame.published == 0 && frame.focus_request == 9)

	src[0], src[1], src[len(src)-1] = {7,8,9}, {1,2,3}, {10,11,12}
	copy(expected, src)
	if !testing.expect_value(t, check_bulk(&output, &frame, &front, &p), 0) { return }
	retain_bulk(&output, &frame, &front, &p, src)
	// The view can reuse its source immediately. The front is still in use.
	src[0], src[1], src[len(src)-1] = {4,5,6}, {}, {}
	testing.expect(t, check_bulk(&output, &frame, &front, &p) == abi.BUSY)
	testing.expect(t, !retire_surface(&front, &frame) && front.visible && slice.equal(front.pixels, expected))
	other := frame
	tag, ok := acknowledge_display(&output, &other, 1)
	testing.expect(t, !ok && tag == 0)
	testing.expect(t, !acknowledged(&output, &frame, 2))
	testing.expect(t, output == {&frame,1} && frame.phase == .Presenting && frame.published == 0)
	when abi.OFFLINE_KIT {
		testing.expect(t, frame.activation == 0 && frame.focus_request == 9)
		testing.expect(t, acknowledged(&output, &frame, 1, 0) && frame.focus_request == 9)
		p.selection = 9
	} else {
		testing.expect(t, frame.activation == 9 && frame.focus_request == 0)
		testing.expect(t, acknowledged(&output, &frame, 1, 9))
	}
	testing.expect(t, output == {} && frame.phase == .Free && frame.published == 1 && frame.activation == 0)
	testing.expect(t, check_bulk(&output, &frame, &front, &p) == abi.DENIED)
	testing.expect(t, front.visible && slice.equal(front.pixels, expected))

	p.base, p.selection = 2, 0
	p.damage.rects[0] = {0,0,1,1}
	testing.expect(t, check_bulk(&output, &frame, &front, &p) == abi.INVALID)
	testing.expect(t, slice.equal(front.pixels, expected))
	p.base = 1
	p.damage.count = 2
	p.damage.rects[1] = {1,1,max(u32),1}
	testing.expect(t, check_bulk(&output, &frame, &front, &p) == abi.INVALID)
	// The valid first rectangle must not leak out of the rejected list.
	testing.expect(t, slice.equal(front.pixels, expected))
	p.damage.count = len(p.damage.rects)+1
	testing.expect(t, check_bulk(&output, &frame, &front, &p) == abi.INVALID)
	testing.expect(t, front.visible && slice.equal(front.pixels, expected))
	testing.expect(t, output == {} && frame.phase == .Free && frame.sequence == 1 && frame.published == 1)

	p.damage.count = 1
	if !testing.expect_value(t, check_bulk(&output, &frame, &front, &p), 0) { return }
	retain_bulk(&output, &frame, &front, &p, src)
	testing.expect(t, front.pixels[0] == {4,5,6} && front.pixels[1] == {1,2,3})
	expected[0] = {4,5,6}
	testing.expect(t, slice.equal(front.pixels, expected))
	testing.expect(t, !acknowledged(&output, &frame, 1) && !retire_surface(&front, &frame))
	testing.expect(t, frame.published == 1 && frame.activation == 0 && output == {&frame,2})
	testing.expect(t, acknowledged(&output, &frame, 2))
	tag, ok = acknowledge_display(&output, &frame, 2)
	testing.expect(t, !ok && tag == 0)
	when abi.OFFLINE_KIT {
		// Only the scene's exact cue can consume the pending request.
		k := Keyboard{revision=9}
		testing.expect(t, !confirm_retained({9,1}, &k, &frame, true))
		testing.expect(t, confirm_retained({9,2}, &k, &frame, true) && frame.focus_request == 0)
		testing.expect(t, !confirm_retained({9,2}, &k, &frame, true))
	}
	testing.expect(t, frame.published == 2 && check_bulk(&output, &frame, &front, &p) == abi.INVALID)
	testing.expect(t, slice.equal(front.pixels, expected))
	testing.expect(t, retire_surface(&front, &frame))
	testing.expect(t, pixels[0] == {} && pixels[1] == {} && src[0] == {4,5,6})
	testing.expect(t, pixels[protocol.WINDOW_PIXELS-1] == {} && front.pixels == nil && !front.visible)
	testing.expect(t, frame.sequence == 2 && frame.published == 0 && frame.focus_request == 0)
}

@(test)
bulk_selection_can_be_superseded_while_the_image_drains :: proc(t: ^testing.T) {
	pixels := make([]protocol.RGB, 2*protocol.WINDOW_PIXELS)
	defer delete(pixels)
	src := pixels[protocol.WINDOW_PIXELS:]
	front := Surface{{88,27,protocol.WINDOW_WIDTH,protocol.WINDOW_HEIGHT},pixels[:protocol.WINDOW_PIXELS],true}
	// Start with a confirmed binding, as required by the scene before selection.
	frames := [1]Copy_Frame{{sequence=4,published=4}}
	f := &frames[0]
	k := Keyboard{revision=8}
	output: Frame_Output
	for supersede in ([2]bool{false,true}) {
		selection := u64(prepare_selection(&k, frames[:], 1))
		testing.expect(t, selection == k.revision && f.focus_request == selection)
		p := protocol.Bulk_Frame{version=protocol.BULK_VERSION,base=f.published,selection=selection}
		p.damage.count, p.damage.rects[0] = 1, {0,80,1,1}
		when abi.OFFLINE_KIT {
			testing.expect_value(t, check_bulk(&output, f, &front, &p), abi.DENIED)
			p.selection = 0
		}
		if !testing.expect_value(t, check_bulk(&output, f, &front, &p), 0) { return }
		at :: 80*protocol.WINDOW_WIDTH
		src[at] = {u8(selection),2,3}
		retain_bulk(&output, f, &front, &p, src)
		cue := Retained_Cue{selection,p.base+1}
		when abi.OFFLINE_KIT {
			testing.expect(t, !confirm_retained(cue, &k, f, true) && f.focus_request == selection)
		} else {
			testing.expect(t, f.activation == selection && f.focus_request == 0)
		}

		if supersede {
			testing.expect(t, prepare_selection(&k, frames[:], 1) == int(selection+1))
		} else {
			cancel_selection(frames[:])
		}
		testing.expect(t, f.activation == 0 && !retire_surface(&front, f))
		testing.expect(t, acknowledged(&output, f, cue.image, 0) && f.published == cue.image)
		testing.expect(t, front.pixels[at] == src[at] && k.target == 0)
		testing.expect(t, f.focus_request == (selection+1 if supersede else 0))
		when abi.OFFLINE_KIT {
			testing.expect(t, !confirm_retained(cue, &k, f, true))
			if supersede {
				// The scene can present a fresh cue on this image without a client repaint.
				next := Retained_Cue{k.revision,f.published}
				testing.expect(t, confirm_retained(next, &k, f, true) && f.focus_request == 0)
			}
		}
	}
}

@(test)
reuse_only_exact_bitmap_rows_in_overlap_safe_order :: proc(t: ^testing.T) {
	pixels := make([]protocol.RGB, protocol.WINDOW_PIXELS)
	defer delete(pixels)
	s := Surface{{0,0,protocol.WINDOW_WIDTH,protocol.WINDOW_HEIGHT},pixels,true}
	view := term.Terminal{left=44,top=92}
	for shift in ([4]int{-2,-1,1,2}) {
		old, next := term.Grid_Image{mode=.Inactive}, term.Grid_Image{mode=.Inactive}
		for &line, y in old.cells {
			line[1].value, line[42].value = rune('a'+y), rune('A'+y)
		}
		for &line, y in next.cells {
			if y+shift >= 0 && y+shift < len(old.cells) { line = old.cells[y+shift] }
		}
		old.mode = .Focused
		testing.expect(t, find_rows(&old, &next).count == 0)
		old.mode = .Inactive
		move := find_rows(&old, &next)
		testing.expect(t, move == {max(shift,0),max(-shift,0),len(old.cells)-abs(shift)})
		for &px, i in pixels { px = {u8(i%251),u8(i/protocol.WINDOW_WIDTH),73} }
		damage: Damage
		move_rows(&s, &damage, &view, &old, &next, move)
		r := damage.rects[0]
		testing.expect(t, damage.count == 1 && r == {57,u32(92+move.to*28),546,u32(move.count*28)})
		for px, i in pixels {
			x, y := u32(i%protocol.WINDOW_WIDTH), u32(i/protocol.WINDOW_WIDTH)
			src := i
			if x >= r.x && x < r.x+r.width && y >= r.y && y < r.y+r.height {
				src += shift*28*protocol.WINDOW_WIDTH
			}
			if px != (protocol.RGB{u8(src%251),u8(src/protocol.WINDOW_WIDTH),73}) {
				testing.expect(t, false)
				break
			}
		}
		testing.expect(t, find_rows(&old, &next).count == 0)
	}
}
