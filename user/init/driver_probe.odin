package init

import "os:abi"
import hw "os:drivers"
import rt "os:native"
import "os:protocol"

when #config(SUPERVISION_TEST, false) {
	// Q35 diagnostic only. One trusted group, owned by critical init for
	// the whole boot. A restarted coordinator receives no task handles.
	Probe_Service :: struct {
		slot, control, access: int,
		watch: hw.Driver_Watch,
		completion: abi.Completion,
	}
	Probe_Coordinator :: struct {
		state: hw.Coordinator,
		control, access, endpoint: int,
	}

	observe_grant :: proc "contextless" (s: ^Probe_Service) -> hw.Observation {
		b := s.watch.binding
		state := rt.invoke(abi.PCI_GRANT_STATE, s.control, s.slot, int(b.device))
		if state <= 0 { return {} }
		// Both service protocols were checked before making the watches.
		return {b, abi.PCI_Grant_State(state), s.control > 0}
	}

	start_probe_coordinator :: proc "contextless" (c: ^Probe_Coordinator) {
		if !hw.start_coordinator(&c.state, 3) { rt.exit(1) }
		data := (cast(^[size_of(u64)]u8)&c.state.session)[:]
		c.control = spawn({key="hwcoord", label="hwcoord"}, data, .App, 0, reserve=DESKTOP_KEY, access=&c.access)
		if c.control <= 0 { rt.exit(1) }
		c.endpoint = rt.invoke(abi.SYS_CONTROL_ENDPOINT, c.control, hw.REVIEW)
		if c.endpoint <= 0 { rt.exit(1) }
	}

	stop_probe_task :: proc "contextless" (control, access: int) -> abi.Completion {
		if rt.invoke(abi.SYS_TERMINATE, access) != 0 { rt.exit(1) }
		rt.close(access)
		wait := rt.invoke(abi.SYS_MAKE_WAIT, control)
		if wait <= 0 { rt.exit(1) }
		result, rc := rt.wait(wait)
		if rc != 0 || result.kind != .Terminated { rt.exit(1) }
		return result
	}

	lose_probe_coordinator :: proc "contextless" (c: ^Probe_Coordinator) {
		rt.close(c.endpoint)
		stop_probe_task(c.control, c.access)
		hw.lose_coordinator(&c.state, c.state.session)
	}

	// The response is bound to this submission and generation. A caller
	// must recheck the control, kernel grant and owner before accepting it.
	ask_probe_coordinator :: proc "contextless" (c: ^Probe_Coordinator, s: ^Probe_Service) -> (hw.Review, hw.Disposition) {
		r := hw.begin_review(&c.state, &s.watch, observe_grant(s))
		if r.serial == 0 { rt.exit(1) }
		m := rt.message()
		m^ = {op=hw.REVIEW, length=size_of(r)}
		(cast(^hw.Review)&m.bytes[0])^ = r
		h := rt.submit(c.endpoint, abi.REPLY_VALUE)
		if h <= 0 { rt.exit(1) }
		events, rc := rt.wait_events([]int{h}, 2000)
		if rc != 0 || !rt.is_ready(&events, h) { rt.exit(1) }
		result, err := rt.collect(h)
		if err != 0 || result.kind != .Replied { rt.exit(1) }
		return r, hw.Disposition(result.value)
	}

	check_probe_service :: proc "contextless" (c: ^Probe_Coordinator, s: ^Probe_Service, want: hw.Disposition) {
		r, answer := ask_probe_coordinator(c, s)
		if answer != want || !hw.finish_review(&c.state, &s.watch, r, observe_grant(s), answer) ||
		   hw.finish_review(&c.state, &s.watch, r, observe_grant(s), answer) { rt.exit(1) }
	}

	await_probe_level :: proc "contextless" (child: int, op: u64) {
		h := rt.invoke(abi.SYS_CONTROL_ENDPOINT, child, int(op))
		if h <= 0 { rt.exit(1) }
		events, rc := rt.wait_events([]int{h}, 5000)
		if rc != 0 || !rt.is_ready(&events, h) { rt.exit(1) }
		rt.close(h)
	}

	exercise_supervision :: proc "contextless" () -> ! {
		// Reserve replacement capacity before admitting the optional driver.
		if reserve_role("hwcoord", .App, DESKTOP_KEY) != 0 { rt.exit(1) }
		keys := Probe_Service{slot=abi.KEYBOARD_SLOT, control=grid.keyboard}
		ptr := Probe_Service{slot=abi.POINTER_SLOT}
		keys.watch.binding = {1,1,1,abi.pci_observation(rt.startup(), keys.slot).lifetime}
		ptr.watch.binding = {1,1,2,abi.pci_observation(rt.startup(), ptr.slot).lifetime}
		launch: abi.Payload
		n, _ := protocol.encode_launch(launch[:], "pointer", nil)
		ptr.control = spawn({key="pointer", label="pointer"}, launch[:n], .Pointer, 0, access=&ptr.access)
		if ptr.control <= 0 { rt.exit(1) }
		await_probe_level(ptr.control, protocol.POINTER_READ)
		c: Probe_Coordinator
		start_probe_coordinator(&c)
		check_probe_service(&c, &keys, .Keep)
		old, answer := ask_probe_coordinator(&c, &ptr)
		if answer != .Keep { rt.exit(1) }
		lose_probe_coordinator(&c)

		// The host must receive real motion and a key pair from the original
		// drivers before a replacement coordinator is allowed to start.
		observer := launch_role("grid", "input", .Input_Probe, INPUT_KEY, ptr.control)
		if observer <= 0 { rt.exit(1) }
		await_probe_level(observer, hw.PROBE_PROGRESS)
		start_probe_coordinator(&c)
		if hw.finish_review(&c.state, &ptr.watch, old, observe_grant(&ptr), answer) { rt.exit(1) }
		check_probe_service(&c, &keys, .Keep)
		check_probe_service(&c, &ptr, .Keep)
		lose_probe_coordinator(&c)

		// Lose a driver while the coordinator is down. Retain its exit and
		// verify quarantine independently before acknowledging the report.
		ptr.completion = stop_probe_task(ptr.control, ptr.access)
		ptr.control, ptr.access = 0, 0
		if !hw.retain_exit(&ptr.watch, ptr.watch.binding, ptr.completion.kind) { rt.exit(1) }
		start_probe_coordinator(&c)
		check_probe_service(&c, &ptr, .Offline)
		check_probe_service(&c, &keys, .Keep)
		if !ptr.watch.acknowledged || rt.set_ready(hw.PROBE_RECOVERED, true) != 0 { rt.exit(1) }
		rt.wait(rt.invoke(abi.SYS_MAKE_WAIT, observer))
		rt.exit(1)
	}
}
