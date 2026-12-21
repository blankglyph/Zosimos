#+build !freestanding
package render

import "core:testing"

@(test)
absolute_projection_matches_both_pixel_axes :: proc(t: ^testing.T) {
	for scale in ([]u16{100, 125, 150, 200}) {
		m, ok := cursor_map({1920,1080}, scale)
		testing.expect(t, ok)
		for i: i64 = 0; i <= 32767; i += 1 {
			p, valid := absolute_point(m, {i,32767-i}, 32767)
			old := p
			pixel, mapped := cursor_pixel(m, &p)
			expected := [2]u32{u32((1919*i+16383)/32767), u32((1079*(32767-i)+16383)/32767)}
			if !valid || !mapped || p != old || pixel != expected {
				testing.expect_value(t, pixel, expected)
				testing.expect(t, valid && mapped && p == old)
				return
			}
		}
	}
}

@(test)
cursor_preserves_fraction_and_reverses_immediately_at_edges :: proc(t: ^testing.T) {
	m, ok := cursor_map({1920,1080}, 125)
	native, valid := cursor_map({1920,1080}, 100)
	testing.expect(t, ok && valid)
	p := Cursor_Point{min(i64),max(i64)}
	corner, mapped := cursor_pixel(m, &p)
	testing.expect(t, mapped && corner == [2]u32{0,1079} && p == Cursor_Point{0,m.last[1]})
	p[1] -= CURSOR_UNIT
	for _ in 0..<16 {
		p[0] += CURSOR_UNIT/4
		old := p
		_, _ = cursor_pixel(native, &p)
		_, _ = cursor_pixel(m, &p)
		testing.expect(t, p == old)
	}
	pixel, projected := cursor_pixel(m, &p)
	testing.expect(t, projected && pixel == [2]u32{5,1078})
}

@(test)
cursor_rejects_invalid_mapping_and_samples :: proc(t: ^testing.T) {
	_, empty := cursor_map({0,1080}, 100)
	_, huge := cursor_map({max(u32),1}, 100)
	_, zero := cursor_map({1,1}, 0)
	_, excess := cursor_map({1,1}, 801)
	testing.expect(t, !empty && !huge && !zero && !excess)
	m, ok := cursor_map({1,1}, 100)
	_, negative := absolute_point(m, {-1,0}, 32767)
	_, outside := absolute_point(m, {0,32768}, 32767)
	_, bad := absolute_point(m, {}, 0)
	p, valid := absolute_point(m, {32767,32767}, 32767)
	_, missing := cursor_pixel({}, &p)
	testing.expect(t, ok && !negative && !outside && !bad && valid && p == {} && !missing)
	wide, bound := cursor_map({65535,65535}, 1)
	last, accepted := absolute_point(wide, {65535,65535}, 65535)
	pixel, mapped := cursor_pixel(wide, &last)
	testing.expect(t, bound && accepted && mapped && pixel == [2]u32{65534,65534})
}
