#+build !freestanding
package compositor

import "core:testing"
import "os:protocol"

@(test)
inactive_press_is_consumed_across_focus_confirmation :: proc(t: ^testing.T) {
	windows: Grid_Windows
	a, b := bind_window(&windows, 0), bind_window(&windows, 1)
	stack := []Surface{{area={0,0,10,10},visible=true},{area={10,0,10,10},visible=true}}
	scene := Pointer_Scene{surfaces=stack,windows=windows,header=2,layouts={1,1,{}}}
	hit := pointer_hit(&scene, nil, {10,2})
	k := Keyboard{target=1, revision=3}
	button: Primary_Button
	testing.expect(t, primary_press(&button, hit, a, {a,k.revision}) == .Select)
	testing.expect(t, change_focus(&k, stack, 0))
	frames: [2]Copy_Frame
	request := prepare_selection(&k, frames[:], 2)
	testing.expect(t, request > 0 && k.target == 0)
	testing.expect(t, change_focus(&k, stack, 2))
	active := Pointer_Route{b,k.revision}
	testing.expect(t, primary_press(&button, hit, b, active) == .Ignore)
	testing.expect(t, !primary_release(&button, active))
	testing.expect(t, primary_press(&button, hit, b, active) == .Deliver)
	testing.expect(t, primary_release(&button, active) && !primary_release(&button, active))
	testing.expect(t, k.revision == active.generation && k.target == 2)
}

@(test)
early_release_and_superseded_selection_never_replay :: proc(t: ^testing.T) {
	hit := Pointer_Hit{window=2}
	button: Primary_Button
	testing.expect(t, primary_press(&button, hit, 1, {1,1}) == .Select)
	testing.expect(t, !primary_release(&button, {}))
	testing.expect(t, !primary_release(&button, {2,3}))
	testing.expect(t, primary_press(&button, hit, 0, {}) == .Select)
	testing.expect(t, !primary_release(&button, {1,4}))
	for route in ([]Pointer_Route{{}, {1,3}, {2,0}}) {
		testing.expect(t, primary_press(&button, hit, 2, route) == .Ignore)
		testing.expect(t, !primary_release(&button, {2,5}))
	}
}

@(test)
pending_layout_suppresses_only_ambiguous_hits :: proc(t: ^testing.T) {
	stack := [2]Surface{{area={0,0,20,20},visible=true},{area={10,0,10,20},visible=true}}
	current := Pointer_Scene{layouts={1,1,{}}, surfaces=stack[:], header=2}
	left := bind_window(&current.windows, 0)
	right := bind_window(&current.windows, 1)
	next := stack
	pending := current
	pending.surfaces = next[:]
	next[1].area.x = 11
	testing.expect(t, pointer_hit(&current, &pending, {9,4}).window == left)
	testing.expect(t, pointer_hit(&current, nil, {10,4}).window == right)
	// The first position changes windows. The second changes local coordinates.
	for p in ([]Point{{10,4}, {11,4}}) {
		button: Primary_Button
		hit := pointer_hit(&current, &pending, p)
		testing.expect(t, hit == {} && primary_press(&button, hit, right, {right,1}) == .Ignore)
		testing.expect(t, !primary_release(&button, {right,1}))
	}
	next = stack
	pending.header = 5
	testing.expect(t, pointer_hit(&current, &pending, {10,4}) == {})
	pending.header = current.header
	pending.windows.ids[1] = 0
	testing.expect(t, pointer_hit(&pending, nil, {10,4}) == {})
	testing.expect(t, bind_window(&pending.windows, 1) != right)
	testing.expect(t, pointer_hit(&current, &pending, {10,4}) == {})
	testing.expect(t, pointer_hit(nil, &current, {10,4}) == {})
}

