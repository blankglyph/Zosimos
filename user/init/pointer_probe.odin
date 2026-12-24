package init

import "os:abi"
import hw "os:drivers"
import "os:image"
import rt "os:native"
import "os:protocol"

when #config(POINTER_TEST, false) {
	// The observer, never a driver, receives COM1 and the two read grants.
	configure_pointer_probe :: proc "contextless" (start: ^abi.Startup, child, pointer: int) -> int {
		// Even a live device control must not create a storage exchange alias.
		if attach_device(child, abi.KEYBOARD_SLOT, grid.keyboard) != abi.DENIED { rt.exit(1) }
		if pointer > 0 && attach_device(child, abi.POINTER_SLOT, pointer) != abi.DENIED { rt.exit(1) }
		slot := protocol.add_grant(start, protocol.SERIAL)
		if rc := rt.invoke(abi.SYS_GRANT, child, slot, abi.PORT, 0); rc != 0 { return rc }
		keys := []Grid_Grant{
			{protocol.KEYBOARD, grid.keyboard, protocol.KEY_EVENT},
			{"key-held", grid.keyboard, protocol.PROBE_READ_HELD},
		}
		if rc := grant_grid(start, child, keys); rc != 0 { return rc }
		if grid.display > 0 {
			screen := []Grid_Grant{{protocol.DISPLAY, grid.display, protocol.PRESENT}}
			if rc := grant_grid(start, child, screen); rc != 0 { return rc }
		}
		when #config(SUPERVISION_TEST, false) {
			if rc := grant_grid(start, child, []Grid_Grant{{"recovered", abi.SELF, hw.PROBE_RECOVERED}}); rc != 0 { return rc }
		}
		if pointer <= 0 { return 0 }
		rc := grant_grid(start, child, []Grid_Grant{
			{protocol.POINTER, pointer, protocol.POINTER_READ},
			{"late", pointer, protocol.POINTER_LATE},
			{"ptr-held", pointer, protocol.PROBE_READ_HELD},
		})
		// An optional driver may exit during its capability check.
		// A grant already issued then reports closure to the observer.
		if rc == abi.INVALID { return 0 }
		return rc
	}

	exercise_pointer :: proc "contextless" () -> ! {
		if _, n := image.find(abi.BUNDLE, rt.startup().bundle_size, transmute([]u8)string("display")); n > 0 {
			grid.display = boot_service(.Display, 0)
			if grid.display <= 0 { rt.exit(1) }
		}
		grid.keyboard = start_keyboard({})
		if grid.keyboard <= 0 { rt.exit(1) }
		// Reserve the observer before admitting the optional device.
		if reserve_role("grid", .Input_Probe, INPUT_KEY) != 0 { rt.exit(1) }
		when #config(SUPERVISION_TEST, false) { exercise_supervision() }
		when #config(POINTER_PRESSURE_TEST, false) {
			// Occupy all ordinary factory capacity. The observer still
			// owns its reserved task slot, handle and image frames.
			for {
				h := rt.invoke(abi.SYS_CREATE, abi.FACTORY)
				if h == abi.NO_SPACE { break }
				if h <= 0 { rt.exit(1) }
			}
		}
		pointer := 0
		when #config(PCI_CLAIM_TEST, false) {
			exercise_claim()
		} else when #config(PCI_MATCH_TEST, false) {
			if selected := selected_pointer(); selected != 0 { pointer = validated_pointer(selected) }
		} else {
			pointer = launch_role("pointer", "pointer", .Pointer)
		}
		when #config(POINTER_PRESSURE_TEST, false) {
			if pointer != abi.NO_SPACE { rt.exit(1) }
		}
		// A failed optional launch leaves the reserved keyboard path intact.
		observer := launch_role("grid", "input", .Input_Probe, INPUT_KEY, pointer)
		if observer > 0 { rt.wait(rt.invoke(abi.SYS_MAKE_WAIT, observer)) }
		rt.exit(1)
	}
}

