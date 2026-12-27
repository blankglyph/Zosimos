#+build !freestanding
package compositor

import "core:testing"
import "os:gesture"
import "os:protocol"
import term "os:terminal"

// Local coordinates, action and rows back after each *uncombined* sample.
// Vary only the read cut. The reference permits equivalent adjacent moves.
Margin_Sample :: struct {
	kind: Event_Kind,
	x, y: int,
	action: gesture.Result,
	back: int,
}

compare_margin :: proc(t: ^testing.T, slot: int, path: []Margin_Sample) {
	for limit in u32(1)..=6 {
		f: Route_Trial
		route_start(t,&f,slot)
		origin := 270+720*slot
		model := History_Model{back=20}
		raw: [16]History_Step
		if !testing.expect(t,len(path) <= len(raw)) { return }
		for p,i in path {
			// Fixed event stamps. Eight steps span the inclusive double-click interval.
			stamp := (i+1)*50_000_000
			if p.kind == .Button_Down { route_aim(t,&f,origin+p.x,368+p.y) }
			f.clock = stamp-125_000 // route_report advances the fixture by one report
			#partial switch p.kind {
			case .Button_Down: route_report(t,&f,LEFT_PRESS)
			case .Button_Up: route_report(t,&f,LEFT_RELEASE)
			case .Absolute:
				if p.x != path[i-1].x { route_report(t,&f,route_axis(0,origin+p.x)) }
				else { route_report(t,&f,route_axis(1,368+p.y)) }
			}
			e := Input_Event{kind=p.kind,code=protocol.POINTER_LEFT,point={i64(p.x),i64(p.y)},
			                 generation=1,mapping=u64(11+slot),time_ns=u64(stamp),sequence=u64(i+1)}
			raw[i] = history_step(&model,slot,e,true)
			if !testing.expectf(t,raw[i].outcome == p.action && raw[i].back == p.back,
			                    "reference slot=%d step=%d got=%v back=%d want=%v",slot,i,raw[i].outcome,raw[i].back,p) {
				return
			}
		}
		check_track(t,&f,slot,raw[:len(path)],model,limit-1)
	}
}

@(test)
history_margin_exit_and_exact_click_limits :: proc(t: ^testing.T) {
	// Leaving by one pixel breaks the previous pair. Returning within
	// four on both axes still clicks. The next press is six pixels away.
	compare_margin(t,0,[]Margin_Sample{
		{.Button_Down,620,100,.Press,20}, {.Button_Up,620,100,.Click,21},
		{.Button_Down,620,100,.Press,21},
		{.Absolute,619,100,.None,21}, {.Absolute,620,100,.None,21},
		{.Absolute,622,100,.None,21}, {.Absolute,624,100,.None,21},
		{.Absolute,624,102,.None,21}, {.Absolute,624,104,.None,21},
		{.Button_Up,624,104,.Click,22},
		{.Button_Down,626,100,.Press,22}, {.Button_Up,626,100,.Double_Click,40},
	})
}

@(test)
history_margin_adjacent_items :: proc(t: ^testing.T) {
	// A release across the seam does nothing. Deliberate clicks one
	// pixel apart on the arrow and track are two different actions.
	compare_margin(t,1,[]Margin_Sample{
		{.Button_Down,636,123,.Press,20}, {.Absolute,636,124,.None,20},
		{.Button_Up,636,124,.Release,20},
		{.Button_Down,636,123,.Press,20}, {.Button_Up,636,123,.Click,21},
		{.Button_Down,636,124,.Press,21}, {.Button_Up,636,124,.Click,40},
	})
}

@(test)
history_margin_horizontal_crossing :: proc(t: ^testing.T) {
	// Only x crosses the threshold. The four-pixel vertical excursion
	// now scrolls. Returning to the press point cannot turn into a click.
	compare_margin(t,1,[]Margin_Sample{
		{.Button_Down,636,100,.Press,20}, {.Absolute,640,100,.None,20},
		{.Absolute,641,100,.Drag_Start,20}, {.Absolute,642,100,.Drag,20},
		{.Absolute,642,104,.Drag,19}, {.Absolute,636,104,.Drag,19},
		{.Absolute,636,100,.Drag,20}, {.Button_Up,636,100,.Drag_End,20},
	})
}

