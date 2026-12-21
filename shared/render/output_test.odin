#+build !freestanding
package render

import "core:testing"
import "os:protocol"

test_ticket :: proc (sequence: u64) -> Output_Ticket {
	return {1, sequence, {7,8,sequence}}
}

one_region :: proc (rect: protocol.Rect) -> protocol.Regions {
	d: protocol.Regions
	d.count, d.rects[0] = 1, rect
	return d
}

@(test)
output_checks_all_ranges_before_repair :: proc (t: ^testing.T) {
	a, b: [6]protocol.RGB
	src: [7]protocol.RGB
	for &p, i in src { p[0] = u8(i+1) }
	_, aliased := start_output(1, {2,2}, a[:], a[1:])
	_, short := start_output(1, {3,2}, a[:], b[:5])
	_, huge := start_output(1, {max(u32),max(u32)}, a[:], b[:])
	pair, ok := start_output(1, {3,2}, a[:], b[:])
	testing.expect(t, !aliased && !short && !huge && ok)
	full := one_region({0,0,3,2})
	one := one_region({1,1,1,1})
	first := test_ticket(1)
	testing.expect(t, !stage_output(&pair, first, 0, src[:], 4, &one))
	testing.expect(t, !stage_output(&pair, first, 0, src[:], 2, &full))
	testing.expect(t, !stage_output(&pair, first, 0, src[:6], 4, &full))
	testing.expect(t, !stage_output(&pair, first, 0, src[:], max(u32), &full))
	testing.expect(t, stage_output(&pair, first, 0, src[:], 4, &full))
	testing.expect(t, finish_output(&pair, first, true))
	testing.expect(t, a == {} && b[3][0] == 5 && b[5][0] == 7)
	next := test_ticket(2)
	for count in ([]int{-1,0,17}) {
		invalid := one
		invalid.count = count
		testing.expect(t, !stage_output(&pair, next, 1, src[:], 4, &invalid))
	}
	for r in ([]protocol.Rect{{}, {2,1,2,1}, {0,1,1,max(u32)}, {max(u32),0,1,1}}) {
		invalid := one
		invalid.count, invalid.rects[1] = 2, r
		testing.expect(t, !stage_output(&pair, next, 1, src[:], 4, &invalid))
	}
	testing.expect(t, a == {} && !pair.pending && pair.last == first)
}

@(test)
output_waits_for_exact_confirmation :: proc (t: ^testing.T) {
	a, b, src: [2]protocol.RGB
	pair, ok := start_output(1, {2,1}, a[:], b[:])
	full := one_region({0,0,2,1})
	ticket := test_ticket(1)
	src[0][0] = 42
	testing.expect(t, ok && stage_output(&pair, ticket, 0, src[:], 2, &full))
	src = {} // The source loan may end before the device finishes.
	for wrong in ([]Output_Ticket{{2,1,ticket.frame}, test_ticket(2), {1,1,{7,9,1}}}) {
		testing.expect(t, !finish_output(&pair, wrong, true))
	}
	testing.expect(t, !stage_output(&pair, test_ticket(2), 0, src[:], 2, &full))
	testing.expect(t, pair.pending && pair.confirmed == 0 && pair.front[0] == {})
	testing.expect(t, finish_output(&pair, ticket, true) && pair.front[0][0] == 42)
	testing.expect(t, !finish_output(&pair, ticket, true))
	testing.expect(t, !stage_output(&pair, ticket, 0, src[:], 2, &full))
}

@(test)
output_rejection_repairs_abandoned_pixels :: proc (t: ^testing.T) {
	a, b, src: [2]protocol.RGB
	pair, ok := start_output(1, {2,1}, a[:], b[:])
	full := one_region({0,0,2,1})
	left := one_region({0,0,1,1})
	right := one_region({1,0,1,1})
	testing.expect(t, ok && stage_output(&pair, test_ticket(1), 0, src[:], 2, &full))
	testing.expect(t, finish_output(&pair, test_ticket(1), true))
	src[0][0], src[1][0] = 42, 99
	testing.expect(t, stage_output(&pair, test_ticket(2), 1, src[:], 2, &left))
	testing.expect(t, finish_output(&pair, test_ticket(2), false))
	testing.expect(t, pair.confirmed == 1 && pair.front[0] == {})
	testing.expect(t, !stage_output(&pair, test_ticket(2), 1, src[:], 2, &right))
	testing.expect(t, !stage_output(&pair, test_ticket(3), 2, src[:], 2, &right))
	testing.expect(t, stage_output(&pair, test_ticket(3), 1, src[:], 2, &right))
	testing.expect(t, finish_output(&pair, test_ticket(3), true))
	testing.expect(t, pair.front[0] == {} && pair.front[1][0] == 99)

	replacement, fresh := start_output(2, {2,1}, a[:], b[:])
	next := test_ticket(4)
	testing.expect(t, fresh && !stage_output(&replacement, next, 0, src[:], 2, &full))
	next.generation = 2
	testing.expect(t, !stage_output(&replacement, next, 3, src[:], 2, &left))
	testing.expect(t, stage_output(&replacement, next, 0, src[:], 2, &full))
	testing.expect(t, finish_output(&replacement, next, true) && replacement.front[0][0] == 42)
}

@(test)
output_damage_matches_full_redraw :: proc (t: ^testing.T) {
	a, b, scratch, reference: [48]protocol.RGB
	lower: [20]protocol.RGB
	upper: [9]protocol.RGB
	cursor := [1]protocol.RGB{{255,255,255}}
	for &p, i in upper { p = {0,u8(i+1),0} }
	layers := [3]Surface{{{1,1,5,4},lower[:],true}, {{2,1,3,3},upper[:],true}, {{3,2,1,1},cursor[:],true}}
	pair, ok := start_output(1, {8,6}, a[:], b[:])
	testing.expect(t, ok)
	for step in 0..<5 {
		damage := one_region({0,0,8,6})
		switch step {
		case 0, 1:
			for &p, i in lower { p = {u8(1+i+step*5),0,0} }
			if step == 1 { damage = one_region(layers[0].area) }
		case 2, 3:
			// Drag the upper surface and then move the one-pixel cursor.
			index := step-1
			damage = one_region(layers[index].area)
			layers[index].area.x += 2
			layers[index].area.y += 1
			damage.count, damage.rects[1] = 2, layers[index].area
		case 4:
			layers[1].visible = false
			damage = one_region(layers[1].area)
		}
		// Poison untouched pixels so an accidental full copy fails.
		for &p in scratch { p = {55,66,77} }
		for r in damage.rects[:damage.count] {
			for y in r.y..<r.y+r.height {
				compose_row(layers[:], r.x, y, scratch[y*8+r.x:][:r.width], {})
			}
		}
		ticket := test_ticket(u64(step+1))
		testing.expect(t, stage_output(&pair, ticket, pair.confirmed, scratch[:], 8, &damage))
		for p, i in pair.front { testing.expect(t, p == reference[i]) }
		testing.expect(t, finish_output(&pair, ticket, true))
		for y: u32 = 0; y < 6; y += 1 {
			compose_row(layers[:], 0, y, reference[8*y:][:8], {})
		}
		for p, i in pair.front { testing.expect_value(t, p, reference[i]) }
	}
}
