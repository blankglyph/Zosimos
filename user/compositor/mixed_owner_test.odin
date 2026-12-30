#+build !freestanding
package compositor

import "core:testing"
import "os:abi"
import "os:protocol"
import "os:render"

// Two terminals and one application. Numbers are written out so that a
// changed constant cannot agree with itself.
MIXED :: 3
Mixed :: struct {
	set: Window_Set,
	surfaces: [MIXED]Surface,
	scene: Hit_Scene(MIXED),
	cursor: Scene_Cursor(MIXED),
	reply: Point_Reply(MIXED),
}

mixed_scene :: proc(m: ^Mixed, areas: [MIXED]protocol.Rect, order: Window_Order) {
	m^ = {}
	m.set.records = {{11,.Terminal,50},{12,.Terminal,51},{90,.Application,77}}
	for &s,i in m.surfaces { s = {area=areas[i],visible=areas[i] != {}} }
	m.scene = {surfaces=m.surfaces[:],floating=true,order=order,layouts={21,22,1}}
	for key,i in m.set.records { m.scene.windows.ids[i],m.scene.owners[i] = key.id,key.owner }
}

// The cursor already rests on the pixel, in the shape the scene gives it.
// Only the action is resolved.
rest_at :: proc(m: ^Mixed, pixel: Point) {
	m.cursor.known = {true,true}
	m.cursor.logical = {i64(pixel[0])*render.CURSOR_UNIT,i64(pixel[1])*render.CURSOR_UNIT}
	scene_hover(&m.cursor,&m.scene,pixel,grid_hit(&m.scene,pixel))
	m.cursor.shown,m.cursor.pending = m.cursor.last,{}
}

mixed_action :: proc(t: ^testing.T, m: ^Mixed, pixel: Point, time: u64, wheel := false, loc := #caller_location) -> Point_Result {
	rest_at(m,pixel)
	q := Point_Question{version=POINT_VERSION,ticket=1,count=1}
	q.samples[0] = {{1,protocol.POINTER_LEFT,1},time}
	if wheel { q.samples[0].change = {2,protocol.POINTER_WHEEL,1} }
	testing.expect(t,resolve_points(&m.cursor,{1920,1080},&m.scene,1,&q,&m.reply),loc=loc)
	return m.reply.results[0]
}

@(test)
each_owner_keeps_its_own_controls_and_content :: proc(t: ^testing.T) {
	m := new(Mixed); defer free(m)
	// The minimum application frame can also be a valid terminal size.
	mixed_scene(m,{{0,0,652,316},{700,0,660,344},{400,400,656,432}},{2,0,1})
	outer,ok := render.place_client(protocol.CLIENT_MIN,{1920,1024},400,400)
	testing.expect(t,ok && outer == m.surfaces[2].area)
	Case :: struct { slot: int, local: Point, frame: bool }
	for c in ([?]Case{
		{2,{300,39},true},{2,{300,40},false}, // application header
		{2,{7,200},true},{2,{8,200},false},   // left grip and first column
		{2,{647,200},false},{2,{648,200},true},
		{2,{300,423},false},{2,{300,424},true},
		{2,{620,20},true},                    // close control
		{0,{300,39},true},{0,{300,40},false}, // terminal header
		{0,{7,200},true},{0,{8,200},false},
		{0,{643,200},false},{0,{644,200},true},
		{0,{300,307},false},{0,{300,308},true},
		{1,{300,39},true},{1,{300,40},false},{1,{651,200},false},{1,{652,200},true},
	}) {
		a := m.surfaces[c.slot].area
		r := mixed_action(t,m,{a.x+c.local[0],a.y+c.local[1]},10)
		key := m.set.records[c.slot]
		want := Pointer_Hit{key.id,c.local,c.frame,0 if c.frame else m.scene.layouts[c.slot]}
		testing.expectf(t,int(r.slot) == c.slot+1 && r.hit == want,"%v gave %v",c,r)
		got,valid := bound_hit(&m.set,r,&m.reply)
		testing.expectf(t,valid && got == key,"%v: receiver found %v",c,got)
		// The same bytes under the other kind never pass as content.
		swapped := m.set
		swapped.records[c.slot].owner = .Terminal if key.owner == .Application else .Application
		_,wrong := bound_hit(&swapped,r,&m.reply)
		testing.expectf(t,!wrong,"%v passed as %v",c,swapped.records[c.slot].owner)
	}
	// The pointer's shape follows the same boundary and owner.
	shape :: proc(m: ^Mixed, pixel: Point) -> u64 {
		scene_hover(&m.cursor,&m.scene,pixel,grid_hit(&m.scene,pixel))
		return m.cursor.last.shape
	}
	testing.expect(t,shape(m,{408,600}) == protocol.CURSOR_ARROW && shape(m,{407,600}) == protocol.CURSOR_EW)
	testing.expect(t,shape(m,{700,824}) == protocol.CURSOR_NS && shape(m,{700,600}) == protocol.CURSOR_ARROW)
	testing.expect(t,shape(m,{300,200}) == protocol.CURSOR_TEXT)
	// The same outer size gives both owners the same first content row.
	// The receiver must still reject a binding for the wrong owner.
	mixed_scene(m,{{0,0,816,560},{},{900,0,816,560}},{2,0,1})
	for x in ([2]u32{300,1200}) {
		r := mixed_action(t,m,{x,55},10)
		_,valid := bound_hit(&m.set,r,&m.reply)
		testing.expect(t,valid && !r.hit.frame)
		other := m.set
		for &key in other.records { if key.id != 0 { key.owner = .Terminal if key.owner == .Application else .Application } }
		_,wrong := bound_hit(&other,r,&m.reply)
		testing.expect(t,!wrong)
	}
}

