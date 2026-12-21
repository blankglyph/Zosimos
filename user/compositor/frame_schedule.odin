package compositor

import "os:protocol"

// At most one presentation per output can await acknowledgement.
// Frame addresses are private to one scene. Two different windows can
// have identical sequence numbers, so neither field alone is sufficient.
Frame_Output :: struct {
	frame: ^Copy_Frame,
	sequence: u64,
}

// The boot display has no refresh feedback. The Q35 pacing fixture
// uses the monotonic second as a shared phase reference for both views.
// This clock can only admit work, never acknowledge or release it.
GRID_REFRESH_HZ :: #config(GRID_REFRESH_HZ, 0)
#assert(GRID_REFRESH_HZ >= 0 && GRID_REFRESH_HZ <= 1_000_000_000)

// Round each absolute boundary up to a whole ns. Do not accumulate a
// rounded period or iterate over missed intervals after a long stall.
next_frame_ns :: proc "contextless" (now: int, hz: int) -> int {
	second :: 1_000_000_000
	if now < 0 || hz <= 0 || hz > second { return 0 }
	elapsed := now%second
	slot := elapsed*hz/second+1
	delay := (slot*second+hz-1)/hz-elapsed
	return now+delay if now <= max(int)-delay else 0
}

// Each session already holds its latest text and a level-triggered dirty
// indication. Never reserve a buffer or freeze that text while waiting.
Frame_Schedule :: struct {
	next: int,
}

admit_redraw :: proc "contextless" (schedule: ^Frame_Schedule, now: int, hz: int) -> bool {
	if now < schedule.next { return false }
	schedule.next = next_frame_ns(now, hz)
	return true
}

// Separate from view admission. Only the paired output experiment uses
// this estimate, after the display has finished reading the scene.
OUTPUT_PACE_HZ :: #config(OUTPUT_PACE_HZ, 0)
#assert(OUTPUT_PACE_HZ >= 0 && OUTPUT_PACE_HZ <= 1_000_000_000)

Commit_Clock :: struct {
	origin, next: int,
}

background_update :: proc "contextless" (batch: ^protocol.Output_Batch) -> bool {
	body := false
	for &w in batch.windows {
		if w.header != 0 || w.caret != {} { return false }
		if w.count != 0 { body = true }
	}
	return body
}

// Give subsequent frames a little preparation margin. Bound any hold to
// 1/8 period. A burst or idle gap starts a new stream immediately. A late
// arrival consumes its slot without moving the following deadline.
commit_deadline :: proc "contextless" (clock: ^Commit_Clock, now, hz: int) -> int {
	second :: 1_000_000_000
	if now < 0 || hz <= 0 || hz > second || now > max(int)-2*second {
		clock^ = {}
		return 0
	}
	period := second/hz
	due := clock.next
	if due == 0 || due-now > period/8 || now-due > period/2 {
		clock.origin = now+period/16
		clock.next = clock.origin+next_frame_ns(0, hz)
		return 0
	}
	clock.next = clock.origin+next_frame_ns(max(now,due)-clock.origin, hz)
	return due if due > now else 0
}
