#+build !freestanding
package compositor

import "core:testing"
import "os:protocol"
import "os:render"

@(test)
cursor_and_hit_test_share_the_divider_pixel :: proc(t: ^testing.T) {
	extent := protocol.Extent{1920,1080}
	m, ok := render.cursor_map(extent, 125)
	testing.expect(t, ok)
	stack := []Surface{{area={0,0,960,1080},visible=true}, {area={960,0,960,1080},visible=true}}
	for i: i64 = 0; i < 2; i += 1 {
		p, valid := render.absolute_point(m, {16383+i,16384}, 32767)
		pixel, mapped := render.cursor_pixel(m, &p)
		testing.expect(t, valid && mapped && hit_test(stack, pixel[0], pixel[1]) == int(i)+1)
		for shape in ([]Cursor_Shape{system_arrow(), {{3,3},{1,1}," . .#. . "}}) {
			sprite, placed := place_cursor(extent, pixel, shape)
			testing.expect(t, placed)
			row := [2]protocol.RGB{{1,2,3},{1,2,3}}
			cursor_row(sprite, 959, pixel[1], row[:])
			testing.expect(t, row[i] == {} && row[1-i] != {})
		}
	}
}

@(test)
cursor_clips_mask_at_corners_without_shifting_hotspot :: proc(t: ^testing.T) {
	shape := Cursor_Shape{{3,3},{1,1},"....#...."}
	for corner in ([]Point{{0,0},{3,0},{0,3},{3,3}}) {
		sprite, ok := place_cursor({4,4}, corner, shape)
		testing.expect(t, ok && sprite.area.width == 2 && sprite.area.height == 2)
		for y: u32 = 0; y < 4; y += 1 {
			row := [4]protocol.RGB{ {1,2,3}, {1,2,3}, {1,2,3}, {1,2,3} }
			cursor_row(sprite, 0, y, row[:])
			for c, x in row {
				if (Point{u32(x),y} == corner) {
					testing.expect(t, c == {})
				} else if abs(x-int(corner[0])) <= 1 && abs(int(y)-int(corner[1])) <= 1 {
					testing.expect(t, c == protocol.RGB{255,255,255})
				} else {
					testing.expect(t, c == protocol.RGB{1,2,3})
				}
			}
		}
	}
	_, outside := place_cursor({4,4}, {4,0}, shape)
	_, bad := place_cursor({4,4}, {}, {{1,1},{1,0},"#"})
	_, short := place_cursor({4,4}, {}, {{4,4},{},"#"})
	testing.expect(t, !outside && !bad && !short)
}

@(test)
cursor_overlay_repairs_from_current_clean_content :: proc(t: ^testing.T) {
	sprite, ok := place_cursor({32,20}, {2,1}, system_arrow())
	testing.expect(t, ok)
	pixels := [4]protocol.RGB{{1,2,3},{4,5,6},{7,8,9},{10,11,12}}
	stack := []Surface{{{2,3,4,1}, pixels[:], true}}
	row: [4]protocol.RGB
	compose_row(stack, 2, 3, row[:], {})
	cursor_row(sprite, 2, 3, row[:])
	testing.expect(t, row[0] == {} && row[1] == protocol.RGB{255,255,255} && row[2] == {} && row[3] == pixels[3])
	pixels[1] = {12,23,34}
	compose_row(stack, 2, 3, row[:], {})
	moved, valid := place_cursor({32,20}, {28,1}, system_arrow())
	cursor_row(moved, 2, 3, row[:])
	testing.expect(t, valid && row == pixels)
}
