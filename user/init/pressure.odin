package init

import "os:abi"
import "os:protocol"
import rt "os:native"

when #config(MEMORY_TEST, false) {
	// Only the matched diagnostic kernel lets its factory query the
	// unreserved balance. Hold it in a real reservation across failures.
	PRESSURE_KEY :: 96
	pressure_child, spare: int

	pressure_scene :: proc "contextless" (id: u64) {
		if id == 0 { return }
		if pressure_child == 0 {
			spare = rt.invoke(abi.SYS_STATS, abi.FACTORY)
			if spare < abi.LAUNCH_FRAMES { rt.exit(1) }
			pressure_child = rt.invoke(abi.SYS_CREATE_RESERVED, abi.FACTORY, PRESSURE_KEY, spare)
			if pressure_child <= 0 { rt.exit(1) }
		}
		if rt.invoke(abi.SYS_STATS, abi.FACTORY) != 0 ||
		   rt.invoke(abi.SYS_CREATE, abi.FACTORY) != abi.NO_SPACE { rt.exit(1) }
		if id == SERVICE_RESTARTS {
			if rt.invoke(abi.SYS_ABORT, pressure_child) != 0 ||
			   rt.invoke(abi.SYS_STATS, abi.FACTORY) != 0 { rt.exit(1) }
			retire(PRESSURE_KEY)
			if rt.invoke(abi.SYS_STATS, abi.FACTORY) != spare { rt.exit(1) }
			child := rt.invoke(abi.SYS_CREATE, abi.FACTORY)
			if child <= 0 || rt.invoke(abi.SYS_ABORT, child) != 0 { rt.exit(1) }
		}
	}
}

when #config(LIMIT_TEST, false) {
	// Retain copies outside all three services so a successful restart
	// cannot be explained by the old clients merely closing their handles.
	stale_screen, stale_keys: int
	abort_first_scene: bool

	retain_old_routes :: proc "contextless" () {
		stale_screen = rt.invoke(abi.SYS_CONTROL_ENDPOINT, grid.display, protocol.PRESENT)
		stale_keys = rt.invoke(abi.SYS_CONTROL_ENDPOINT, grid.keyboard, protocol.KEY_EVENT)
		if stale_screen <= 0 || stale_keys <= 0 { rt.exit(1) }
	}

	check_old_routes :: proc "contextless" (release: bool) {
		for h in ([2]int{stale_screen, stale_keys}) {
			if rt.invoke(abi.SYS_ENDPOINT_INFO, h) != abi.CLOSED { rt.exit(1) }
			if release { rt.close(h) }
		}
	}

	check_monitor_pressure :: proc "contextless" (service: ^Monitor, scene: bool) {
		before := service^
		slots: [abi.HANDLE_COUNT]int
		count := 0
		for {
			h := rt.mint_endpoint(0)
			if h == abi.NO_SPACE { break }
			if h <= 0 { rt.exit(1) }
			slots[count] = h
			count += 1
		}
		if rt.invoke(abi.SYS_CREATE_RESERVED, abi.FACTORY, 95, abi.LAUNCH_FRAMES) != abi.NO_SPACE ||
		   rt.invoke(abi.SYS_RETIRE_RESERVATION, abi.FACTORY, 95) != abi.NOT_FOUND { rt.exit(1) }
		// Refuse the real replacement path at each insufficient count.
		needed := 2 if scene else 1
		for i in 0..<needed {
			if start_monitored(service, scene, before.instance) != abi.NO_SPACE ||
			   service^ != before || rt.close(slots[i]) != 0 { rt.exit(1) }
		}
		for h in slots[needed:count] { if rt.close(h) != 0 { rt.exit(1) } }
	}
}