// An accepted page or return to live ends a local click pair and a
// pending press. Cover the limit too, where no repaint is requested.
@(test)
history_navigation_supersedes_press :: proc(t: ^testing.T) {
	for slot in 0..<2 {
		for key in ([3]u16{104,109,28}) {
			for limit in u32(1)..=6 {
				f: Route_Trial
				route_start(t,&f,slot)
				route_aim(t,&f,906+720*slot,476)
				route_report(t,&f,LEFT_PRESS,LEFT_RELEASE,LEFT_PRESS)
				if key != 28 { route_key(t,&f,42,1) }
				route_key(t,&f,key,1)
				route_key(t,&f,key,0)
				if key != 28 { route_key(t,&f,42,0) }
				route_report(t,&f,LEFT_RELEASE,LEFT_PRESS,LEFT_RELEASE)
				doc := term.Text_Buffer{rows=8,row=7,history={enabled=true,count=40}}
				if key == 104 { doc.history.back = 39 }
				model := History_Model{back=doc.history.back}
				track: Track_Gesture
				total := 0
				for {
					p := route_read(t,&f,slot,limit)
					if p.count == 0 { break }
					for e in p.events[:p.count] {
						total += 1
						_ = history_step(&model,slot,route_sample(e),true)
						if e.mapping == 0 {
							testing.expect(t,total == 4 && track.button.held != {} && track.button.previous != {})
							delta := term.history_room(&doc)
							if e.code == SCROLL_FORWARD { delta = -delta }
							if e.code == 13 { delta = -len(doc.lines) }
							changed := navigate_history(&track,&doc,delta)
							testing.expect(t,changed == (key != 104) && track == {})
						} else {
							_ = track_event(&track,&doc,e)
						}
						testing.expect(t,doc.history.back == model.back)
					}
				}
				want := 40 if key == 104 else 1
				testing.expectf(t,total == 7 && doc.history.back == want && track.button.held == {},
				                "slot=%d key=%d limit=%d events=%d back=%d",slot,key,limit,total,doc.history.back)
				testing.expect(t,route_read(t,&f,1-slot).count == 0 && f.group.selected == slot)
			}
		}
	}
}

// Neither click has to be copied when the pointer leaves. The first
// completed action must survive in every packet split.
@(test)
history_hover_between_clicks :: proc(t: ^testing.T) {
	for slot in 0..<2 {
		for visit in 0..<3 {
			for limit in u32(1)..=6 {
				f: Route_Trial
				route_start(t,&f,slot)
				x := 906+720*slot
				route_aim(t,&f,x,476)
				route_report(t,&f,LEFT_PRESS,LEFT_RELEASE)
				switch visit {
				case 0: route_aim(t,&f,x,491) // last arrow pixel
				case 1: route_aim(t,&f,x,492) // first track pixel
				case 2: route_aim(t,&f,300+720*(1-slot),505)
				}
				route_aim(t,&f,x,476)
				testing.expect(t,f.order.last == 2 && f.group.selected == slot)
				route_report(t,&f,LEFT_PRESS,LEFT_RELEASE)
				testing.expect(t,f.order.last == 4 && route_read(t,&f,1-slot).count == 0)

				doc := term.Text_Buffer{rows=8,row=7,history={enabled=true,count=40}}
				track: Track_Gesture
				for f.last[slot] < 4 {
					p := route_read(t,&f,slot,limit)
					if !testing.expect(t,p.count > 0) { return }
					for e in p.events[:p.count] {
						testing.expect(t,e.x == 636 && e.y == 108 && e.mapping == u64(11+slot) && e.generation == 1)
						testing.expect(t,(e.kind == READER_NEW_PRESS) == (e.sequence == 3 && visit != 0))
						_ = track_event(&track,&doc,e)
						if e.sequence == 2 { testing.expect(t,doc.history.back == 1) }
					}
				}
				want := 40 if visit == 0 else 2
				testing.expectf(t,doc.history.back == want && track.button.held == {},
				                "slot=%d visit=%d limit=%d back=%d want=%d",slot,visit,limit,doc.history.back,want)
			}
		}
	}
}
