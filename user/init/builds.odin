package init

import "os:abi"
import rt "os:native"
import fs "os:storage"

// The launch ID never recurs during this boot. Only the factory holds
// these records. No window, terminal index or registration is a key.
// Reserve before starting the loader. A nonzero access handle transfers
// ownership from the inert construction to the exact executing task.
Build_Use :: struct {
	id, volume, seal: u64,
	digest: [32]u8,
	access: int,
}
Build_Table :: [fs.BUILD_LIMIT]Build_Use
builds_in_use: Build_Table

build_for :: proc "contextless" (table: ^Build_Table, id: u64) -> ^Build_Use {
	if id != 0 {
		for &b in table { if b.id == id { return &b } }
	}
	return nil
}

// A live terminal lease covers its own opportunity until that command
// ends. An absent record, including a built-in command, still needs one.
room_for_window :: proc "contextless" (table: ^Build_Table, terminals: []Command_Record) -> bool {
	free := 0
	for b in table { free += int(b.id == 0) }
	for t in terminals { free -= int(build_for(table,t.row.id) == nil) }
	return free > 0
}

reserve_build :: proc "contextless" (table: ^Build_Table, id, volume: u64) -> int {
	// An unreadable boot record leaves no home binding. Freeing a slot cannot help.
	if volume == 0 { return fs.OFFLINE }
	if id == 0 || build_for(table,id) != nil { return abi.INVALID }
	for &b in table {
		if b.id == 0 {
			b = {id=id, volume=volume}
			return 0
		}
	}
	return abi.NO_SPACE
}

// A failed or cancelled preparation cannot retire a started task.
abort_build :: proc "contextless" (table: ^Build_Table, id: u64) {
	b := build_for(table,id)
	if b != nil && b.access == 0 { b^ = {} }
}

inspect_build :: proc "contextless" (b: ^Build_Use) -> int {
	if b.access <= 0 { return abi.INVALID }
	state := rt.invoke(abi.SYS_INSPECT,b.access)
	if state == abi.CLOSED {
		if rt.close(b.access) != 0 { rt.exit(1) }
		b^ = {}
	}
	return state
}

collect_builds :: proc "contextless" () {
	for &b in builds_in_use {
		if b.access > 0 { inspect_build(&b) }
	}
}

builds_pending :: proc "contextless" (table: ^Build_Table) -> bool {
	for b in table { if b.id != 0 { return true } }
	return false
}

// Querying an unbound preparation cannot certify absence, even if the
// provider that held its initial selection lease has just disappeared.
build_snapshot :: proc "contextless" (table: ^Build_Table, volume: u64, started_only := false) -> (fs.Live_Builds, bool) {
	live := fs.Live_Builds{version=fs.VERSION, volume=volume}
	for b,i in table {
		if b.id == 0 || started_only && b.access <= 0 { continue }
		if b.volume != volume || b.seal <= 5 { return {}, false }
		live.seals[i], live.digests[i] = b.seal, b.digest
	}
	return live, volume != 0
}
