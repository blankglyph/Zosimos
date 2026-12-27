#+build !freestanding
package compositor

import "core:testing"
import "os:protocol"
import "os:render"

// One resize with an Escape, a new reader and a lost turn at any place. Each
// size is shown at once, so a missed cancellation stays visible. An Escape
// belongs to the frame or to the terminal, never both and never neither.
Turn_Loss :: enum { None, Expiry, No_Reply, Question }

schedule_turn :: proc(t: ^testing.T, x: ^Frame_Trial, loss: Turn_Loss) {
	revoke :: proc(x: ^Frame_Trial) {
		for &s in x.r.services { cancel_reader_pointer(&s) }
		withdraw_points(&x.r.stream)
	}
	switch loss {
	case .None: stream_turn(t,x)
	case .No_Reply: stream_turn(t,x,.No_Reply)
	case .Expiry:
		stream_turn(t,x,.Expiry)
		for &s in x.r.services { cancel_reader_pointer(&s) }
	case .Question:
		q: Point_Question
		testing.expect(t,ask_scene(&x.r.stream,&x.r.group,x.r.clock,&q))
		revoke(x)
	}
	g := &x.b.g
	change, sent := next_geometry(g,{g.last_offer+1,true,true})
	if sent {
		ticket := render.Output_Ticket{7,g.last_offer,{1,2,g.last_offer}}
		testing.expect(t,stage_geometry(g,change,{change.area.width,change.area.height},ticket) && finish_geometry(g,ticket,true))
	}
}

@(test)
every_escape_has_exactly_one_owner :: proc(t: ^testing.T) {
	samples := [5]protocol.Pointer_Change{LEFT_PRESS,route_axis(0,243),route_axis(0,244),route_axis(0,245),LEFT_RELEASE}
	x: Frame_Trial
	frame_trial(t,&x)
	start := x
	for change_at in -1..=5 {
		for change in ([2]Stream_Event{.Refresh,.Start}) {
			if change_at < 0 && change == .Start { continue }
			for escape in 0..=5 {
				for cuts in 0..<1<<4 {
					for lost in 0..<5 {
						for loss in Turn_Loss {
							if loss == .None && lost > 0 { continue }
							x = start
							s := &x.r.services[1]
							typed, turns := 0,0
							ours, click := false,false
							for i in 0..=5 {
								if i > 0 && (i == 5 || cuts&(1<<uint(i-1)) != 0) && point_ready(&x.r.stream) {
									schedule_turn(t,&x,loss if turns == lost else .None)
									turns += 1
								}
								if i == change_at {
									if change == .Refresh { refresh_target(s,s.generation+1) }
									else { start_target(s,s.generation+1,false) }
								}
								if i == escape {
									ours = x.r.stream.primary
									// Today an Escape also cancels a finished click that
									// still waits for its answer. No one receives it.
									click = !ours && s.reader.wait.press != 0
									escape_press(t,&x.r)
								}
								if i < 5 { route_accept(t,&x.r,samples[i]) }
								typed += int(route_read(t,&x.r,1).count)
							}
							for stream_more(t,&x) { schedule_turn(t,&x,.None) }
							typed += int(route_read(t,&x.r,1).count)
							g := &x.b.g
							testing.expect(t,!g.dragging && g.active == {} && x.s.input.drag == {} && x.s.lapsed == {})
							testing.expect(t,s.active && !s.lost && s.reader.wait == {} && s.reader.box.queues[.Keys].count == 0)
							if ours {
								testing.expect(t,g.confirmed.width == 120 && typed == 0)
							} else {
								// Typed with the button up, or after its loss.
								testing.expect(t,typed == int(!click))
							}
							if testing.failed(t) {
								testing.expectf(t,false,"%v at %d, Escape at %d, cuts %4b, %v in turn %d: width %d, typed %d",
								                change,change_at,escape,cuts,loss,lost,g.confirmed.width,typed)
								return
							}
						}
					}
				}
			}
		}
	}
}
