package spin

import "os:abi"
import rt "os:native"

report :: proc "contextless" (suffix: string) {
	buf: [32]u8
	storage: rt.Args
	args := rt.args(&storage)
	name := rt.program()
	if len(args) != 1 || len(name)+1+len(args[0])+len(suffix) > len(buf) { rt.exit(1) }
	n := copy(buf[:], transmute([]u8)name)
	buf[n] = ' '
	n += 1
	n += copy(buf[n:], transmute([]u8)args[0])
	n += copy(buf[n:], transmute([]u8)suffix)
	rt.write(string(buf[:n]))
}

// Exercise the kernel-only part of a turn as well as the user loop.
// Every round spans multiple PIT ticks, even on a fast host. A tick
// serviced between steps must still count toward the worker's turn.
check_growth_turns :: proc "contextless" () {
	r, rc := rt.private_memory({op=abi.REGION_RESERVE, bytes=48<<20, alignment=abi.PAGE})
	if rc != 0 { rt.exit(2) }
	for _ in 0..<2 {
		before := rt.invoke(abi.SYS_STATS)
		start := rt.invoke(abi.SYS_MONOTONIC_NS)
		for {
			for op in ([2]u64{abi.REGION_COMMIT, abi.REGION_DECOMMIT}) {
				result, status := rt.private_memory({op=op, id=r.id, revision=r.revision, bytes=r.bytes})
				if status != 0 { rt.exit(3) }
				r = result
			}
			if rt.invoke(abi.SYS_MONOTONIC_NS)-start >= 40_000_000 { break }
		}
		if rt.invoke(abi.SYS_STATS) == before {
			report(" missed growth turn\r\n")
			rt.exit(4)
		}
	}
}

@(export)
user_main :: proc "c" () -> ! {
	report(" started\r\n")
	// Do actual work between reads. A turn can now end on a timer
	// interrupt or when syscall time exhausts the remaining budget.
	start := rt.invoke(abi.SYS_STATS)
	value := u64(start)+1
	for rt.invoke(abi.SYS_STATS) < start+5 {
		for i in 0..<100_000 { value = (value * 1664525 + 1013904223) ~ (value>>16) }
	}
	if value == 0 { rt.exit(1) }
	check_growth_turns()
	report(" finished\r\n")
	rt.exit(0)
}
