#+build !freestanding
package compositor

import "core:testing"
import "os:protocol"
import "os:render"

@(test)
stationary_press_waits_for_the_new_shape :: proc(t: ^testing.T) {
	surfaces := []Surface{{area={630,368,660,344},visible=true}}
	scene := Pointer_Scene{surfaces=surfaces,windows={ids={1,0,{}}},header=48,layouts={1,0,{}}}
	arrow := protocol.Cursor_Update{protocol.CURSOR_ARROW,{1020,505}}
	text := protocol.Cursor_Update{protocol.CURSOR_TEXT,arrow.pixel}
	c := Scene_Point{last=arrow,shown=arrow}
	q := Point_Question{version=POINT_VERSION,absolute=1,count=1,ticket=1}
	q.samples[0] = {{1,protocol.POINTER_LEFT,1},21}
	a: Point_Answer
	testing.expect(t,resolve_points(&c,{1920,1080},&scene,3,&q,&a))
	testing.expect(t,c.pending == text && a.results[0].slot == 0)
	c.shown, c.flight, c.pending = text,arrow,{}
	testing.expect(t,resolve_points(&c,{1920,1080},&scene,3,&q,&a))
	testing.expect(t,a.results[0].slot == 0)
	c.flight = {}
	testing.expect(t,resolve_points(&c,{1920,1080},&scene,3,&q,&a))
	testing.expect(t,a.results[0].slot == 1 && a.results[0].hit.local == {390,137})
	q.count, q.reset = 0,1
	testing.expect(t,resolve_points(&c,{1920,1080},&scene,3,&q,&a))
	testing.expect(t,c.pending.shape == protocol.CURSOR_HIDE && c.last == c.pending)
}

@(test)
native_shapes_keep_the_hit_pixel :: proc(t: ^testing.T) {
	extent := protocol.Extent{1920,1080}
	m, ok := render.cursor_map(extent, 100)
	if !testing.expect(t, ok) { return }
	stack := []Surface{{area={0,0,960,1080},visible=true}, {area={960,0,960,1080},visible=true}}
	scene := Pointer_Scene{surfaces=stack,layouts={1,1,{}}}
	left, right := bind_window(&scene.windows, 0), bind_window(&scene.windows, 1)

	// Independent anchors and black stroke endpoints distinguish the two diagonals.
	Glyph :: struct { name: string, shape: Cursor_Shape, anchor, a, b, white: Point }
	glyphs := []Glyph{
		{"arrow", render.system_arrow(), {0,0}, {0,13}, {10,10}, {1,2}},
		{"text", render.system_ibeam(), {4,7}, {1,1}, {7,13}, {3,7}},
		{"EW", render.system_resize_horizontal(), {5,3}, {1,3}, {9,3}, {5,2}},
		{"NS", render.system_resize_vertical(), {3,5}, {3,1}, {3,9}, {2,5}},
		{"NW-SE", render.system_resize_nw_se(), {5,5}, {1,1}, {9,9}, {4,5}},
		{"NE-SW", render.system_resize_ne_sw(), {5,5}, {9,1}, {1,9}, {6,5}},
	}
	for g in glyphs {
		s := g.shape
		w, h := s.size[0], s.size[1]
		if !testing.expectf(t, w <= 12 && h <= 16 && len(s.mask) == int(w*h) &&
		                    s.hotspot == g.anchor, "%s bounds or hotspot %v", g.name, s) { return }
		for p in ([]Point{g.anchor,g.a,g.b}) {
			testing.expectf(t, p[0] < w && p[1] < h && s.mask[p[1]*w+p[0]] == '#',
			                "%s missing ink at %v", g.name, p)
		}
		x, y := g.white[0], g.white[1]
		testing.expectf(t, x < w && y < h && s.mask[y*w+x] == '.', "%s missing contrast at %v",g.name,g.white)
		for c in s.mask {
			testing.expectf(t, c == '#' || c == '.' || c == ' ', "%s unexpected mask character %c", g.name, c)
		}
	}

	for p in ([]Point{{0,0},{1919,0},{0,1079},{1919,1079},{0,540},{1919,540},
	                  {960,0},{960,1079},{959,540},{960,540}}) {
		c: Scene_Point
		for v, axis in p {
			_, valid := move_point(&c,m,POINT_CONSOLE,{3,u16(axis),v*32767/extent[axis]})
			testing.expect(t,valid)
		}
		hit := pointer_hit(&scene,nil,c.last.pixel)
		testing.expectf(t, c.last.pixel == p && hit.window == (left if p[0] < 960 else right) &&
		                hit.local == Point{p[0]%960,p[1]}, "native %v reached %v at %v", p, hit, c.last.pixel)
		for g in glyphs {
			sprite, placed := place_cursor(extent,c.last.pixel,g.shape)
			if !testing.expectf(t, placed, "%s rejected at %v", g.name, p) { return }
			row := [1]protocol.RGB{{37,61,89}}
			cursor_row(sprite,p[0],p[1],row[:])
			testing.expectf(t, row[0] == {}, "%s missed hit pixel %v, got %v", g.name,p,row[0])
		}
	}
}
