package exercise

import "base:intrinsics"
import "os:abi"
import rt "os:native"

RETIREMENT_TEST :: #config(RETIREMENT_TEST, false)

when RETIREMENT_TEST {
	// Use ordinary guest requests. Sparse leaves keep both owners in cleanup
	// long enough for a third worker to expire more than once in a turn.
	retirement_worker :: proc "contextless" (mode: string) -> ! {
		if mode == "timer" {
			for _ in 0..<4096 {
				result, rc := rt.wait_until([]int{abi.SELF}, rt.monotonic_ns()+120_000)
				if rc != 0 || !result.expired { rt.exit(1) }
			}
			rt.exit(0)
		}
		r, rc := rt.private_memory({op=abi.REGION_RESERVE, bytes=1<<30, alignment=1<<30})
		if rc != 0 { rt.exit(2) }
		for i in 0..<512 {
			r, rc = rt.private_memory({op=abi.REGION_COMMIT, id=r.id, revision=r.revision,
			                           offset=u64(i)<<21, bytes=abi.PAGE})
			if rc != 0 { rt.exit(3) }
		}
		if mode == "fault" { intrinsics.trap() }
		rt.exit(0)
	}

	exercise_retirement :: proc "contextless" (stats: int) -> ! {
		baseline := rt.invoke(abi.SYS_STATS, stats)
		timer := rt.launch("worker", "timer")
		normal := rt.launch("worker", "exit")
		fault := rt.launch("worker", "fault")
		if baseline <= 0 || min(timer,normal,fault) < 0 || !exited(normal) { rt.exit(1) }
		result, rc := rt.wait(fault)
		if rc != 0 || result.kind != .Faulted || result.fault.vector != 6 || !exited(timer) ||
		   rt.invoke(abi.SYS_STATS, stats) != baseline { rt.exit(1) }
		rt.write("retirement workers collected\r\n")
		for { rt.invoke(abi.SYS_SLEEP_TICK) }
	}
}
