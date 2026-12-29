#+build !freestanding
package compositor

import "core:testing"
import "os:protocol"

// The left terminal covered x=1030 until time 100. It now ends at x=929,
// which exposes the right terminal's title at the same pixel.
@(test)
vacated_area_needs_a_fresh_press :: proc(t: ^testing.T) {
	Case :: struct { time: u64, x: u32, reset, wheel: bool, slot: u32 }
	for c in ([?]Case{
		{100,1030,false,false,0}, // At equal readings the order is unknown.
		{99,1030,false,false,0},
		{101,1030,false,false,2},
		{99,1030,false,true,0},
		{99,1200,false,false,2},  // Never covered. Nothing is in doubt.
		{99,1059,false,false,0},  // Last column the left terminal used.
		{99,1060,false,false,2},
		{99,1030,true,false,0},   // A new pointer interval keeps the record.
		{101,1030,true,false,2},
	}) {
		areas := [2]protocol.Rect{{270,368,660,344},{990,368,660,344}}
		surfaces := [2]Surface{{area=areas[0],visible=true},{area=areas[1],visible=true}}
		scene := Pointer_Scene{surfaces=surfaces[:],windows={ids={11,12,{}}},header=48,floating=true,order=initial_stack,layouts={21,22,{}}}
		cursor := protocol.Cursor_Update{protocol.CURSOR_ARROW,{c.x,400}}
		p := Scene_Point{last=cursor,shown=cursor,known={true,true},axes={i64((c.x*32767+959)/1919),i64((400*32767+539)/1079)}}
		p.confirmed_at = {100,50,{}}
		p.vacated[0] = {270,368,790,344}
		if c.reset {
			q := Point_Question{version=POINT_VERSION,absolute=1,ticket=1,reset=1}
			a: Point_Answer
			testing.expect(t,resolve_points(&p,{1920,1080},&scene,1,&q,&a))
			p.last,p.shown,p.known,p.pending = cursor,cursor,{true,true},{}
		}
		q := Point_Question{version=POINT_VERSION,absolute=1,ticket=2,count=1}
		q.samples[0] = {time_ns=c.time,change={1,protocol.POINTER_LEFT,1}}
		if c.wheel { q.samples[0].change = {2,protocol.POINTER_WHEEL,1} }
		a: Point_Answer
		testing.expect(t,resolve_points(&p,{1920,1080},&scene,1,&q,&a))
		testing.expectf(t,a.results[0].slot == c.slot && (a.results[0].hit.window == 12) == (c.slot == 2),"%v gave slot %d",c,a.results[0].slot)
	}
}
