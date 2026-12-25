#+build !freestanding
package init

import "core:testing"
import "os:abi"
import "os:protocol"

@(test)
only_a_whole_matching_answer_counts :: proc(t: ^testing.T) {
	feed :: proc(u: ^Unlock, bytes: []u8) -> (last: int) {
		for b in bytes { if rc := answer_byte(u, b); rc != 0 { last = rc } }
		return
	}
	mark := u8(abi.Boot_Stage.Release_Answer)
	question := Unlock{asked=true, token=0x04030201}
	u := question
	testing.expect_value(t, feed(&u, {mark, 1, 2, 3, 4}), 0)
	testing.expect_value(t, feed(&u, {1}), 1)
	refused := [5]struct { code: u8, rc: int }{{2, protocol.DISK_MOVED}, {3, protocol.DISK_PROTECTED},
	                                           {4, protocol.DISK_UNCERTAIN}, {0, protocol.DISK_UNCERTAIN}, {255, protocol.DISK_UNCERTAIN}}
	for r in refused {
		u = question
		testing.expect_value(t, feed(&u, {mark, 1, 2, 3, 4, r.code}), r.rc)
	}
	// An answer to an earlier question, whole or cut off at any byte, never counts.
	stale := [6]u8{mark, 9, 2, 3, 4, 1}
	for from in 0..<len(stale) {
		u = question
		testing.expect_value(t, feed(&u, stale[from:]), 0)
		testing.expect_value(t, feed(&u, {mark, 1, 2, 3, 4, 1}), 1)
	}
	for at in 0..<5 {
		u = question
		wrong := [6]u8{mark, 1, 2, 3, 4, 1}
		wrong[at] ~= 0x40
		testing.expect_value(t, feed(&u, wrong[:]), 0)
	}
}