@(test)
receiver_rejects_every_disagreement :: proc(t: ^testing.T) {
	m := new(Mixed); defer free(m)
	mixed_scene(m,{{700,560,660,344},{1100,300,660,344},{400,150,816,560}},{2,0,1})
	r := mixed_action(t,m,{600,400},10)
	good := m.reply
	_,valid := bound_hit(&m.set,r,&m.reply)
	testing.expect(t,valid && r.slot == 3 && r.hit == {90,{200,250},false,1})
	for i in 0..<14 {
		m.reply = good
		bad,set := r,m.set
		switch i {
		case 0: bad.slot = 0
		case 1: bad.slot = 4
		case 2: bad.slot = 2
		case 3: bad.hit.window = 91
		case 4: set.records[2].id = 91 // closed and reused
		case 5: set.records[2] = {}
		case 6: set.records[2].owner = .None
		case 7: bad.hit.mapping = 2
		case 8: m.reply.mappings[2] = 2
		case 9: m.reply.origins[2][0] += 1
		case 10: bad.hit.local[1] += 1
		case 11: bad.hit.frame,bad.hit.mapping = true,0
		case 12: m.reply.sizes[2] = {}
		case 13: m.reply.sizes[2] = {977,560}
		}
		_,wrong := bound_hit(&set,bad,&m.reply)
		testing.expectf(t,!wrong,"case %d was accepted",i)
	}
	m.reply = good
	// A caller that forgets to name the owner gets nothing at all.
	m.scene.owners[2] = .None
	r = mixed_action(t,m,{600,400},11)
	testing.expect(t,r.slot == 0 && r.hit == {} && mixed_action(t,m,{1600,500},11).slot == 2)
	testing.expect(t,size_of(m.reply) == 424 && size_of(m.reply) <= len(abi.Payload) && len(abi.Payload) == 512)
	testing.expect(t,size_of(Point_Answer) == 424 && size_of(Point_Reply(2)) == 392)
}

// Left is at x 700..1360, right at 1100..1760, the application at
// 400..1208. All three share x 1100..1208, y 560..644.
@(test)
reordering_doubts_only_what_it_changes :: proc(t: ^testing.T) {
	areas := [MIXED]protocol.Rect{{700,560,660,344},{1100,300,660,344},{400,150,816,560}}
	m := new(Mixed); defer free(m)
	mixed_scene(m,areas,{2,0,1})
	LR,AL,ALR,L,R,A :: Point{1250,600},Point{800,650},Point{1150,600},Point{900,850},Point{1600,500},Point{600,400}
	Spot :: struct { pixel: Point, slot: u32 }
	// The right terminal is on its way to the front.
	m.scene.reordering,m.scene.next = true,{1,2,0}
	for s in ([?]Spot{{LR,0},{ALR,0},{AL,3},{L,1},{R,2},{A,3}}) {
		for wheel in ([2]bool{false,true}) {
			got := mixed_action(t,m,s.pixel,10,wheel).slot
			testing.expectf(t,got == s.slot,"pending: %v gave %d",s,got)
		}
	}
	// It arrives at 20. Older presses on it are refused, the rest stand.
	retire_order(&m.cursor,m.scene.order,m.scene.next,20)
	m.scene.order,m.scene.reordering = m.scene.next,false
	for time in ([3]u64{19,20,21}) {
		fresh := time > 20
		for s in ([?]Spot{{LR,2 if fresh else 0},{ALR,2 if fresh else 0},{R,2 if fresh else 0},{AL,3},{L,1},{A,3}}) {
			got := mixed_action(t,m,s.pixel,time).slot
			testing.expectf(t,got == s.slot,"at %d: %v gave %d",time,s,got)
		}
	}
	// Two raises share one switch. The window that ends up second also
	// passed the application, and must not take its old presses.
	mixed_scene(m,areas,{2,0,1})
	order := m.scene.order
	raise_window(&order,0); raise_window(&order,1)
	testing.expect(t,order == {1,0,2})
	retire_order(&m.cursor,m.scene.order,order,20)
	m.scene.order = order
	testing.expect(t,mixed_action(t,m,AL,20).slot == 0 && mixed_action(t,m,AL,21).slot == 1)
	testing.expect(t,mixed_action(t,m,A,20).slot == 3)
}

