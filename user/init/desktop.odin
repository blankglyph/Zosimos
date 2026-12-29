package init

import "os:abi"
import "os:catalog"
import "os:image"
import rt "os:native"
import "os:protocol"

// Keep session and input controls as exit watches so init can derive
// fresh routes when any one of the other processes is replaced.
grid: struct {
	display, keyboard, input, scene, pointer: int,
	sessions: [protocol.GRID_WINDOWS]int,
}
ROUTING_TEST :: #config(INPUT_ROUTING_TEST, false)

prompt_pending: bool

finish_startup :: proc "contextless" (stage: abi.Boot_Stage) {
	when abi.GPU_GRID {
		if !prompt_pending { return }
		if rt.invoke(abi.BOOT_STATUS, abi.FACTORY, int(stage)) != 0 { rt.exit(1) }
		prompt_pending = false
	}
}

// Only the scene can send this on its revocable prompt grant. Check for
// exits again after receiving the report, including the selected shell.
accept_prompt :: proc "contextless" (m: ^abi.Message, offers, desktop: int) -> int {
	if offers != 0 || m.length != 2 || m.bytes[0] != protocol.FOCUS_VERSION ||
	   m.bytes[1] == 0 || m.bytes[1] > len(grid.sessions) { return abi.INVALID }
	if !prompt_pending { return abi.DENIED }
	i := int(m.bytes[1])-1
	events, rc := rt.wait_events([]int{display_watch, grid.keyboard, scene_service.wait,
	                                  input_service.wait, desktop, grid.sessions[i], shells[i].wait}, 0)
	if rc != 0 || events.result.ready != 0 || events.result.closed != 0 || stopped != .None ||
	   !driver_active(grid.display, abi.GPU_SLOT) || !driver_active(grid.keyboard, abi.KEYBOARD_SLOT) {
		return abi.CLOSED
	}
	finish_startup(.Interactive)
	return 0
}

// Admit a fixed role with the same image and budget its launch will use.
// ABORT releases construction but preserves the budget.
reserve_role :: proc "contextless" (key: string, role: Role, reserve: int) -> int {
	elf: abi.Image
	if rc := find_image(key, &elf); rc != 0 { return rc }
	return hold(create(&elf, role, role_pages(role, reserve), reserve))
}

hold :: proc "contextless" (child: int) -> int {
	if child <= 0 { return child }
	return rt.invoke(abi.SYS_ABORT, child)
}

// Paired terminal code resides with the view. Each instance is still a
// separate protected process with just its own entry point's grants.
SESSION_IMAGE :: "grid-view" when abi.OFFLINE_KIT else "grid"

// The desktop launches these roles later through its private method. Admit
// them before serving ordinary requests, including the second view while
// only one is visible.
reserve_windows :: proc "contextless" () -> int {
	if rc := reserve_role("grid", .Scene, SCENE_KEY); rc != 0 { return rc }
	when !ROUTING_TEST {
		for i in 0..<len(grid.sessions) {
			if rc := reserve_role("grid-view", .App, VIEW_KEY+i); rc != 0 { return rc }
			if rc := hold(rt.invoke(abi.SYS_CREATE_RESERVED, abi.FACTORY, COMMAND_KEY+i, COMMAND_FRAMES)); rc != 0 { return rc }
		}
	}
	return 0
}

