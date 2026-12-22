#+build !freestanding
package compositor

import "core:testing"
import "os:protocol"
import "os:render"

@(test)
geometry_moves_retained_content_and_defers_costly_resize :: proc(t: ^testing.T) {
	g, ok := start_geometry(5, 7, {100,60}, {2,2,40,25})
	testing.expect(t, ok && preview_geometry(&g, {10,6,40,25}, false))
	move, ready := next_geometry(&g, {1,true,false})
	ticket := render.Output_Ticket{7,1,{1,2,3}}
	testing.expect(t, ready && !move.resize && stage_geometry(&g, move, {40,25}, ticket))
	testing.expect(t, g.confirmed.x == 2 && finish_geometry(&g, ticket, true))
	testing.expect(t, g.confirmed.x == 10)
	for x: u32 = 41; x <= 80; x += 1 {
		testing.expect(t, preview_geometry(&g, {10,6,x,25}, false))
		_, sent := next_geometry(&g, {2,true,false})
		testing.expect(t, !sent && g.serial == 1)
	}
	testing.expect(t, preview_geometry(&g, g.desired, true))
	resize, sent := next_geometry(&g, {2,true,false})
	testing.expect(t, sent && resize.resize && resize.area.width == 80)
	testing.expect(t, !stage_geometry(&g, resize, {80,25}, ticket))
	testing.expect(t, reject_geometry(&g, resize) && g.confirmed == move.area && g.desired == move.area)
}

@(test)
geometry_limits_work_and_prioritizes_release :: proc(t: ^testing.T) {
	g, ok := start_geometry(5, 7, {100,60}, {2,2,40,25})
	testing.expect(t, ok && preview_geometry(&g, {2,2,80,25}, false))
	first, sent := next_geometry(&g, {1,true,true})
	testing.expect(t, sent && first.resize)
	for i in 0..<1000 {
		testing.expect(t, preview_geometry(&g, {2,2,u32(20+i%60),25}, false))
		_, busy := next_geometry(&g, {2,true,true})
		testing.expect(t, !busy && g.active == first)
	}
	testing.expect(t, preview_geometry(&g, {2,2,30,25}, true))
	ticket := render.Output_Ticket{7,1,{1,2,3}}
	testing.expect(t, !stage_geometry(&g, first, {80,25}, ticket))
	testing.expect(t, reject_geometry(&g, first))
	final, ready := next_geometry(&g, {2,true,false})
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
	change, sent := next_geometry(&g, {1,true,true})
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
	next, ready := next_geometry(&g, {2,true,false})
	testing.expect(t, ready && next.area.width == 1)
	cancel_geometry(&g)
	testing.expect(t, g.confirmed.width == 3 && g.desired == g.confirmed)
}

@(test)
geometry_cancellation_and_replacement_retire_old_work :: proc(t: ^testing.T) {
	g, ok := start_geometry(5, 7, {100,60}, {2,2,40,25})
	testing.expect(t, ok && preview_geometry(&g, {2,2,80,25}, false))
	first, sent := next_geometry(&g, {1,true,true})
	cancel_geometry(&g)
	testing.expect(t, sent && preview_geometry(&g, first.area, true))
	_, premature := next_geometry(&g, {2,true,true})
	testing.expect(t, !premature && reject_geometry(&g, first))
	second, ready := next_geometry(&g, {2,true,true})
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
		change, offered := next_geometry(&fresh, {1,true,true})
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
	_, offered := next_geometry(&g, {1,true,true})
	testing.expect(t, !offered && g.active == {} && g.serial == max(u64))
}

@(test)
geometry_makes_progress_one_sample_behind :: proc(t: ^testing.T) {
	// A presentation opportunity on every turn or every second turn.
	// The final release displaces the last unsubmitted intermediate size.
	for interval in 1..=2 {
		g, ok := start_geometry(5, 7, {1920,1080}, {10,10,640,360})
		testing.expect(t, ok)
		confirmed := 0
		for tick in 1..=121 {
			released := tick == 121
			testing.expect(t, preview_geometry(&g, {10,10,u32(640+tick),360}, released))
			if change := g.active; change != {} {
				ticket := render.Output_Ticket{7,u64(tick),{1,2,u64(tick)}}
				sent := stage_geometry(&g, change, {change.area.width,360}, ticket)
				testing.expect(t, sent == !released)
				if sent {
					testing.expect(t, finish_geometry(&g, ticket, true))
					testing.expect_value(t, g.confirmed.width, u32(639+tick))
					confirmed += 1
				} else {
					testing.expect(t, reject_geometry(&g, change))
				}
			}
			if !released && tick%interval == 0 {
				_, ready := next_geometry(&g, {u64(tick),true,true})
				testing.expect(t, ready)
			}
		}
		testing.expect_value(t, confirmed, 120/interval-1)
		final, offered := next_geometry(&g, {121,true,false})
		ticket := render.Output_Ticket{7,122,{1,2,122}}
		testing.expect(t, offered && stage_geometry(&g, final, {761,360}, ticket))
		testing.expect(t, finish_geometry(&g, ticket, true) && g.confirmed.width == 761)
	}
}