@(test)
hover_and_scroll_use_only_the_authorized_region :: proc(t: ^testing.T) {
	stack := []Surface{{area={0,0,20,20},visible=true},{area={10,0,10,20},visible=true}}
	scene := Pointer_Scene{layouts={1,1,{}}, surfaces=stack, header=2}
	left := bind_window(&scene.windows, 0)
	right := bind_window(&scene.windows, 1)
	hit := pointer_hit(&scene, nil, {13,4})
	testing.expect(t, hit == Pointer_Hit{right, {3,4}, false, 1})
	scroll := Pointer_Route{right,8}
	region := protocol.Rect{3,4,4,2}
	testing.expect(t, scroll_allowed(hit, scroll, region))
	testing.expect(t, !scroll_allowed(hit, {left,8}, region) && !scroll_allowed(hit, {}, region))
	for p in ([]Point{{12,4},{17,4},{13,6},{20,4},{9,4}}) {
		testing.expect(t, !scroll_allowed(pointer_hit(&scene, nil, p), scroll, region))
	}
	header := pointer_hit(&scene, nil, {10,1})
	testing.expect(t, !scroll_allowed(header, scroll, {0,0,10,20}))
	button: Primary_Button
	testing.expect(t, primary_press(&button, header, right, {right,2}) == .Frame)
	testing.expect(t, !primary_release(&button, {right,2}))
}

@(test)
lost_or_replaced_pointer_route_cannot_inherit_release :: proc(t: ^testing.T) {
	for next in ([]Pointer_Route{{}, {2,10}, {1,11}}) {
		button: Primary_Button
		testing.expect(t, primary_press(&button, {window=1}, 1, {1,10}) == .Deliver)
		testing.expect(t, !primary_release(&button, next))
		testing.expect(t, !primary_release(&button, {1,10}))
	}
}

@(test)
held_pointer_keeps_signed_coordinates_and_original_owner :: proc(t: ^testing.T) {
	stack := [2]Surface{{area={0,0,10,10},visible=true},{area={10,0,10,10},visible=true}}
	scene := Pointer_Scene{layouts={1,1,{}}, surfaces=stack[:]}
	left := bind_window(&scene.windows, 0)
	right := bind_window(&scene.windows, 1)
	route := Pointer_Route{right,8}
	button: Primary_Button
	hit := pointer_hit(&scene, nil, {11,3})
	testing.expect(t, primary_press(&button, hit, right, route) == .Deliver)
	testing.expect(t, pointer_hit(&scene, nil, {1,3}).window == left)
	outside, valid := held_point(&button, route, &scene, nil, {1,3}, 1)
	testing.expect(t, valid && outside == [2]i64{-9,3})
	next := stack
	pending := scene
	pending.surfaces = next[:]
	next[0].area.x = 1
	_, stable := held_point(&button, route, &scene, &pending, {2,4}, 1)
	testing.expect(t, stable)
	next[1].area.x = 11
	_, ambiguous := held_point(&button, route, &scene, &pending, {2,4}, 1)
	testing.expect(t, !ambiguous && button.down && button.delivered == {})
	testing.expect(t, primary_press(&button, hit, right, route) == .Ignore)
	testing.expect(t, !primary_release(&button, route))
}

@(test)
lost_or_replaced_owner_cannot_resume_a_held_stream :: proc(t: ^testing.T) {
	stack := []Surface{{area={0,0,10,10},visible=true}}
	scene := Pointer_Scene{layouts={1,1,{}}, surfaces=stack}
	owner := bind_window(&scene.windows, 0)
	route := Pointer_Route{owner,8}
	replaced := scene
	replaced.windows.ids[0] = 0
	bind_window(&replaced.windows, 0)
	for current in ([]^Pointer_Scene{nil, &replaced, &scene}) {
		button := Primary_Button{true, route}
		active := route
		if current == &scene { active.generation += 1 }
		_, live := held_point(&button, active, current, nil, {1,1}, 1)
		_, revived := held_point(&button, route, &scene, nil, {1,1}, 1)
		testing.expect(t, !live && !revived && !primary_release(&button, route))
	}
}
