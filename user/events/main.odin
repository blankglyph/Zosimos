package events

import "os:abi"
import rt "os:native"
import "os:protocol"

// Exercise the real kernel and the native value copy. No other task
// needs to be trusted to publish or revoke these local test endpoints.
check_wait_results :: proc "contextless" () {
	live := rt.mint_endpoint(71)
	lost := rt.mint_endpoint(72)
	branch := rt.duplicate(lost)
	if live <= 0 || lost <= 0 || branch <= 0 || rt.set_ready(71, true) != 0 || rt.revoke(72) != 0 { rt.exit(1) }
	now := rt.monotonic_ns()
	saved, rc := rt.wait_until([]int{live, lost}, now, []int{branch})
	if now < 0 || rc != 0 || !saved.expired || !rt.is_ready(&saved, live) ||
	   !rt.is_closed(&saved, lost) || !rt.is_closed(&saved, branch) ||
	   rt.is_ready(&saved, lost) || rt.is_closed(&saved, live) { rt.exit(1) }
	if rt.close(lost) != 0 { rt.exit(1) }
	fresh := rt.mint_endpoint(73)
	if fresh <= 0 || abi.slot_of(u64(fresh)) != abi.slot_of(u64(lost)) || rt.is_closed(&saved, fresh) { rt.exit(1) }
	bad, err := rt.wait_until([]int{live, lost}, now)
	if err != abi.DENIED || bad != (rt.Events{}) || !rt.is_closed(&saved, lost) { rt.exit(1) }
	released, ok := rt.wait_events(nil, 0, []int{fresh})
	if ok != 0 || !rt.is_ready(&released, fresh) || released.expired || rt.is_closed(&released, fresh) { rt.exit(1) }

	// Reusing a due time across unrelated readiness must not restart it.
	due := rt.monotonic_ns() + 25_000_000
	for _ in 0..<3 {
		early, status := rt.wait_until([]int{live}, due)
		if status != 0 || !rt.is_ready(&early, live) { rt.exit(1) }
	}
	if rt.set_ready(71, false) != 0 { rt.exit(1) }
	timeout, status := rt.wait_until([]int{live}, due)
	if status != 0 || !timeout.expired || rt.is_ready(&timeout, live) ||
	   rt.monotonic_ns() < due || !rt.is_ready(&saved, live) { rt.exit(1) }
	if rt.close(live) != 0 || rt.close(branch) != 0 || rt.close(fresh) != 0 { rt.exit(1) }
	rt.write("wait snapshots and deadlines passed\r\n")
}

// The same binary runs as the reader (shell grants) and a delayed writer
// (ordinary app grants). The host sends no input until it sees both writes.
@(export)
user_main :: proc "c" () -> ! {
	if rt.program() == "writer" {
		if rt.wait_any([]int{abi.SELF}, 100) != 0 { rt.exit(1) }
		rt.write("delayed writer\r\n")
		rt.exit(42)
	}

	check_wait_results()
	reader := rt.handle(protocol.INPUT)
	buf: [8]u8
	input := []int{reader}
	_, status := rt.try_read(reader, buf[:])
	if status != abi.WOULD_BLOCK || rt.wait_any(input, 0) != 0 ||
	   rt.wait_any(input, 20) != 0 || rt.set_ready(protocol.READ, true) != 0 ||
	   rt.wait_any(input, 0) != 0 { rt.exit(1) }
	// Publishing on our own service cannot make the console readable.
	if rt.set_ready(protocol.READ, false) != 0 { rt.exit(1) }
	rt.write("waiting for input or exit\r\n")
	child := rt.launch_with_output(rt.handle(protocol.OUTPUT), "writer")
	if child < 0 { rt.exit(1) }
	events := rt.wait_any([]int{reader, child}, 2000)
	if !rt.ready(events, child) || rt.ready(events, reader) ||
	   !rt.ready(rt.wait_any([]int{child}, 0), child) { rt.exit(1) }
	result, rc := rt.wait(child)
	if rc != 0 || result.kind != .Exited || result.exit_code != 42 { rt.exit(1) }
	result, rc = rt.wait(child)
	if rc != abi.DENIED || result.kind != .None { rt.exit(1) }
	rt.write("exit collected before input\r\n")

	child = rt.launch_with_output(rt.handle(protocol.OUTPUT), "writer")
	if child < 0 { rt.exit(1) }
	rt.write("blocking read\r\n")
	n, read_rc := rt.read(reader, buf[:])
	if n != 1 || read_rc != 0 || buf[0] != 'x' { rt.exit(1) }
	result, rc = rt.wait(child)
	if rc != 0 || result.kind != .Exited || result.exit_code != 42 { rt.exit(1) }
	_, status = rt.try_read(reader, buf[:])
	if status != abi.WOULD_BLOCK || rt.wait_any(input, 0) != 0 { rt.exit(1) }
	rt.write("one byte consumed\r\n")
	// On Q35 the CPU can halt with its local timer stopped here.
	before := rt.monotonic_ns()
	rt.write("waiting without a deadline\r\n")
	idle, idle_rc := rt.wait_events(input)
	if idle_rc != 0 || idle.expired || !rt.is_ready(&idle, reader) ||
	   rt.monotonic_ns()-before < 100_000_000 { rt.exit(1) }
	rt.write("idle clock advanced\r\n")
	for { rt.wait_any([]int{abi.SELF}) }
}
