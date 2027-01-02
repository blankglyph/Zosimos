#+build !freestanding
package display

import "core:testing"
import "os:abi"
import "os:protocol"

@(test)
complete_row_conversion_matches_scalar_without_touching_padding :: proc(t: ^testing.T) {
	src: [1920*3+16]protocol.RGB
	for &p, i in src { p = {u8(i*13+17), u8(i*19+3), u8(i*7+53)} }
	before := src
	canvas, want: [1925*3+16]u32
	for w in 1..=37 {
		width := w if w<=35 else 1883+w
		for start in 1..=4 {
			stride := width+start
			pixels := src[start:][:width*3]
			for format in ([]u32{abi.RGBX, abi.BGRX}) {
				for &p in canvas { p = 0xdefabcd1 }
				want = canvas
				s := Scanout{{u32(width),3,u32(stride),format},canvas[start:][:stride*3]}
				id := protocol.Frame_Id{4,2,71}
				state: Final_State
				testing.expect(t, arm_image(&state,id))
				testing.expect(t, !fill_image(&state,id,&s,pixels[:len(pixels)-1]))
				testing.expect(t, canvas == want && !state.filled)
				for y in 0..<3 {
					for x in 0..<width {
						want[start+y*stride+x] = pixel(format,pixels[y*width+x])
					}
				}
				testing.expect(t, fill_image(&state,id,&s,pixels) && state.filled)
				testing.expect(t, canvas == want && src == before)
				testing.expect(t, !fill_image(&state,id,&s,src[:width*3]) && canvas == want)
			}
		}
	}
}