@(test)
geometry_admission_requires_a_useful_turn_and_a_ready_client :: proc(t: ^testing.T) {
	g, ok := start_geometry(5, 7, {100,60}, {2,2,40,25})
	testing.expect(t, ok && preview_geometry(&g, {2,2,60,25}, false))
	for turn in ([]Geometry_Opportunity{{}, {1,false,true}, {1,true,false}}) {
		_, offered := next_geometry(&g, turn)
		testing.expect(t, !offered)
	}
	change, ready := next_geometry(&g, {1,true,true})
	ticket := render.Output_Ticket{7,1,{1,2,3}}
	testing.expect(t, ready && stage_geometry(&g, change, {60,25}, ticket))
	testing.expect(t, finish_geometry(&g, ticket, true))
	testing.expect(t, preview_geometry(&g, {2,2,75,25}, true))
	_, repeat := next_geometry(&g, {1,true,true})
	_, blocked := next_geometry(&g, {2,false,false})
	final, sent := next_geometry(&g, {2,true,false})
	testing.expect(t, !repeat && !blocked && sent && final.area.width == 75)
}

@(test)
geometry_reversal_retires_incompatible_corner_even_after_return :: proc(t: ^testing.T) {
	g, ok := start_geometry(5, 7, {100,80}, {20,20,40,25})
	testing.expect(t, ok && preview_geometry(&g, {15,16,45,29}, false))
	change, ready := next_geometry(&g, {1,true,true})
	testing.expect(t, ready && preview_geometry(&g, {10,12,50,33}, false) && !g.revoked)
	// Only the top edge reverses past the offer.
	testing.expect(t, preview_geometry(&g, {10,18,50,27}, false) && g.revoked)
	testing.expect(t, preview_geometry(&g, change.area, true))
	testing.expect(t, !stage_geometry(&g, change, {45,29}, {7,1,{1,2,3}}))
	testing.expect(t, reject_geometry(&g, change))
	final, offered := next_geometry(&g, {2,true,false})
	testing.expect(t, offered && final.area == change.area && final.serial != change.serial)
}

@(test)
geometry_cancellation_holds_one_obligation_until_retirement :: proc(t: ^testing.T) {
	g, ok := start_geometry(5, 7, {100,60}, {2,2,40,25})
	testing.expect(t, ok && preview_geometry(&g, {2,2,80,25}, false))
	first, sent := next_geometry(&g, {1,true,true})
	testing.expect(t, sent)
	for i in 1..=120 {
		cancel_geometry(&g)
		testing.expect(t, preview_geometry(&g, {2,2,u32(41+i%40),25}, false))
		_, premature := next_geometry(&g, {u64(i+1),true,true})
		testing.expect(t, !premature && g.active == first && g.revoked)
	}
	other, valid := start_geometry(6, 7, g.extent, g.confirmed)
	testing.expect(t, valid && preview_geometry(&other, first.area, false))
	sibling, ready := next_geometry(&other, {122,true,true})
	testing.expect(t, ready && !reject_geometry(&g, sibling))
	testing.expect(t, !stage_geometry(&g, first, {80,25}, {7,1,{1,2,3}}))
	testing.expect(t, reject_geometry(&g, first))
	latest, offered := next_geometry(&g, {123,true,true})
	testing.expect(t, offered && latest.serial == 2 && latest.area.width == 41)
	testing.expect(t, !reject_geometry(&g, first))
}

@(test)
geometry_escape_reconciles_a_switch_that_may_still_land :: proc(t: ^testing.T) {
	for lands in ([2]bool{false,true}) {
		origin := protocol.Rect{2,2,40,25}
		g, ok := start_geometry(5, 7, {100,60}, origin)
		testing.expect(t, ok && preview_geometry(&g, {2,2,60,25}, false))
		issued, ready := next_geometry(&g, {1,true,true})
		ticket := render.Output_Ticket{7,1,{1,2,3}}
		testing.expect(t, ready && stage_geometry(&g, issued, {60,25}, ticket))
		testing.expect(t, escape_geometry(&g) && !escape_geometry(&g))
		_, premature := next_geometry(&g, {2,true,true})
		testing.expect(t, !premature && g.desired == origin)
		testing.expect(t, finish_geometry(&g, ticket, lands))
		restore, needed := next_geometry(&g, {3,true,false})
		testing.expect(t, needed == lands)
		if lands {
			testing.expect(t, restore.area == origin && g.confirmed == issued.area)
			ticket = {7,2,{1,2,4}}
			testing.expect(t, stage_geometry(&g, restore, {40,25}, ticket))
			testing.expect(t, finish_geometry(&g, ticket, true))
		}
		testing.expect(t, g.confirmed == origin)
	}
}
