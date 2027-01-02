// A normal output-only package. The large static variant is a packaging
// control, never an alternative way to pass the runtime growth exercise.
package memory_index

import "base:intrinsics"
import "base:runtime"
import "os:abi"
import rt "os:native"

SMALL :: 8192
FULL :: 600_000
offsets: [#config(INDEX_SLOTS, SMALL)]u64

emit :: proc "contextless" (s: string) {
	if n, rc := rt.write(s); rc != 0 || n != len(s) { rt.exit(2) }
}

// Generate one to 31 letters and a newline. The reference counts
// complete cycles and a triangular remainder without reading the stream.
reference :: proc "contextless" (i: int) -> u64 {
	r := i%31
	return u64(i/31*527 + r*(r+3)/2)
}

fill :: proc "contextless" (count: int, store: bool) -> u64 {
	line: [32]u8
	at, digest := u64(0), u64(0)
	for i in 0..<count {
		n := 1+i%31
		for j in 0..<n { line[j] = u8('a'+j%26) }
		line[n] = '\n'
		if store { intrinsics.volatile_store(&offsets[i], at) }
		if at != reference(i) { rt.exit(3) }
		digest = (digest ~ at)*1_099_511_628_211
		for b in line {
			at += 1
			if b == '\n' { break }
		}
	}
	if at != reference(count) { rt.exit(4) }
	return digest
}

// The odd step visits every slot of the power-of-two table exactly once.
lookup :: proc "contextless" () -> bool {
	for j in 0..<SMALL {
		i := (j*4051+17)%SMALL
		if intrinsics.volatile_load(&offsets[i]) != reference(i) { return false }
	}
	return true
}

@(export)
user_main :: proc "c" () -> ! {
	if rt.startup().version != abi.VERSION || rt.startup().private_pages != 0 { rt.exit(1) }
	when #config(INDEX_RECOVERY,false) {
		context = rt.app_context()
		run_recovery()
		rt.exit(0)
	}
	when #config(INDEX_HEAP,false) {
		context = rt.app_context()
		run_heap()
		rt.exit(0)
	}
	context = runtime.default_context()
	storage: rt.Args
	args := rt.args(&storage)
	if len(args) > 1 { rt.exit(5) }
	when #config(INDEX_WINDOW,false) {
		// The installed editor already occupies the ordinary construction
		// routes. Omit the static control table and use a fitting command.
		if len(args) != 1 || (args[0] != "hole" && args[0] != "crash") { rt.exit(5) }
		index_growth(args[0])
	} else when #config(INDEX_CREDIT,false) {
		pressure_index()
	} else when #config(INDEX_GROWTH,false) {
		if len(args) == 1 && (args[0] == "churn" || args[0] == "grow" || args[0] == "hole" || args[0] == "crash" || args[0] == "leave" || args[0] == "empty") {
			index_growth(args[0])
		}
	}
	if len(args) == 1 && args[0] == "stream" {
		hash := fill(FULL, false)
		text: [18]u8
		digits := "0123456789abcdef"
		for i in 0..<16 { text[15-i] = digits[(hash >> u32(i*4)) & 15] }
		text[16], text[17] = '\r', '\n'
		emit("600000 streamed, no stored index.\r\n")
		emit(string(text[:]))
		rt.exit(0)
	}
	_ = fill(SMALL, true)
	if len(args) == 1 && args[0] == "damage" {
		intrinsics.volatile_store(&offsets[SMALL-1], 0)
		if lookup() { rt.exit(6) }
		emit("Damaged index rejected.\r\n")
		rt.exit(0)
	}
	if !lookup() { rt.exit(7) }
	// Keep the refusal visible and the original table live. Even one
	// entry fails with the current SDK's default allocator.
	for count in ([2]int{1, FULL}) {
		table, err := make([]u64, count)
		if err != .Out_Of_Memory || table != nil || !lookup() { rt.exit(8) }
	}
	emit("No heap for 1 or 600000 entries.\r\n")
	emit("8192 offsets intact. Use stream.\r\n")
	if len(args) == 1 && args[0] == "hold" {
		rt.wait_any([]int{abi.SELF})
		rt.exit(9)
	}
	rt.exit(0)
}
