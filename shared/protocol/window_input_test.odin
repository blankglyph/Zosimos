#+build !freestanding
package protocol

import "core:testing"

@(test)
separate_window_reply_shapes :: proc(t: ^testing.T) {
	testing.expect(t,u8(Window_Action.Next) == 0 && u8(Window_Action.Resume) == 6 && u8(Window_Action.Next_Input) == 7)
	e := Window_Event{active=1,count=2,presented=7,size=CLIENT_MIN}
	d := Window_Input{version=1,count=2,key_view=6,modifiers={0=1,1=2}}
	d.points[0] = {6,100,{5,6},1,1,.Down,0,0}
	d.points[1] = {0,101,{639,6},2,0,.Up,2,0}
	testing.expect(t,valid_window_input(&e,&d))
	for i in 0..<18 {
		bad,event := d,e
		p := &bad.points[1]
		switch i {
		case 0: bad.version = 0
		case 1: bad.count = 11
		case 2: p.after = 3
		case 3: p.after = 0
		case 4: p.outside = 1
		case 5: p.position[0] = 640
		case 6: p.kind = .Wheel
		case 7: event.active = 0
		case 8: event.click = 1
		case 9: event.interrupted = 1
		case 10: bad.points[0].view = 0
		case 11: p.view = 8
		case 12: bad.key_view = 8
		case 13: p.modifiers = 4
		case 14: bad.modifiers[0] = 4
		case 15: p.time_ns = 0
		case 16: bad.cancelled = 1
		case 17: p.kind = Window_Motion(255)
		}
		testing.expectf(t,!valid_window_input(&event,&bad),"accepted malformed input %d",i)
	}
}

@(test)
withdrawal_does_not_make_a_new_hit_map_current :: proc(t: ^testing.T) {
	e := Window_Event{active=1,presented=3,settled=4}
	testing.expect(t,matches_window_view(&e,3,3) && !matches_window_view(&e,4,4))
	testing.expect(t,!matches_window_view(&e,3,4) && !matches_window_view(&e,0,0))
	e.presented = 5
	testing.expect(t,!matches_window_view(&e,3,3) && !matches_window_view(&e,3,5))
	e.active = 0
	testing.expect(t,!matches_window_view(&e,5,5))
}
