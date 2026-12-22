#+build !freestanding
package gesture

import "core:testing"

// Two controls exchange screen positions. Item lifetimes are never reused.
Controls :: [2]u64
control_at :: proc "contextless" (c: ^Controls, p: Point) -> u64 {
	if p[0] < 0 || p[0] >= 2 { return 0 }
	return c[p[0]]
}
control_live :: proc "contextless" (c: ^Controls, id: u64) -> bool {
	return c[0] == id || c[1] == id
}

@(test)
delayed_press_keeps_identity_and_release_checks_live_target :: proc(t: ^testing.T) {
	h: Layout_History(Controls)
	testing.expect(t, confirm_layout(&h, {1,7}, {11,22}))
	testing.expect(t, confirm_layout(&h, {1,8}, {22,11}))
	for x in 0..=1 {
		r := fixture()
		// Ignore any item supplied by the event. Resolve it locally.
		testing.expect_value(t, consume_mapped(&r,&h,{1,8},7,{.Press,1,1,{},1,22},control_at,control_live), .Press)
		testing.expect(t, r.held.item == 11)
		result := consume_mapped(&r,&h,{1,8},8,{.Release,1,2,{i64(x),0},1,11},control_at,control_live)
		if x == 0 { testing.expect_value(t, result, .Release) }
		else { testing.expect_value(t, result, .Click) }
	}
}

@(test)
expired_layout_or_removed_item_never_finishes_a_drag :: proc(t: ^testing.T) {
	for expire in ([2]bool{false,true}) {
		r := fixture()
		h: Layout_History(Controls)
		confirm_layout(&h, {1,7}, {11,22})
		testing.expect_value(t, consume_mapped(&r,&h,h.current,7,{.Press,1,1,{},1,0},control_at,control_live), .Press)
		testing.expect_value(t, consume_mapped(&r,&h,h.current,7,{.Move,1,2,{6,0},1,0},control_at,control_live), .Drag_Start)
		if expire {
			confirm_layout(&h, {1,8}, {11,22})
			confirm_layout(&h, {1,9}, {11,22})
		} else { confirm_layout(&h, {1,8}, {33,22}) }
		testing.expect_value(t, consume_mapped(&r,&h,h.current,7,{.Release,1,3,{},1,0},control_at,control_live), .Cancel)
		testing.expect_value(t, consume_mapped(&r,&h,h.current,h.current.layout,{.Release,1,4,{},1,0},control_at,control_live), .None)
		testing.expect(t, !r.dragging && r.previous == {} && r.held == {})
	}
}

@(test)
history_never_crosses_grants_or_accepts_unsynchronized_status :: proc(t: ^testing.T) {
	r := fixture()
	h: Layout_History(Controls)
	testing.expect(t, !confirm_layout(&h, {1,0}, {11,22}))
	testing.expect(t, confirm_layout(&h, {1,7}, {11,22}))
	for v in ([]Mapping{{1,7},{1,6},{0,8}}) {
		testing.expect(t, !confirm_layout(&h,v,{33,44}))
	}
	for m in ([]u64{0,6,8}) {
		testing.expect_value(t, consume_mapped(&r,&h,h.current,m,{.Press,1,1,{},1,0},control_at,control_live), .None)
	}
	testing.expect_value(t, consume_mapped(&r,&h,{1,8},7,{.Press,1,2,{},1,0},control_at,control_live), .None)
	testing.expect_value(t, consume_mapped(&r,&h,h.current,7,{.Press,1,3,{},1,0},control_at,control_live), .Press)
	testing.expect_value(t, consume_mapped(&r,&h,{},7,{.Release,1,4,{},1,0},control_at,control_live), .Cancel)
	testing.expect(t, confirm_layout(&h, {2,1}, {44,33}) && h.previous == 0 && h.before == {})
	reconcile(&r,2,r.settings)
	testing.expect_value(t, consume_mapped(&r,&h,h.current,1,{.Press,1,5,{},1,0},control_at,control_live), .None)
}
