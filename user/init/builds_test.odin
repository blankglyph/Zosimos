#+build !freestanding
package init

import "core:testing"
import "os:abi"
import fs "os:storage"

@(test)
pending_preparation_requires_complete_evidence :: proc(t: ^testing.T) {
	table: Build_Table
	testing.expect(t, !builds_pending(&table))
	testing.expect_value(t, reserve_build(&table, 0, 7), abi.INVALID)
	testing.expect_value(t, reserve_build(&table, 41, 0), fs.OFFLINE)
	testing.expect(t, !builds_pending(&table))
	testing.expect_value(t, reserve_build(&table, 41, 7), 0)
	testing.expect(t, builds_pending(&table))
	testing.expect_value(t, reserve_build(&table, 41, 7), abi.INVALID)
	_, unbound := build_snapshot(&table, 7)
	testing.expect(t, !unbound)
	empty_for_display, visible := build_snapshot(&table, 7, started_only=true)
	testing.expect(t, visible && empty_for_display == fs.Live_Builds{version=fs.VERSION, volume=7})
	b := build_for(&table, 41)
	b.seal, b.digest[0] = 38, 19
	_, mismatch := build_snapshot(&table, 8)
	testing.expect(t, !mismatch)
	live, ok := build_snapshot(&table, 7)
	testing.expect(t, ok && live.seals[0] == 38 && live.digests[0] == b.digest)
	inert, valid := build_snapshot(&table, 7, started_only=true)
	testing.expect(t, valid && inert == empty_for_display)
	abort_build(&table, 41)
	testing.expect(t, !builds_pending(&table))
	empty, ready := build_snapshot(&table, 7)
	testing.expect(t, ready && empty == fs.Live_Builds{version=fs.VERSION, volume=7})
}

@(test)
independent_build_limit_preserves_every_use :: proc(t: ^testing.T) {
	table: Build_Table
	for i in 0..<len(table) {
		id := u64(i+17)
		testing.expect_value(t, reserve_build(&table, id, 42), 0)
		b := build_for(&table, id)
		b.seal, b.digest[0], b.access = 19+id%2, u8(id%2+1), 7+i
	}
	full := table
	testing.expect_value(t, reserve_build(&table, 92, 0), fs.OFFLINE)
	testing.expect_value(t, reserve_build(&table, 92, 42), abi.NO_SPACE)
	for b in full { abort_build(&table, b.id) }
	testing.expect(t, table == full && builds_pending(&table))
	live, ok := build_snapshot(&table, 42)
	testing.expect(t, ok)
	started, observed := build_snapshot(&table, 42, started_only=true)
	testing.expect(t, observed && started == live)
	for b,i in full {
		testing.expect(t, live.seals[i] == b.seal && live.digests[i] == b.digest)
	}
	// Model a closed task collected by a sibling before session loss.
	old: Command_Record
	old.row.id = full[0].id
	table[0] = {}
	testing.expect_value(t, reserve_build(&table, 92, 42), 0)
	abort_build(&table, old.row.id)
	testing.expect(t, installed_task(&table, &old) == nil && old.row.id == 0)
	testing.expect(t, build_for(&table, 92) == &table[0])
	abort_build(&table, 92)
	remaining, success := build_snapshot(&table, 42)
	testing.expect(t, success && remaining.seals[0] == 0 && remaining.digests[0] == {})
	testing.expect(t, remaining.seals[2] == full[0].seal && remaining.digests[2] == full[0].digest)
}

@(test)
third_build_preserves_each_terminal_opportunity :: proc(t: ^testing.T) {
	table: Build_Table
	terms: [2]Command_Record
	for i in 1..=3 { testing.expect_value(t,reserve_build(&table,u64(i),5),0) }
	testing.expect(t,!room_for_window(&table,terms[:]))
	terms[0].row.id = 2
	terms[1].row.id = 7
	testing.expect(t,!room_for_window(&table,terms[:]))
	terms[1].row.id = 3
	testing.expect(t,room_for_window(&table,terms[:]))
	testing.expect_value(t,reserve_build(&table,4,5),0)
	testing.expect(t,!room_for_window(&table,terms[:]))
	abort_build(&table,2)
	testing.expect(t,!room_for_window(&table,terms[:]))
	abort_build(&table,1)
	testing.expect(t,room_for_window(&table,terms[:]))
}
