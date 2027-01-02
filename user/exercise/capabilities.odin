package exercise

import "os:abi"
import "os:protocol"
import rt "os:native"

CALLBACK :: 0x8000_0000_0000_0003

// This same test image runs as an ordinary app with caller-selected grants.
worker :: proc "contextless" () -> ! {
	storage: rt.Args
	args := rt.args(&storage)
	if len(args) == 2 { object_worker(args[0], args[1]) }
	if len(args) != 1 { rt.exit(1) }
	when RETIREMENT_TEST {
		if args[0] == "timer" || args[0] == "exit" || args[0] == "fault" { retirement_worker(args[0]) }
	}
	if args[0] == "io" { io_worker() }
	if args[0] == "silent" || args[0] == "redirect" { output_worker(args[0] == "silent") }
	extra := rt.handle("peer")
	switch args[0] {
	case "A", "B", "Q": order_worker(args[0])
	case "cycle":
		back := rt.mint_endpoint(CALLBACK)
		if back < 0 || rt.request(extra, CALLBACK, "", back) != 42 { rt.exit(1) }
		rt.exit(0)
	case "exchange":
		if rt.request(extra, 3, "") != abi.DENIED { rt.exit(1) }
		handle := rt.request(extra, CALLBACK, "", rt.handle(protocol.OUTPUT))
		if handle < 0 || rt.request(handle, protocol.READ, "") != abi.DENIED ||
		   rt.request(handle, protocol.WRITE, "endpoint received\r\n") != len("endpoint received\r\n") ||
		   rt.close(handle) != 0 || rt.close(handle) != abi.DENIED { rt.exit(1) }
		rt.exit(0)
	case "survive":
		// Close an intermediate grant. Its child must remain in the tree.
		alias := rt.duplicate(extra)
		if alias < 0 || rt.close(extra) != 0 ||
		   rt.request(alias, CALLBACK, "sibling") != 42 { rt.exit(1) }
		rt.exit(0)
	case "revoke":
		if rt.request(extra, CALLBACK, "") != abi.CLOSED ||
		   rt.wait_any([]int{extra}, 0) != abi.CLOSED ||
		   rt.duplicate(extra) != abi.CLOSED ||
		   rt.close(extra) != 0 { rt.exit(1) }
		rt.exit(0)
	case "child first":
		child := rt.launch_on(extra, nil, "fault")
		if child < 0 || rt.wait_any([]int{child}) <= 0 { rt.exit(1) }
		// Deliberately abandon a completed child.
		rt.exit(0)
	case "owner first":
		callback := rt.mint_endpoint(CALLBACK)
		if callback < 0 || launch_worker(extra, callback, "orphan") < 0 {
			rt.exit(1)
		}
		// Fault while owning a live child. Its only wakeup is our death.
		rt.startup().version = 0
	case "orphan":
		if rt.wait_any([]int{extra}) == abi.CLOSED { rt.exit(0) }
		for { rt.invoke(abi.SYS_SLEEP_TICK) }
	}
	rt.exit(1)
}

launch_worker :: proc "contextless" (launcher, peer: int, mode: string) -> int {
	return rt.launch_on(launcher, []rt.Grant{{"peer", peer}}, "worker", mode)
}

exercise_capabilities :: proc "contextless" (baseline, launcher, stats: int) {
	callback := rt.mint_endpoint(CALLBACK, reply_cap=true)
	if callback < 0 || rt.request(callback, CALLBACK, "") != abi.DENIED ||
	   rt.duplicate(stats) != abi.DENIED || rt.close(abi.SELF) != abi.DENIED ||
	   launch_worker(launcher, stats, "exchange") != abi.DENIED { rt.exit(1) }
	// Failed launches must leave all offered endpoints usable.
	for i in 0..<20 {
		if rt.launch_on(launcher, []rt.Grant{{"peer", callback}}, "missing") != abi.NOT_FOUND { rt.exit(1) }
	}
	grants := []rt.Grant{{"peer", callback}, {protocol.OUTPUT, rt.handle(protocol.OUTPUT)}}
	child := rt.launch_on(launcher, grants, "worker", "exchange")
	if child < 0 || rt.close(callback) != 0 || rt.duplicate(child) != abi.DENIED ||
	   rt.receive().op != CALLBACK { rt.exit(1) }
	output := rt.accept_endpoint()
	if output < 0 || rt.accept_endpoint() != abi.NOT_FOUND ||
	   rt.try_reply(0, child) != abi.DENIED || rt.try_reply(0, output) != 0 ||
	   rt.close(output) != abi.DENIED || !exited(child) { rt.exit(1) }

	// Revocation cancels a queued call and invalidates all local copies.
	callback = rt.mint_endpoint(CALLBACK)
	alias := rt.duplicate(callback)
	child = launch_worker(launcher, alias, "revoke")
	if callback < 0 || alias < 0 || child < 0 || rt.wait_any([]int{abi.SELF}) <= 0 ||
	   rt.revoke(CALLBACK) != 0 || rt.wait_any([]int{abi.SELF}, 0) != 0 ||
	   rt.duplicate(alias) != abi.CLOSED || rt.close(alias) != 0 || rt.close(callback) != 0 ||
	   !exited(child) { rt.exit(1) }

	// An accepted caller offers a callback to itself. A rejected nested
	// CALL must not consume the original reply or park the server.
	callback = rt.mint_endpoint(CALLBACK)
	child = launch_worker(launcher, callback, "cycle")
	if callback < 0 || child < 0 { rt.exit(1) }
	m, count := rt.receive_offers()
	if m.op != CALLBACK || count != 1 { rt.exit(1) }
	back := rt.accept_endpoint(CALLBACK, abi.REPLY_VALUE)
	if back < 0 || rt.request(back, CALLBACK, "") != abi.DEADLOCK ||
	   rt.close(back) != 0 || rt.try_reply(42) != 0 || !exited(child) ||
	   rt.close(callback) != 0 { rt.exit(1) }

	for i in 0..<20 {
		// CLOSE detaches a live child. Let it finish by revoking its callback.
		callback = rt.mint_endpoint(CALLBACK)
		live := launch_worker(launcher, callback, "orphan")
		if callback < 0 || live < 0 || rt.close(live) != 0 || !wait_denied(live) ||
		   rt.revoke(CALLBACK) != 0 || rt.close(callback) != 0 { rt.exit(1) }
		done := rt.launch("fault")
		if done < 0 || rt.wait_any([]int{done}) <= 0 || rt.close(done) != 0 ||
		   !wait_denied(done) { rt.exit(1) }
		owner := launch_worker(launcher, launcher, "child first")
		if owner < 0 || !exited(owner) { rt.exit(1) }
		owner = launch_worker(launcher, launcher, "owner first")
		if owner < 0 || !page_faulted(owner, abi.STARTUP) { rt.exit(1) }
		// Allow the detached orphan to run and return all its frames.
		for j in 0..<100 {
			if rt.invoke(abi.SYS_STATS, stats) == baseline { break }
			rt.invoke(abi.SYS_SLEEP_TICK)
		}
		if rt.invoke(abi.SYS_STATS, stats) != baseline { rt.exit(1) }
	}
	rt.write("capability transfer and cleanup passed\r\n")
}
