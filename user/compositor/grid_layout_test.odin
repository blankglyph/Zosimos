#+build !freestanding
package compositor

import "core:testing"
import "os:abi"
import "os:protocol"

@(test)
exhaustion_is_local_and_survives_reopening :: proc(t: ^testing.T) {
	views := [2]View_Record{{state=.Open}, {state=.Open}}
	for &view, i in views {
		testing.expect(t, view.restarts == 0 && view.state == .Open)
		for n in 1..=VIEW_RESTARTS {
			testing.expect(t, view_failed(&view) == .Open && view.restarts == n)
		}
		testing.expect(t, view_failed(&view) == .Failed && placed(view.state))
		testing.expect(t, view_failed(&view) == .Failed && view.restarts == VIEW_RESTARTS)
		view.state = .Closed
		testing.expect(t, view_failed(&view) == .Closed && !placed(view.state))
		view.state = .Open
		testing.expect(t, view_failed(&view) == .Failed)
		testing.expect(t, views[1-i].restarts == (0 if i == 0 else VIEW_RESTARTS))
	}
	areas, ok := grid_areas({placed(views[0].state),placed(views[1].state)}, {1920,1080})
	stack := [2]Surface{{area=areas[0]}, {area=areas[1]}}
	testing.expect(t, ok && areas[0] != {} && areas[1] != {})
	testing.expect(t, hit_test(stack[:], 400, 500) == 0 && hit_test(stack[:], 1200, 500) == 0)
}

@(test)
closing_left_preserves_right_identity :: proc(t: ^testing.T) {
	extent := protocol.Extent{1920,1080}
	layout := Layout{generation=1}
	both, ok := grid_areas({true,true}, extent)
	testing.expect(t, ok && commit_grid(&layout, {1,0,both}, {true,true}, extent))
	right, alone := grid_areas({false,true}, extent)
	testing.expect(t, alone && right[0] == {} && right[1] == {630,368,660,344})
	testing.expect(t, commit_grid(&layout, {1,1,right}, {false,true}, extent) && layout.count == 1 && layout.windows[0].key == 2)
	stack := [2]Surface{{}, {right[1],nil,true}}
	testing.expect(t, hit_test(stack[:], 960, 540) == 2)
	empty, none := grid_areas({}, extent)
	testing.expect(t, none && empty == {} && commit_grid(&layout, {1,2,empty}, {}, extent) && layout.count == 0)
	_, narrow := grid_areas({true,true}, {1319,1080})
	testing.expect(t, !narrow)
}

@(test)
validate_entire_grid_before_replacement :: proc(t: ^testing.T) {
	extent := protocol.Extent{1920,1080}
	areas, _ := grid_areas({true,true}, extent)
	m := abi.Message{length=2+size_of(Grid_Areas)}
	m.bytes[0], m.bytes[1] = 'l', GRID_LAYOUT_VERSION
	copy(m.bytes[2:], (cast(^[size_of(areas)]u8)&areas)[:])
	got, rc := decode_grid(&m, extent)
	testing.expect(t, rc == 0 && got == areas)
	m.bytes[1] += 1
	_, version := decode_grid(&m, extent)
	m.bytes[1] -= 1
	m.length += size_of(protocol.Rect)
	_, full := decode_grid(&m, extent)
	m.length -= size_of(protocol.Rect)+1
	_, short := decode_grid(&m, extent)
	testing.expect(t, version == abi.INVALID && full == abi.NO_SPACE && short == abi.INVALID)
	m.length += 1
	m.bytes[0] = 't'
	for bad in ([]protocol.Rect{areas[0], {990,368,659,344}, {max(u32),368,660,344}, {990,0,0,0}}) {
		areas[1] = bad
		copy(m.bytes[2:], (cast(^[size_of(areas)]u8)&areas)[:])
		decoded, result := decode_grid(&m, extent)
		testing.expect(t, result == abi.INVALID && decoded == {})
	}
}

@(test)
policy_cannot_replay_or_change_window_membership :: proc(t: ^testing.T) {
	layout := Layout{generation=1}
	extent := protocol.Extent{1920,1080}
	open := [protocol.GRID_WINDOWS]bool{true,true}
	areas, _ := grid_areas(open, extent)
	first := Grid_Proposal{1,0,areas}
	testing.expect(t, commit_grid(&layout, first, open, extent))
	moved := Grid_Proposal{1,1,areas}
	moved.areas[0].y = 0
	testing.expect(t, commit_grid(&layout, moved, open, extent))
	saved := layout
	testing.expect(t, layout.windows[0].area.y == 0 && layout.windows[0].key == 1 && layout.windows[1].key == 2)
	testing.expect(t, !commit_grid(&layout, first, open, extent))
	testing.expect(t, !commit_grid(&layout, {2,2,areas}, open, extent))
	testing.expect(t, !commit_grid(&layout, {1,2,areas}, {true,false}, extent))
	for bad in ([]protocol.Rect{{},areas[0],{990,368,659,344},{max(u32),0,660,344}}) {
		proposal := Grid_Proposal{1,2,areas}
		proposal.areas[1] = bad
		testing.expect(t, !commit_grid(&layout, proposal, open, extent) && layout == saved)
	}
	testing.expect(t, next_generation(&layout) && !commit_grid(&layout, first, open, extent))
	layout.revision = max(u64)
	testing.expect(t, !commit_grid(&layout, {2,max(u64),areas}, open, extent))
}

@(test)
grid_takeover_rechecks_the_surviving_supervisors_layout :: proc(t: ^testing.T) {
	open := [protocol.GRID_WINDOWS]bool{true,true}
	extent := protocol.Extent{1920,1080}
	areas, _ := grid_areas(open,extent)
	areas[0].y = 0
	saved := Layout{generation=7}
	testing.expect(t,commit_grid(&saved,{7,0,areas},open,extent))
	next := saved
	got, ok := recover_grid(&saved,open,extent)
	testing.expect(t,ok && got == areas && next_generation(&next) && commit_grid(&next,{8,0,got},open,extent))
	_, ok = recover_grid(&saved,{true,false},extent)
	testing.expect(t,!ok)
	_, ok = recover_grid(&saved,open,{1320,768})
	testing.expect(t,!ok)
	for corrupt in ([]int{-1,3,17}) {
		bad := saved
		bad.count = corrupt
		_, ok = recover_grid(&bad,open,extent)
		testing.expect(t,!ok)
	}
	saved.windows[1].key = 1
	_, ok = recover_grid(&saved,open,extent)
	testing.expect(t,!ok)
}