when #config(PCI_CLAIM_TEST, false) {
	// Leave the keyboard running under the same owner throughout. Abort a
	// building DMA driver and compare the pixel-only display's retirement.
	exercise_claim :: proc "contextless" () {
		a := rt.invoke(abi.SYS_CREATE, abi.FACTORY)
		b := rt.invoke(abi.SYS_CREATE, abi.FACTORY)
		id := int(abi.pci_observation(rt.startup(), abi.POINTER_SLOT).lifetime)
		if a <= 0 || b <= 0 ||
		   rt.invoke(abi.SYS_DEVICE_IRQ) != abi.NOT_FOUND ||
		   attach_device(a, abi.KEYBOARD_SLOT) != abi.BUSY ||
		   attach_device(a, abi.POINTER_SLOT) != 0 ||
		   rt.invoke(abi.PCI_GRANT_STATE, a, abi.POINTER_SLOT, id) != int(abi.PCI_Grant_State.Prepared) ||
		   rt.invoke(abi.PCI_GRANT_STATE, b, abi.POINTER_SLOT, id) != abi.DENIED ||
		   attach_device(a, abi.BOOT_DISPLAY_SLOT) != abi.DENIED ||
		   attach_device(b, abi.POINTER_SLOT) != abi.BUSY ||
		   rt.invoke(abi.SYS_ABORT, a) != 0 ||
		   rt.invoke(abi.PCI_GRANT_STATE, 0, abi.POINTER_SLOT, id) != int(abi.PCI_Grant_State.Quarantined) ||
		   attach_device(b, abi.POINTER_SLOT) != abi.BUSY ||
		   attach_device(b, abi.BOOT_DISPLAY_SLOT) != 0 ||
		   rt.invoke(abi.SYS_ABORT, b) != 0 { rt.exit(1) }
		replacement := rt.invoke(abi.SYS_CREATE, abi.FACTORY)
		if replacement <= 0 || attach_device(replacement, abi.BOOT_DISPLAY_SLOT) != 0 ||
		   rt.invoke(abi.SYS_ABORT, replacement) != 0 { rt.exit(1) }
	}
}

when #config(PCI_MATCH_TEST, false) {
	// Test-only boot deadlines. The normal init loop never waits for a match.
	sample_ready :: proc "contextless" (handle: int) -> bool {
		if handle <= 0 { return false }
		events, rc := rt.wait_events([]int{handle}, 100)
		return rc == 0 && !events.expired && rt.is_ready(&events, handle)
	}

	// The isolated matcher gets only an observation. Only a timely,
	// successful result can request the usual fixed pointer launch.
	selected_pointer :: proc "contextless" () -> abi.PCI_Lifetime {
		observation := abi.pci_observation(rt.startup(), abi.POINTER_SLOT)
		if observation.lifetime == 0 { return 0 }
		sample := abi.PCI_Sample{abi.PCI_VIEW_VERSION, observation}
		data := (cast(^[size_of(sample)]u8)&sample)[:]
		access: int
		child := spawn({key="matcher", label="matcher"}, data, .App, 0, access=&access)
		if child <= 0 { return 0 }
		defer rt.close(access)
		wait := rt.invoke(abi.SYS_MAKE_WAIT, child)
		if wait <= 0 {
			rt.invoke(abi.SYS_TERMINATE, access)
			rt.close(child)
			return 0
		}
		if !sample_ready(wait) {
			rt.invoke(abi.SYS_TERMINATE, access)
			rt.close(wait)
			return 0
		}
		result, status := rt.wait(wait)
		// This child and its one-use completion bind one request and
		// one approved build. The exact lifetime must also come back.
		if status != 0 || result.kind != .Exited || result.exit_code != int(observation.lifetime) { return 0 }
		return observation.lifetime
	}

	// The first read becomes ready only after the driver has validated
	// and enabled its event mode. Observe it without consuming the report.
	validated_pointer :: proc "contextless" (selected: abi.PCI_Lifetime) -> int {
		access: int
		launch: abi.Payload
		n, _ := protocol.encode_launch(launch[:], "pointer", nil)
		child := spawn({key="pointer", label="pointer"}, launch[:n], .Pointer, int(selected), access=&access)
		if child <= 0 { return 0 }
		defer rt.close(access)
		ready := rt.invoke(abi.SYS_CONTROL_ENDPOINT, child, protocol.POINTER_READ)
		ok := sample_ready(ready)
		if ready > 0 { rt.close(ready) }
		if ok { return child }
		// A grant was made. Never try a second driver on this device.
		rt.invoke(abi.SYS_TERMINATE, access)
		rt.close(child)
		return 0
	}
}
