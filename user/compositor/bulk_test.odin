#+build !freestanding
package compositor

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
	output: Frame_Output
	frame := Copy_Frame{focus_request=9}
	p := protocol.Bulk_Frame{version=protocol.BULK_VERSION,selection=9}
	p.damage.count = 1
	p.damage.rects[0] = {0,0,1,1}
	testing.expect(t, check_bulk(&output, &frame, &front, &p) == abi.INVALID)
	p.damage.rects[0] = {0,0,protocol.WINDOW_WIDTH,protocol.WINDOW_HEIGHT}
	p.selection = 8
	testing.expect(t, check_bulk(&output, &frame, &front, &p) == abi.DENIED)
	p.selection = 9
	src[1] = {1,2,3}
	testing.expect(t, check_bulk(&output, &frame, &front, &p) == 0)
	retain_bulk(&output, &frame, &front, &p, src)
	testing.expect(t, check_bulk(&output, &frame, &front, &p) == abi.BUSY)
	testing.expect(t, !acknowledged(&output, &frame, 2) && acknowledged(&output, &frame, 1, 9))
	testing.expect(t, check_bulk(&output, &frame, &front, &p) == abi.DENIED)
	p.base, p.selection = 2, 0
	p.damage.rects[0] = {0,0,1,1}
	testing.expect(t, check_bulk(&output, &frame, &front, &p) == abi.INVALID)
	p.base = 1
	p.damage.count = 2
	p.damage.rects[1] = {1,1,max(u32),1}
	testing.expect(t, check_bulk(&output, &frame, &front, &p) == abi.INVALID)
	p.damage.count = len(p.damage.rects)+1
	testing.expect(t, check_bulk(&output, &frame, &front, &p) == abi.INVALID)
	p.damage.count = 1
	src[0], src[1] = {4,5,6}, {}
	testing.expect(t, check_bulk(&output, &frame, &front, &p) == 0)
	retain_bulk(&output, &frame, &front, &p, src)
	testing.expect(t, front.pixels[0] == {4,5,6} && front.pixels[1] == {1,2,3})
	testing.expect(t, acknowledged(&output, &frame, 2) && retire_surface(&front, &frame))
	testing.expect(t, pixels[0] == {} && pixels[1] == {} && src[0] == {4,5,6})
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
