package controls

import "base:intrinsics"

RGB :: [3]u8
Canvas :: struct { width,height: int, pixels: []RGB }
FONT :: #load("../../user/console/ascii.bin", string)
CW :: 13
CH :: 28
#assert(len(FONT) == 95*CW*CH)
INK :: RGB{26,46,66}
PAPER :: RGB{255,254,250}
BAR :: RGB{237,243,247}
MUTED :: RGB{72,92,108}
ACCENT :: RGB{0,97,89}
FOCUS :: RGB{186,91,12}
LINE :: RGB{190,205,211}
WHITE :: RGB{255,255,255}

fill :: proc "contextless" (c: Canvas, r: Rect, bg: RGB) {
	start,end := clamp(r.x,0,c.width),clamp(r.x+r.w,0,c.width)
	if end <= start { return }
	// One repeated tile per fill, even on an odd pitch. No alignment
	// requirement on the application's RGB canvas or the clipped origin.
	when ODIN_ARCH == .amd64 {
		V :: #simd[16]u8
		blocks: [3]V
		if end-start >= 16 {
			tile: [16]RGB
			for &color in tile { color = bg }
			blocks = transmute([3]V)tile
		}
	}
	for y in max(0,r.y)..<min(c.height,r.y+r.h) {
		row := c.pixels[y*c.width+start:][:end-start]
		i := 0
		when ODIN_ARCH == .amd64 {
			for ; i+16 <= len(row); i += 16 {
				q := cast([^]V)&row[i]
				intrinsics.unaligned_store(&q[0],blocks[0])
				intrinsics.unaligned_store(&q[1],blocks[1])
				intrinsics.unaligned_store(&q[2],blocks[2])
			}
		}
		for &p in row[i:] { p = bg }
	}
}

word :: proc "contextless" (c: Canvas, x,y: int, s: string, fg,bg: RGB) {
	font := FONT
	for ch,i in transmute([]u8)s {
		if x < 0 || y < 0 || y+CH > c.height || x+(i+1)*CW > c.width { break }
		if ch < 32 || ch > 126 { continue }
		mask := int(ch-32)*CW*CH
		for row in 0..<CH {
			for &p,col in c.pixels[(row+y)*c.width+x+i*CW:][:CW] {
				a := int(font[mask+row*CW+col])
				for k in 0..<3 { p[k] = u8((int(fg[k])*a+int(bg[k])*(255-a)+127)/255) }
			}
		}
	}
}

control :: proc "contextless" (c: Canvas, r: Rect, s: string, enabled,focused: bool) {
	bg := ACCENT if enabled else BAR
	fg := WHITE if enabled else MUTED
	fill(c,r,FOCUS if focused else LINE)
	fill(c,{r.x+2,r.y+2,r.w-4,r.h-4},bg)
	word(c,r.x+(r.w-len(s)*CW)/2,r.y+(r.h-CH)/2,s,fg,bg)
}

SELECTED :: RGB{181,225,215}

paint :: proc "contextless" (c: Canvas, f: ^Frame, focus: u16) {
	if f.failed { return }
	for item in f.items[:f.count] {
		r := item.box
		switch item.role {
		case .Text:
		case .Label: word(c,r.x,r.y,item.label,INK,BAR)
		case .Button,.Menu,.Item,.Answer:
			if item.role == .Item {
				fill(c,r,INK)
				r = {r.x+2,r.y+2,r.w-4,r.h-4}
			}
			control(c,r,item.label,item.enabled,focus == item.key)
		}
	}
}