when abi.GPU_GRID {
	// Hold every launch the first prompt needs before the display commits
	// its hardware. The kernel then checks device pages against what is
	// left, so a refusal leaves every device untouched. Launches spend
	// these same holds and cannot run out of frames after admission.
	reserve_desktop :: proc "contextless" () -> int {
		roles := []struct { image: string, role: Role, key: int }{
			{"keyboard", .Keyboard, KEYBOARD_KEY},
			{"grid", .Input, INPUT_KEY},
			{"grid", .Desktop, DESKTOP_KEY},
			{SESSION_IMAGE, .Terminal, SESSION_KEY},
			{SESSION_IMAGE, .Terminal, SESSION_KEY+1},
			{"shell", .Shell, SHELL_KEY},
			{"shell", .Shell, SHELL_KEY+1},
		}
		#assert(protocol.GRID_WINDOWS == 2)
		when abi.OFFLINE_KIT {
			// A late rematch can choose either approved build. Hold the larger.
			if role_frames("keyboard32", .Keyboard) > role_frames("keyboard", .Keyboard) { roles[0].image = "keyboard32" }
			if rc := reserve_storage(); rc != 0 { return rc }
		}
		for r in roles {
			if rc := reserve_role(r.image, r.role, r.key); !reserved(rc) { return rc }
		}
		rc := reserve_windows()
		return 0 if reserved(rc) else rc
	}

	// A missing image keeps its own diagnosis where it is first used. A
	// damaged one stops init before any device is attached.
	reserved :: proc "contextless" (rc: int) -> bool {
		if rc != 0 && rc != abi.NO_SPACE && rc != abi.NOT_FOUND { rt.exit(1) }
		return rc != abi.NO_SPACE
	}

	// Storage spends or releases its own holds as it starts.
	release_desktop :: proc "contextless" () {
		for key in ([]int{DISPLAY_KEY, KEYBOARD_KEY, INPUT_KEY, SCENE_KEY, DESKTOP_KEY}) { retire(key) }
		for i in 0..<protocol.GRID_WINDOWS {
			for key in ([]int{SHELL_KEY, VIEW_KEY, COMMAND_KEY, SESSION_KEY}) { retire(key+i) }
		}
	}
}

when abi.OFFLINE_KIT {
	start_pointing :: proc "contextless" () {
		if abi.pci_observation(rt.startup(), abi.POINTER_SLOT).lifetime == 0 { return }
		// The input service receives the driver's first validated mode
		// asynchronously. An optional device cannot hold up first focus.
		owner := launch_role("pointer", "pointer", .Pointer)
		if owner > 0 { grid.pointer = owner }
	}
}

start_grid :: proc "contextless" (index: catalog.Index, display: int) -> ! {
	// The graphical path is committed. Retire the serial delegation
	// and diagnostic counter before admitting the two command roles.
	if rt.close(abi.PORT) != 0 || rt.close(abi.FRAME_STATS) != 0 { rt.exit(1) }
	grid.display = display
	when abi.GPU_GRID { display_watch = display }
	grid.input = launch_role("grid", "input", .Input, INPUT_KEY)
	if grid.input <= 0 { rt.exit(1) }
	monitor(&input_service, grid.input)
	when !abi.GPU_GRID { if reserve_windows() != 0 { rt.exit(1) } }
	for &session, i in grid.sessions {
		label := "terminal"
		when ROUTING_TEST { label = "left" if i == 0 else "right" }
		session = launch_role(SESSION_IMAGE, label, .Terminal, SESSION_KEY+i, i)
		if session <= 0 { rt.exit(1) }
	}
	when #config(INPUT_STATUS_TEST, false) {
		probe := launch_role("grid", "reconnect", .Input_Probe)
		if probe <= 0 { rt.exit(1) }
		rt.close(probe)
	}
	when abi.OFFLINE_KIT { reserve_composition() }
	when ROUTING_TEST { supervise(index, nil) }
	else { supervise(index, grid.sessions[:]) }
}

// A readiness reply or a surviving task alone cannot establish that
// the original grant is active. Match the control and observed function.
driver_active :: proc "contextless" (control, slot: int) -> bool {
	id := abi.pci_observation(rt.startup(), slot).lifetime
	return control > 0 && id != 0 &&
		   rt.invoke(abi.PCI_GRANT_STATE, control, slot, int(id)) == int(abi.PCI_Grant_State.Active)
}

// No other client has been admitted yet. Termination retires the exact
// task synchronously. A concurrent exit closes the right but leaves its
// completion on Control. Neither outcome permits DMA reuse this boot.
stop_unadmitted :: proc "contextless" (owner, stop: int) -> abi.Completion {
	rc := rt.invoke(abi.SYS_TERMINATE, stop)
	if rc != 0 && rc != abi.CLOSED { rt.exit(1) }
	rt.close(stop)
	wait := rt.invoke(abi.SYS_MAKE_WAIT, owner)
	if wait <= 0 { rt.exit(1) }
	result, status := rt.wait(wait)
	if status != 0 || result.kind == .None || rc == 0 && result.kind != .Terminated { rt.exit(1) }
	return result
}

