#+build !freestanding
package gesture

import "core:testing"

// Small synthetic event times. No preference defaults are fixed here.
fixture :: proc() -> Recognizer {
	return {generation=1, settings={4,3,100}}
}

@(test)
press_and_first_click_never_wait_for_a_second :: proc(t: ^testing.T) {
	r := fixture()
	testing.expect_value(t, consume(&r, {.Press,1,10,{-2,0},1,8}), .Press)
	testing.expect_value(t, consume(&r, {.Release,1,20,{-2,0},1,8}), .Click)
	testing.expect_value(t, consume(&r, {.Press,1,110,{1,0},1,8}), .Press)
	testing.expect_value(t, consume(&r, {.Release,1,112,{1,0},1,8}), .Double_Click)
	testing.expect_value(t, consume(&r, {.Press,1,114,{1,0},1,8}), .Press)
	testing.expect_value(t, consume(&r, {.Release,1,115,{1,0},1,8}), .Click)
}

@(test)
double_click_requires_same_item_button_time_and_distance :: proc(t: ^testing.T) {
	for next in ([]Event{
		{.Press,1,25,{},1,9}, {.Press,1,25,{},2,8},
		{.Press,1,111,{},1,8}, {.Press,1,25,{0,-4},1,8},
	}) {
		r := fixture()
		consume(&r, {.Press,1,10,{},1,8})
		testing.expect_value(t, consume(&r, {.Release,1,20,{},1,8}), .Click)
		testing.expect_value(t, consume(&r, next), .Press)
		up := next
		up.kind = .Release
		testing.expect_value(t, consume(&r, up), .Click)
	}
}

@(test)
crossing_survives_return_to_origin_and_breaks_click_sequence :: proc(t: ^testing.T) {
	r := fixture()
	consume(&r, {.Press,1,10,{},1,8})
	consume(&r, {.Release,1,11,{},1,8})
	consume(&r, {.Press,1,12,{},1,8})
	testing.expect_value(t, consume(&r, {.Move,1,13,{-4,1},1,8}), .None)
	testing.expect_value(t, consume(&r, {.Move,1,14,{-5,1},1,8}), .Drag_Start)
	testing.expect_value(t, consume(&r, {.Move,1,15,{},1,8}), .Drag)
	testing.expect_value(t, consume(&r, {.Release,1,16,{},1,8}), .Drag_End)
	consume(&r, {.Press,1,17,{},1,8})
	testing.expect_value(t, consume(&r, {.Release,1,18,{},1,8}), .Click)
}

@(test)
release_does_not_commit_outside_or_on_a_replacement :: proc(t: ^testing.T) {
	for up in ([]Event{{.Release,1,11,{},1,0}, {.Release,1,11,{},1,9}, {.Release,1,11,{5,0},1,8}}) {
		r := fixture()
		consume(&r, {.Press,1,10,{},1,8})
		testing.expect_value(t, consume(&r, up), .Release)
		testing.expect_value(t, consume(&r, up), .None)
	}
}

@(test)
independent_cancellation_discards_buffered_work :: proc(t: ^testing.T) {
	r := fixture()
	consume(&r, {.Press,1,10,{},1,8})
	consume(&r, {.Move,1,11,{5,0},1,8})
	testing.expect_value(t, reconcile(&r, 0, {}), .Cancel)
	testing.expect_value(t, consume(&r, {.Release,1,12,{},1,8}), .None)
	testing.expect_value(t, reconcile(&r, 2, fixture().settings), .None)
	testing.expect_value(t, consume(&r, {.Press,2,13,{},1,8}), .Press)
	testing.expect_value(t, consume(&r, {.Release,1,12,{},1,8}), .None)
	testing.expect_value(t, consume(&r, {.Release,2,14,{},1,8}), .Click)
	reconcile(&r, 3, r.settings)
	consume(&r, {.Press,3,15,{},1,8})
	testing.expect_value(t, consume(&r, {.Release,3,16,{},1,8}), .Click)
}

@(test)
contradictory_edges_cancel_without_release :: proc(t: ^testing.T) {
	for bad in ([]Event{{.Release,1,9,{},1,8}, {.Press,1,11,{},1,8}, {.Release,1,11,{},2,8}}) {
		r := fixture()
		consume(&r, {.Press,1,10,{},1,8})
		testing.expect_value(t, consume(&r, bad), .Cancel)
		testing.expect_value(t, consume(&r, {.Release,1,12,{},1,8}), .None)
	}
	testing.expect(t, !within({min(i64),0}, {max(i64),0}, max(u32)))
}