// A window in front hides whatever happens behind it. A cover without a
// live owner still stops the press.
@(test)
changes_behind_a_window_leave_it_alone :: proc(t: ^testing.T) {
	m := new(Mixed); defer free(m)
	mixed_scene(m,{{700,560,660,344},{1100,300,660,344},{400,150,816,560}},{0,2,1})
	retire_place(&m.cursor,2,{400,150,976,624},20) // was wide, behind the left terminal
	front,strip := Point{1250,650},Point{1300,420}
	testing.expect(t,mixed_action(t,m,front,20).slot == 1 && mixed_action(t,m,strip,20).slot == 0)
	testing.expect(t,mixed_action(t,m,strip,21).slot == 2)
	m.scene.disputed[4*2] = {400,150,976,624}
	testing.expect(t,mixed_action(t,m,front,21).slot == 1 && mixed_action(t,m,strip,21).slot == 0)
	// It could come forward with the outstanding switch.
	m.scene.reordering,m.scene.next = true,{2,0,1}
	testing.expect(t,mixed_action(t,m,front,21).slot == 0)

	// No name, no hit, and nothing underneath either.
	mixed_scene(m,{{700,560,660,344},{1100,300,660,344},{400,150,816,560}},{2,0,1})
	m.scene.windows.ids[2],m.scene.owners[2] = 0,.None
	for p in ([2]Point{{600,400},{1150,420}}) {
		r := mixed_action(t,m,p,10)
		testing.expect(t,r.slot == 0 && r.hit == {} && r.pixel == p)
	}
	testing.expect(t,mixed_action(t,m,{1600,500},10).slot == 2)
}

// Two switches can overtake one waiting report. Each picture that has gone
// keeps its own cutoff.
@(test)
quick_switches_keep_each_place_apart :: proc(t: ^testing.T) {
	m := new(Mixed); defer free(m)
	wide,small,far := protocol.Rect{400,150,976,624},protocol.Rect{400,150,816,560},protocol.Rect{0,0,656,432}
	mixed_scene(m,{{700,560,660,344},{1100,300,660,344},far},{2,0,1})
	retire_place(&m.cursor,2,wide,20)
	retire_place(&m.cursor,2,small,30)
	Case :: struct { pixel: Point, time: u64, slot: u32 }
	cases := [?]Case{
		{{1300,420},20,0},{{1300,420},21,2},{{1300,420},30,2}, // under the wide picture only
		{{1150,420},21,0},{{1150,420},30,0},{{1150,420},31,2}, // under both
		{{1600,500},1,2},                                     // under neither
	}
	for reset in ([2]bool{false,true}) {
		if reset {
			q := Point_Question{version=POINT_VERSION,ticket=1,reset=1}
			testing.expect(t,resolve_points(&m.cursor,{1920,1080},&m.scene,1,&q,&m.reply))
			testing.expect(t,m.cursor.pending.shape == protocol.CURSOR_HIDE)
		}
		for c in cases {
			got := mixed_action(t,m,c.pixel,c.time).slot
			testing.expectf(t,got == c.slot,"reset %v: %v gave %d",reset,c,got)
		}
	}
	// A third switch combines the oldest two. A change after every report
	// has expired starts again.
	retire_place(&m.cursor,2,{1700,700,100,100},40)
	testing.expect(t,m.cursor.earlier[2] == {wide,30})
	retire_place(&m.cursor,2,far,40+POINT_LIMIT_NS)
	testing.expect(t,m.cursor.earlier[2] == {wide,30} && mixed_action(t,m,{1750,750},40+POINT_LIMIT_NS).slot == 0)
	retire_place(&m.cursor,2,small,41+POINT_LIMIT_NS)
	testing.expect(t,m.cursor.earlier[2] == {far,40+POINT_LIMIT_NS})
}

// Focus and menu positions belong to a terminal's title. The task strip is
// shared, and an application's frame must not answer to terminal controls.
@(test)
application_frames_do_not_run_terminal_commands :: proc(t: ^testing.T) {
	m := new(Mixed); defer free(m)
	mixed_scene(m,{{700,560,660,344},{},{400,150,816,560}},{2,0,1})
	for focus in ([2]int{1,3}) {
		a := m.surfaces[focus-1].area
		m.scene.order = {0,2,1} if focus == 1 else {2,0,1}
		rest_at(m,{a.x+18,a.y+20}) // the terminal's menu mark
		q := Point_Question{version=POINT_VERSION,ticket=1,count=1}
		q.samples[0] = {{1,protocol.POINTER_LEFT,1},10}
		testing.expect(t,resolve_points(&m.cursor,{1920,1080},&m.scene,1,&q,&m.reply,{focus=focus}))
		r := m.reply.results[0]
		want := Window_Command.Menu if focus == 1 else .None
		testing.expectf(t,int(r.slot) == focus && r.hit.frame && r.command == want,"focus %d gave %v",focus,r)
	}
}