start_keyboard :: proc "contextless" (index: catalog.Index, pending_stop: ^int = nil) -> int {
	stop: int
	reserve := 0
	when abi.OFFLINE_KIT {
		if has_standby(abi.SPARE_KEYBOARD) { reserve = KEYBOARD_KEY }
	}
	if reserve == 0 { retire(KEYBOARD_KEY) }
	owner := launch_role("keyboard", "keyboard", .Keyboard, reserve, access=&stop if abi.GPU_GRID else nil)
	if owner <= 0 { return owner }
	check := rt.invoke(abi.SYS_CONTROL_ENDPOINT, owner, protocol.KEY_READY)
	if check > 0 {
		defer rt.close(check)
		if probe(index, check, protocol.KEY_READY) && rt.message().length == 0 {
			when abi.GPU_GRID {
				// Paired admission checks both grants together. Keep the
				// right to stop this driver until that decision is final.
				if pending_stop != nil { pending_stop^ = stop; return owner }
			}
			if driver_active(owner, abi.KEYBOARD_SLOT) {
				when abi.GPU_GRID { rt.close(stop) }
				return owner
			}
		}
	}
	when abi.GPU_GRID { stop_unadmitted(owner, stop) }
	else { rt.close(owner) }
	return 0
}

supports_grid :: proc "contextless" (index: catalog.Index, display: int, expired: ^bool = nil) -> (available, responsive: bool) {
	for key in ([2]string{"grid", "grid-view"}) {
		if _, n := image.find(abi.BUNDLE, rt.startup().bundle_size, transmute([]u8)key); n == 0 { return false, true }
	}
	screen := rt.invoke(abi.SYS_CONTROL_ENDPOINT, display, protocol.PRESENT)
	if screen <= 0 { return false, false }
	defer rt.close(screen)
	size: protocol.Extent
	if !probe(index, screen, protocol.PRESENT, expired) || rt.message().length != size_of(size) { return false, false }
	copy((cast(^[size_of(size)]u8)&size)[:], rt.message().bytes[:size_of(size)])
	return size[0] >= protocol.WINDOW_WIDTH && size[1] >= protocol.WINDOW_HEIGHT, true
}

Grid_Grant :: struct { label: string, owner: int, op: u64 }

