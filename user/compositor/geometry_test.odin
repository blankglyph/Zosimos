#+build !freestanding
package compositor

import "core:testing"
import "os:protocol"
import "os:render"

@(test)
geometry_moves_retained_content_and_defers_costly_resize :: proc(t: ^testing.T) {
	g, ok := start_geometry(5, 7, {100,60}, {2,2,40,25})
	testing.expect(t, ok && preview_geometry(&g, {10,6,40,25}, false))
	move, ready := next_geometry(&g, false)
	ticket := render.Output_Ticket{7,1,{1,2,3}}
	testing.expect(t, ready && !move.resize && stage_geometry(&g, move, {40,25}, ticket))
	testing.expect(t, g.confirmed.x == 2 && finish_geometry(&g, ticket, true))
	testing.expect(t, g.confirmed.x == 10)
	for x: u32 = 41; x <= 80; x += 1 {
		testing.expect(t, preview_geometry(&g, {10,6,x,25}, false))
		_, sent := next_geometry(&g, false)
		testing.expect(t, !sent && g.serial == 1)
	}
	testing.expect(t, preview_geometry(&g, g.desired, true))
	resize, sent := next_geometry(&g, false)
	testing.expect(t, sent && resize.resize && resize.area.width == 80)
	testing.expect(t, !stage_geometry(&g, resize, {80,25}, ticket))
	testing.expect(t, reject_geometry(&g, resize) && g.confirmed == move.area && g.desired == move.area)
}

@(test)
geometry_limits_work_and_prioritizes_release :: proc(t: ^testing.T) {
	g, ok := start_geometry(5, 7, {100,60}, {2,2,40,25})
	testing.expect(t, ok && preview_geometry(&g, {2,2,80,25}, false))
	first, sent := next_geometry(&g, true)
	testing.expect(t, sent && first.resize)
	for i in 0..<1000 {
		testing.expect(t, preview_geometry(&g, {2,2,u32(20+i%60),25}, false))
		_, busy := next_geometry(&g, true)
		testing.expect(t, !busy && g.active == first)
	}
	testing.expect(t, preview_geometry(&g, {2,2,30,25}, true))
	ticket := render.Output_Ticket{7,1,{1,2,3}}
	testing.expect(t, !stage_geometry(&g, first, {80,25}, ticket))
	testing.expect(t, reject_geometry(&g, first))
	final, ready := next_geometry(&g, false)
	testing.expect(t, ready && final.serial == 2 && final.area.width == 30)
	testing.expect(t, !reject_geometry(&g, first) && !stage_geometry(&g, final, {80,25}, ticket))
	testing.expect(t, stage_geometry(&g, final, {30,25}, ticket))
	testing.expect(t, !reject_geometry(&g, final))
	testing.expect(t, finish_geometry(&g, ticket, false) && g.confirmed.width == 40)
	testing.expect(t, g.desired == g.confirmed && !finish_geometry(&g, ticket, true))
}

@(test)
geometry_follows_the_confirmed_image_during_a_reversal :: proc(t: ^testing.T) {
	a, b, src: [8]protocol.RGB
	pair, valid := render.start_output(7, {4,2}, a[:], b[:])
	g, ok := start_geometry(5, 7, pair.extent, {0,0,2,2})
	testing.expect(t, valid && ok && preview_geometry(&g, {0,0,3,2}, false))
	change, sent := next_geometry(&g, true)
	ticket := render.Output_Ticket{7,1,{1,2,3}}
	damage: protocol.Regions
	damage.count, damage.rects[0] = 1, {0,0,4,2}
	src[2] = {12,34,56}
	testing.expect(t, sent && stage_geometry(&g, change, {3,2}, ticket))
	testing.expect(t, render.stage_output(&pair, ticket, 0, src[:], 4, &damage))
	testing.expect(t, preview_geometry(&g, {0,0,1,2}, true))
	stale := ticket
	stale.frame.sequence += 1
	testing.expect(t, !finish_geometry(&g, stale, true) && !render.finish_output(&pair, stale, true))
	testing.expect(t, pair.front[2] == {} && g.confirmed.width == 2)
	testing.expect(t, render.finish_output(&pair, ticket, true) && finish_geometry(&g, ticket, true))
	testing.expect(t, pair.front[2] == src[2] && g.confirmed.width == 3)
	next, ready := next_geometry(&g, false)
	testing.expect(t, ready && next.area.width == 1)
	cancel_geometry(&g)
	testing.expect(t, g.confirmed.width == 3 && g.desired == g.confirmed)
}

@(test)
geometry_cancellation_and_replacement_retire_old_work :: proc(t: ^testing.T) {
	g, ok := start_geometry(5, 7, {100,60}, {2,2,40,25})
	testing.expect(t, ok && preview_geometry(&g, {2,2,80,25}, false))
	first, sent := next_geometry(&g, true)
	cancel_geometry(&g)
	testing.expect(t, sent && preview_geometry(&g, first.area, true))
	second, ready := next_geometry(&g, true)
	ticket := render.Output_Ticket{7,1,{1,2,3}}
	testing.expect(t, ready && !stage_geometry(&g, first, {80,25}, ticket))
	testing.expect(t, stage_geometry(&g, second, {80,25}, ticket))
	cancel_geometry(&g)
	testing.expect(t, g.generation == 0 && !finish_geometry(&g, ticket, true))
	testing.expect(t, !preview_geometry(&g, first.area, true))
	for replacement in ([]Window_Geometry{
		{window=6, generation=7, extent=g.extent, confirmed=g.confirmed},
		{window=5, generation=8, extent=g.extent, confirmed=g.confirmed},
	}) {
		fresh := replacement
		testing.expect(t, preview_geometry(&fresh, first.area, true))
		change, offered := next_geometry(&fresh, true)
		testing.expect(t, offered && change.serial == first.serial)
		testing.expect(t, !stage_geometry(&fresh, first, {80,25}, ticket))
	}
}

@(test)
geometry_checks_extent_and_serial_exhaustion :: proc(t: ^testing.T) {
	g, ok := start_geometry(5, 7, {100,60}, {2,2,40,25})
	before := g
	for area in ([]protocol.Rect{{},{2,2,max(u32),25},{99,59,1,2}}) {
		testing.expect(t, !preview_geometry(&g, area, false))
	}
	testing.expect(t, ok && g == before && preview_geometry(&g, {2,2,80,25}, false))
	g.serial = max(u64)
	_, offered := next_geometry(&g, true)
	testing.expect(t, !offered && g.active == {} && g.serial == max(u64))
}
