#+build !freestanding
package compositor

import "core:testing"
import "os:abi"
import "os:protocol"
import term "os:terminal"

@(test)
one_pending_presentation_across_both_windows :: proc(t: ^testing.T) {
	output: Frame_Output
	pixels: [4][1]protocol.RGB
	area := protocol.Rect{0,0,1,1}
	left := Surface{area,pixels[0][:],false}
	right := Surface{area,pixels[1][:],false}
	a := Copy_Frame{pending={area,pixels[2][:],false}}
	b := Copy_Frame{pending={area,pixels[3][:],false}, focus_request=7}
	first, rc := acquire(&a)
	testing.expect(t, rc == 0 && write_region(&a, first, area, []protocol.RGB{{1,2,3}}))
	testing.expect(t, present_frame(&output, &a, first, &left) == 0)
	second, claimed := acquire(&b, focus=7)
	testing.expect(t, claimed == 0 && first == second)
	testing.expect(t, write_region(&b, second, area, []protocol.RGB{{4,5,6}}))
	m: abi.Message
	caret := Grid_Caret{GRID_PRESENT_VERSION,2,3}
	testing.expect(t, encode_frame(&m, 13, {.Present_Grid,second}, caret=caret))
	status, seq := receive_frame(&output, &b, &right, &m, true)
	testing.expect(t, status == abi.BUSY && seq == 0 && !right.visible && b.caret == {})
	testing.expect(t, b.phase == .Writing && b.activation == 7 && !retire_surface(&left, &a))
	testing.expect(t, !acknowledged(&output, &b, second) && !acknowledged(&output, &a, first+1))
	testing.expect(t, acknowledged(&output, &a, first))
	testing.expect(t, write_region(&b, second, area, []protocol.RGB{{7,8,9}}))
	testing.expect(t, encode_frame(&m, 13, {.Present_Grid,second}, caret=caret))
	status, seq = receive_frame(&output, &b, &right, &m, true)
	testing.expect(t, status == 0 && seq == second && right.pixels[0] == {7,8,9} && b.caret == caret)
	testing.expect(t, !acknowledged(&output, &a, first) && acknowledged(&output, &b, second, 7))
	testing.expect(t, output == {} && left.pixels[0] == {1,2,3})
}

@(test)
frame_deadlines_skip_missed_intervals_without_drift :: proc(t: ^testing.T) {
	for hz in ([]int{60, 120, 144, 240}) {
		now := 0
		for i in 1..=hz {
			now = next_frame_ns(now, hz)
			testing.expect(t, now == (i*1_000_000_000+hz-1)/hz)
		}
		testing.expect(t, now == 1_000_000_000)
	}
	testing.expect(t, next_frame_ns(0, 0) == 0 && next_frame_ns(max(int), 60) == 0)
	testing.expect(t, next_frame_ns(99_999_999, 60) == 100_000_000)
	testing.expect(t, next_frame_ns(100_000_000, 60) == 116_666_667)
	testing.expect(t, next_frame_ns(5_000_000_123, 60) == 5_016_666_667)
}

@(test)
commit_clock_uses_absolute_slots_and_skips_late_frames :: proc(t: ^testing.T) {
	for hz in ([]int{60,120,144,240}) {
		clock: Commit_Clock
		first := 987_654_321
		margin := 1_000_000_000/hz/16
		testing.expect(t, commit_deadline(&clock, first, hz) == 0)
		for i in 1..=2*hz {
			now := first+(i*1_000_000_000+hz-1)/hz
			// A missed slot must not delay this update or the next.
			if i == 3 { testing.expect(t, commit_deadline(&clock, now+2*margin, hz) == 0) }
			else { testing.expect(t, commit_deadline(&clock, now, hz) == now+margin) }
		}
	}
}

@(test)
commit_clock_bypasses_bursts_idle_and_disabled_output :: proc(t: ^testing.T) {
	clock: Commit_Clock
	testing.expect(t, commit_deadline(&clock, 0, 60) == 0)
	testing.expect(t, commit_deadline(&clock, 2_000_000, 60) == 0)
	testing.expect(t, commit_deadline(&clock, 8_000_000_000, 60) == 0)
	due := clock.next
	testing.expect(t, commit_deadline(&clock, due-2_083_333, 60) == due)
	testing.expect(t, commit_deadline(&clock, clock.next-2_083_334, 60) == 0)
	testing.expect(t, commit_deadline(&clock, clock.next, 60) == 0)
	testing.expect(t, commit_deadline(&clock, max(int), 60) == 0 && clock == {})
	testing.expect(t, commit_deadline(&clock, 0, 0) == 0 && clock == {})
}

@(test)
only_background_content_can_wait :: proc(t: ^testing.T) {
	batch: protocol.Output_Batch
	testing.expect(t, !background_update(&batch))
	batch.windows[1].count = 1
	testing.expect(t, background_update(&batch))
	batch.windows[0].header = 1
	testing.expect(t, !background_update(&batch))
	batch.windows[0] = {count=1, caret={1,1,1,1}}
	testing.expect(t, !background_update(&batch))
	batch.windows[0] = {}
	batch.windows[1].caret = {1,1,1,1}
	testing.expect(t, !background_update(&batch))
}

@(test)
deferred_redraw_reads_the_newest_complete_session :: proc(t: ^testing.T) {
	left, right: Frame_Schedule
	doc := term.Text_Buffer{columns=44, rows=8, revision=1}
	input: term.Queue
	testing.expect(t, admit_redraw(&left, 0, 60))
	due := left.next
	m: abi.Message
	for c, i in "abc" {
		m = abi.Message{op=protocol.WRITE, length=1}
		m.bytes[0] = u8(c)
		status, changed := term.session_request(&doc, &input, &m)
		testing.expect(t, status == 1 && changed && !admit_redraw(&left, i+1, 60))
	}
	testing.expect(t, admit_redraw(&right, 10, 60) && right.next == due)
	testing.expect(t, !admit_redraw(&left, due-1, 60) && admit_redraw(&left, due, 60))
	frozen, transfer: term.Screen_Transfer
	view := term.Text_Buffer{columns=44, rows=8}
	term.screen_request(&m, protocol.SCREEN_READ, &transfer)
	ok, began := term.screen_reply(&frozen, &doc, &m)
	valid, complete := term.accept_screen(&transfer, &view, &m)
	testing.expect(t, ok && began && valid && complete && view.revision == doc.revision)
	testing.expect(t, view.column == 3 && view.lines[0] == doc.lines[0])
	testing.expect(t, admit_redraw(&left, 5_000_000_000, 60) && !admit_redraw(&left, 5_000_000_001, 60))
}
