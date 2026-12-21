// Test image only. A single scoped endpoint supplies a common start time
// and a stop level. Workers have no input, output or launcher grant.
package contention

import "os:abi"
import rt "os:native"

MS :: 1_000_000

busy :: proc "contextless" (gate: int, mixed: bool) -> ! {
	start := rt.invoke(abi.SYS_STATS)
	value: u64 = 1
	for {
		for _ in 0..<50_000 { value = (value * 1664525 + 1013904223) ~ (value>>16) }
		if mixed {
			for _ in 0..<16 {
				if rt.invoke(abi.SYS_CREATE, abi.SELF) != abi.DENIED { rt.exit(1) }
			}
			immediate, rc := rt.wait_until([]int{gate}, 0)
			if rc != 0 || !immediate.expired { rt.exit(1) }
		}
		state := rt.wait_any([]int{gate}, 0)
		if state < 0 { rt.exit(1) }
		if rt.ready(state, gate) { break }
	}
	if value == 0 || rt.invoke(abi.SYS_STATS) < start+10 { rt.exit(1) }
	rt.exit(0)
}

@(export)
user_main :: proc "c" () -> ! {
	gate := rt.handle("gate")
	epoch := rt.request(gate, 1, "")
	if epoch <= rt.monotonic_ns() { rt.exit(1) }
	period := 20*MS
	offset: int
	switch rt.program() {
	case "cpu-a", "cpu-b":
		wait, rc := rt.wait_until([]int{gate}, epoch)
		if rc != 0 || !wait.expired { rt.exit(1) }
		busy(gate, rt.program() == "cpu-b")
	case "pair-a", "pair-b": offset = 2
	case "later-a": offset = 4
	case "later-b": offset = 6
	case "later-c":
		// Sweep across the shorter Q35 turn and repeat phases. The
		// other four clients still exercise the shared 20 ms timeline.
		offset, period = 8, 1_300_000
	case: rt.exit(1)
	}
	due := epoch+offset*MS
	for {
		wait, rc := rt.wait_until([]int{gate}, due)
		if rc != 0 { rt.exit(1) }
		if rt.is_ready(&wait, gate) { rt.exit(0) }
		now := rt.monotonic_ns()
		if !wait.expired || now < due { rt.exit(1) }
		// Stay on the shared timeline and skip missed periods.
		due += (1+(now-due)/period)*period
	}
}