configure_grid :: proc "contextless" (start: ^abi.Startup, child: int, role: Role, input_slot: int) -> int {
	if role == .Input {
		if input_service.instance != 0 {
			for session, i in grid.sessions {
				if session <= 0 { continue }
				name := "bind" if i == 0 else "bind2"
				rc := grant_grid(start, child, []Grid_Grant{{name, session, protocol.SESSION_INPUT}})
				if rc != 0 && rc != abi.INVALID { return rc }
			}
		}
		rc := grant_grid(start, child, []Grid_Grant{
			{protocol.KEYBOARD, grid.keyboard, protocol.KEY_EVENT},
			{"reset", grid.keyboard, protocol.KEY_RESET},
		})
		if rc != 0 { return rc }
		if grid.pointer > 0 {
			// A concurrent loss can only remove optional input. The
			// essential grants above remain available on this child.
			_ = grant_grid(start, child, []Grid_Grant{{protocol.POINTER, grid.pointer, protocol.POINTER_READ}})
		}
		when abi.OFFLINE_KIT {
			if rc = add_notice(start,child,abi.HOST_READER); rc != 0 { return rc }
			if !spare_point.spent && has_standby(abi.SPARE_POINTER) {
				rc = grant_grid(start,child,[]Grid_Grant{{"spare",abi.SELF,protocol.POINT_SPARE}})
				// Revoking the old reader also cleared the ready bit. A
				// current match can invite the new reader, never confirm it.
				if rc == 0 && coord.online && spare_point.choice.session != 0 &&
				   spare_point.choice.session == coord.session && retired_input(abi.SPARE_POINTER) {
					_ = rt.set_ready(protocol.POINT_SPARE,true)
				}
			}
		}
		return 0
	} else if role == .Terminal || role == .Input_Probe {
		if role == .Input_Probe {
			when #config(INPUT_STATUS_TEST, false) {
				bind := []Grid_Grant{{"bind", grid.sessions[0], protocol.SESSION_INPUT}}
				if rc := grant_grid(start, child, bind); rc != 0 { return rc }
			} else { return abi.DENIED }
		}
		when !ROUTING_TEST {
			if role == .Terminal {
				log := []Grid_Grant{{"diagnostics", abi.SELF, protocol.session_log(input_slot)},
				                    {"cancel", abi.SELF, protocol.CANCEL_FIRST + u64(input_slot)}}
				if rc := grant_grid(start, child, log); rc != 0 { return rc }
			}
		}
		return rt.issue_input(grid.input, input_slot, child, start)
	} else {
		when abi.OFFLINE_KIT {
			if rc := grant_grid(start,child,[]Grid_Grant{{"windows",abi.SELF,protocol.WINDOW_FACTORY}}); rc != 0 { return rc }
			if client_grid {
				slot := protocol.add_grant(start,"choose-file")
				if slot < 0 { return slot }
				if rc := rt.grant_endpoint(child,slot,abi.SELF,protocol.WINDOW_PICK,true); rc != 0 { return rc }
			}
		}
		if restoring {
			if rc := grant_grid(start, child, []Grid_Grant{{"restored", abi.SELF, protocol.GRID_READY}}); rc != 0 { return rc }
		}
		if grid.input > 0 {
			if rc := grant_grid(start, child, []Grid_Grant{{"actions", grid.input, protocol.INPUT_ACTION}}); rc != 0 { return rc }
		}
		if rc := grant_grid(start, child, []Grid_Grant{
			{protocol.DISPLAY, grid.display, protocol.PRESENT},
			{protocol.LAUNCHER, abi.SELF, protocol.WINDOW_LAUNCH},
			{"replace_scene", abi.SELF, protocol.REPLACE_SCENE},
			{"scene_exit", abi.SELF, protocol.SCENE_EXIT},
		}); rc != 0 { return rc }
		when ROUTING_TEST {
			return grant_grid(start, child, []Grid_Grant{
				{"left", grid.sessions[0], protocol.SESSION_CONTROL},
				{"right", grid.sessions[1], protocol.SESSION_CONTROL},
			})
		}
		if grid.scene > 0 {
			root := protocol.add_grant(start, "surviving_scene")
			if root < 0 { return root }
			if rc := rt.grant_copy(child, root, grid.scene); rc != 0 { return rc }
		}
		for session, i in grid.sessions {
			if session <= 0 { continue }
			rc := grant_grid(start, child, []Grid_Grant{
				{"session" if i == 0 else "session2", session, protocol.SESSION_CONTROL},
				{"snapshot" if i == 0 else "snapshot2", session, protocol.SCREEN_READ},
			})
			if rc != 0 && rc != abi.INVALID { return rc }
		}
		return grant_grid(start, child, []Grid_Grant{
			{"renew", abi.SELF, protocol.SESSION_RENEW},
			{"retry_shell", abi.SELF, protocol.SHELL_RECOVERY},
			{"replace_input", abi.SELF, protocol.REPLACE_INPUT},
			{"input_exit", abi.SELF, protocol.INPUT_EXIT},
		})
	}
}

grant_grid :: proc "contextless" (start: ^abi.Startup, child: int, grants: []Grid_Grant) -> int {
	for g in grants {
		slot := protocol.add_grant(start, g.label)
		if slot < 0 { return slot }
		handle := g.op == protocol.MENU_SHUTDOWN || g.op == protocol.SHUTDOWN_STEP ||
		          g.op == protocol.POWER_METHOD || protocol.is_command_launch(g.op) || g.op == protocol.WINDOW_LAUNCH || g.op == protocol.SESSION_RENEW || g.op == protocol.REPLACE_INPUT ||
		          g.op == protocol.REPLACE_SCENE || g.op == protocol.SCENE_FOCUS || g.op == protocol.POINT_SPARE || g.op == protocol.RENDER_ROLE
		rc := rt.grant_endpoint(child, slot, g.owner, g.op, handle)
		if rc != 0 { start.grants[slot] = {}; return rc }
	}
	return 0
}

window_role :: proc "contextless" (selector: string) -> (catalog.Entry, bool) {
	switch selector {
	case "reader", "reader2": return {key="grid-view", label=selector}, true
	}
	return {}, false
}
