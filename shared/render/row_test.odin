#+build !freestanding
package render

import "core:testing"
import "os:protocol"

@(test)
row_fill_matches_clipped_stacking_with_arbitrary_alignment :: proc(t: ^testing.T) {
	pixels: [96]protocol.RGB
	for &p, i in pixels { p = {u8(i*11),u8(i*7),u8(i*3)} }
	background := protocol.RGB{239,7,125}
	canvas, want: [1920+32]protocol.RGB
	for w in 0..=37 {
		width := w if w<=35 else 1883+w
		for start in 1..=16 {
			for &p in canvas { p = {13,52,17} }
			want = canvas
			dst := canvas[start:][:width]
			low := Surface{{1,5,17,2},pixels[:34],true}
			top := Surface{{10,6,15,1},pixels[40:55],true}
			hidden := Surface{{10,6,15,1},pixels[:15],false}
			for y in u32(4)..=7 {
				for x in 0..<width {
					i := x+3
					p := background
					if y>=5 && y<7 && i<18 { p=pixels[int(y-5)*17+i-1] }
					if y==6 && i>=10 && i<25 { p=pixels[i+30] }
					want[start+x] = p
				}
				compose_row([]Surface{low,top,hidden},3,y,dst,background)
				testing.expect(t,canvas == want)
				for x in 0..<width {
					i := x+3
					if y==6 && i<10 { want[start+x]=pixels[21+i-1] }
				}
				crop := Surface{low.area,pixels[:42],true}
				compose_row([]Bound_Layer{{crop,21},{top,15},{hidden,15}},3,y,dst,background)
				testing.expect(t,canvas == want)
			}
		}
	}
}
