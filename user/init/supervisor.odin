package init

import "os:abi"
import "os:catalog"
import "os:protocol"
import rt "os:native"

SHELL_RESTARTS :: #config(SHELL_RESTARTS, 3)

// Only the diagnostic framebuffer is safe to reattach after task teardown.
// Give each replacement a private route to the still-running console.
display_watch, display_restarts: int

monitor_display :: proc "contextless" (child: int) {
	display_watch = rt.invoke(abi.SYS_MAKE_WAIT, child)
	if display_watch < 0 { rt.close(child) }
}

recover_display :: proc "contextless" (console: int) {
	_, rc := rt.wait(display_watch)
	display_watch = 0
	if rc != 0 || display_restarts >= 3 { retire(DISPLAY_KEY); return }
	display_restarts += 1
	child := boot_service(.Display, console)
	if child > 0 { monitor_display(child) } else { retire(DISPLAY_KEY) }
}

// Each role keeps its own wait, attempts and idle deadline. Never enter a
// nested retry loop that excludes unrelated deaths from the next wait.
RETRY_IDLE_NS :: 100_000_000
DESKTOP_RESTARTS :: 3

Retry :: struct {
	wait, attempts, receives, due: int,
	manual: bool,
}

defer_retry :: proc "contextless" (r: ^Retry, now: int) {
	r.receives = 0
	r.due = now+RETRY_IDLE_NS
}

retry_ready :: proc "contextless" (r: Retry, now: int) -> bool {
	return r.wait == 0 && (r.attempts == 0 || r.due > 0 && now >= r.due)
}

after_receive :: proc "contextless" (r: ^Retry, now: int) {
	if r.due == 0 || now >= r.due { return }
	r.receives += 1
	r.due = now if r.receives >= 8 else now+RETRY_IDLE_NS
}

// A root outside each shell survives a fault even when the shell was
// waiting for a command with delegated writers. Keep it across retries.
shell_outputs: [protocol.GRID_WINDOWS]int
shells: [protocol.GRID_WINDOWS]Retry

withdraw_shell_output :: proc "contextless" (slot: int) {
	stop_command(&commands[slot])
	rc := rt.revoke_descendants(shell_outputs[slot])
	if rc != 0 && rc != abi.CLOSED { rt.exit(1) }
}

retry_shell :: proc "contextless" (r: ^Retry, slot: int) {
	if r.attempts <= SHELL_RESTARTS {
		defer_retry(r, rt.monotonic_ns())
		return
	}
	// Only a collected exit or an aborted construction reaches here.
	// Keep the grid's protected launch capacity and its private output
	// root. The last diagnostic must be consumed before authorizing more.
	if grid.sessions[slot] > 0 && r.attempts < max(int) {
		r.manual = true
		report(slot, "init: automatic restarts stopped\r\n")
		return
	}
	retire(SHELL_KEY+slot)
	rt.close(shell_outputs[slot])
	report(slot, "init: shell restarts disabled\r\n")
}

when #config(SHELL_STRESS, false) { baseline_frames: int }

start_shell :: proc "contextless" (r: ^Retry, slot, session: int) {
	r.attempts += 1
	r.due = 0
	when #config(SHELL_STRESS, false) {
		baseline_frames = rt.invoke(abi.SYS_STATS, abi.FRAME_STATS)
	}
	child := boot_service(.Shell, session, slot)
	if child < 0 {
		withdraw_shell_output(slot)
		report(slot, "init: shell start failed\r\n")
		retry_shell(r, slot)
		return
	}
	watch := rt.invoke(abi.SYS_MAKE_WAIT, child)
	if watch <= 0 {
		// It may already be running. Keep the reservation and never
		// start a second reader on this terminal.
		rt.close(child)
		withdraw_shell_output(slot)
		rt.close(shell_outputs[slot])
		report(slot, "init: shell supervision unavailable\r\n")
		report(slot, "init: shell restarts disabled\r\n")
		return
	}
	r.wait = watch
}

collect_shell :: proc "contextless" (r: ^Retry, slot: int) {
	result, rc := rt.wait(r.wait)
	if rc != 0 || result.kind == .None { rt.exit(1) }
	withdraw_shell_output(slot)
	when #config(SHELL_STRESS, false) {
		if baseline_frames <= 0 || rt.invoke(abi.SYS_STATS, abi.FRAME_STATS) != baseline_frames ||
		   rt.wait_any([]int{r.wait}, 0) != abi.DENIED { rt.exit(1) }
	}
	when #config(LIMIT_TEST, false) {
		if slot == 1 && stopped != .None && phase == .Idle {
			if result.kind != .Exited || result.exit_code != 0 { rt.exit(1) }
			publish_stop()
		}
	}
	r.wait = 0
	if result.kind == .Faulted {
		report(slot, "init: shell faulted\r\n")
	} else if result.exit_code != 0 {
		report(slot, "init: shell exited with error\r\n")
	} else {
		report(slot, "init: shell exited\r\n")
	}
	retry_shell(r, slot)
}

retry_desktop :: proc "contextless" (r: ^Retry) {
	if stopped != .None { return }
	if !restoring && r.attempts <= DESKTOP_RESTARTS {
		defer_retry(r, rt.monotonic_ns())
		return
	}
	stop_grid(.Desktop)
}

when #config(DESKTOP_TEST, false) { collected_while_away: bool }

start_desktop :: proc "contextless" (r: ^Retry) {
	when #config(DESKTOP_TEST, false) {
		// The probe must finish its ordinary launch and be collected
		// before this first retry. Never delay the retry to make it pass.
		if r.attempts == 1 && !collected_while_away { rt.exit(1) }
		if rt.set_ready(protocol.TEST_DESKTOP_LOSS, false) != 0 { rt.exit(1) }
	}
	if !restoring { r.attempts += 1 }
	r.due = 0
	label := "desktop" if r.attempts == 1 && !restoring else "desktop-restart"
	child := launch_role("grid", label, .Desktop, DESKTOP_KEY)
	if child <= 0 { retry_desktop(r); return }
	r.wait = rt.invoke(abi.SYS_MAKE_WAIT, child)
	if r.wait <= 0 { rt.close(child); r.wait = 0 }
}

supervise :: proc "contextless" (index: catalog.Index, sessions: []int) -> ! {
	for session, i in sessions {
		shell_outputs[i] = rt.invoke(abi.SYS_CONTROL_ENDPOINT, session, protocol.WRITE)
		if shell_outputs[i] <= 0 { rt.exit(1) }
	}
	desktop: Retry
	for {
		now := rt.monotonic_ns()
		when abi.OFFLINE_KIT {
			if stopped == .None && !restoring { begin_match(abi.SPARE_POINTER) }
		}
		if stopped != .None {
			desktop.due = 0
			drive_stop(&desktop)
			if phase == .Disable && notice_request == 0 { continue }
		}
		if grid.display > 0 && stopped == .None && retry_ready(desktop, now) {
			start_desktop(&desktop)
			if stopped != .None { continue }
		}
		for session, i in sessions {
			if session > 0 && shell_outputs[i] > 0 && retry_ready(shells[i], now) { start_shell(&shells[i], i, session) }
		}
		watches: [12+len(shells)+len(grid.sessions)+len(providers)]int
		watches[0] = abi.SELF
		n := 1
		due := desktop.due
		if notice_due > 0 && (due == 0 || notice_due < due) { due = notice_due }
		when abi.OFFLINE_KIT {
			if render_wait > 0 { watches[n] = render_wait; n += 1 }
			if installed_window.wait > 0 { watches[n] = installed_window.wait; n += 1 }
			if matching.request > 0 {
				watches[n] = matching.request; n += 1
				if due == 0 || matching.due < due { due = matching.due }
			}
			if coord_control > 0 { watches[n] = coord_control; n += 1 }
			if grid.pointer > 0 { watches[n] = grid.pointer; n += 1 }
		}
		for r in shells {
			if r.wait > 0 { watches[n] = r.wait; n += 1 }
			if r.due > 0 && (due == 0 || r.due < due) { due = r.due }
		}
		for h in ([5]int{input_service.wait, scene_service.wait, desktop.wait, display_watch, notice_request}) {
			if h > 0 { watches[n] = h; n += 1 }
		}
		if (prompt_pending || abi.OFFLINE_KIT) && grid.keyboard > 0 { watches[n] = grid.keyboard; n += 1 }
		when !ROUTING_TEST {
			for session in grid.sessions { if session > 0 { watches[n] = session; n += 1 } }
		}
		for p in providers { if p.control > 0 { watches[n] = p.control; n += 1 } }
		// If a loader fails, the shell drops its ticket without a launch.
		// Release the unfinished address space even on an idle desktop.
		roots: [len(commands)]int
		k := 0
		for &command in commands {
			if command.loading != nil { roots[k] = command.root; k += 1 }
		}
		events: rt.Events
		rc: int
		if due != 0 { events, rc = rt.wait_until(watches[:n], due, roots[:k]) }
		else { events, rc = rt.wait_events(watches[:n], released=roots[:k]) }
		if rc != 0 { rt.exit(1) }
		when abi.OFFLINE_KIT {
			if rt.is_ready(&events,render_wait) { collect_renderer() }
			if rt.is_ready(&events,installed_window.wait) { collect_window() }
		}
		for &command in commands {
			if command.loading != nil && rt.is_ready(&events, command.root) { refresh_command(&command) }
		}
		if rt.is_ready(&events, notice_request) || notice_due > 0 && rt.monotonic_ns() >= notice_due {
			finish_notice(&desktop)
		}
		// Collect every ready instance before admitting another launch.
		if rt.is_ready(&events, display_watch) { finish_startup(.Display_Lost) }
		when abi.OFFLINE_KIT {
			if rt.is_ready(&events, grid.pointer) {
				// Authority already closed at exit. Collect only this
				// instance and never try to reuse its device.
				wait := rt.invoke(abi.SYS_MAKE_WAIT, grid.pointer)
				grid.pointer = 0
				result, status := rt.wait(wait)
				if status != 0 || result.kind == .None { rt.exit(1) }
				spare_point.pending = !spare_point.spent && retired_input(abi.SPARE_POINTER)
			}
		}
		if rt.is_ready(&events, grid.keyboard) {
			when abi.OFFLINE_KIT { keyboard_exited() }
			else { finish_startup(.Keyboard_Lost) }
		}
		mask := int(events.result.ready)
		for session, i in grid.sessions {
			if rt.is_ready(&events, session) { collect_session(i) }
		}
		collect(&input_service, mask, protocol.INPUT_EXIT)
		if rt.is_ready(&events, scene_service.wait) {
			when abi.OFFLINE_KIT { lose_client_scene() }
			when abi.OFFLINE_KIT { if rt.revoke(protocol.RENDER_ROLE) != 0 { rt.exit(1) } }
			if rt.revoke(protocol.SCENE_FOCUS) != 0 { rt.exit(1) }
			when abi.BULK { if rt.revoke(protocol.PROMPT_READY) != 0 { rt.exit(1) } }
			if grid.scene > 0 { rt.close(grid.scene); grid.scene = 0 }
		}
		collect(&scene_service, mask, protocol.SCENE_EXIT)
		if rt.is_ready(&events, desktop.wait) {
			when abi.OFFLINE_KIT { abandon_window_load() }
			result, status := rt.wait(desktop.wait)
			if status != 0 || result.kind == .None { rt.exit(1) }
			when #config(LIMIT_TEST, false) {
				if stopped == .None && !restoring && result.kind != .Faulted { rt.exit(1) }
			}
			when #config(MEMORY_TEST, false) {
				if result.kind != .Faulted { rt.exit(1) }
				switch desktop.attempts {
				case 1:
					if input_service.pending.instance != 2 || scene_service.pending.instance != 2 { rt.exit(1) }
				case 2:
					if input_service.instance != 3 || scene_service.instance != 4 ||
					   input_service.wait <= 0 || scene_service.wait <= 0 { rt.exit(1) }
				case: rt.exit(1)
				}
			}
			desktop.wait = 0
			// Invalidate even delegated copies from the previous supervisor.
			withdraw_desktop()
			when #config(DESKTOP_TEST, false) {
				if rt.set_ready(protocol.TEST_DESKTOP_LOSS, true) != 0 { rt.exit(1) }
			}
			retry_desktop(&desktop)
		}
		for &r, i in shells {
			if rt.is_ready(&events, r.wait) {
				collect_shell(&r, i)
				when #config(DESKTOP_TEST, false) {
					if i == 1 && desktop.due > 0 { collected_while_away = true }
				}
			}
		}
		when abi.OFFLINE_KIT {
			recover_hardware(&events)
			finish_match(&events)
		}
		recover_storage(&events)
		if rt.is_ready(&events, display_watch) {
			when abi.GPU_GRID {
				// The driver has exhausted its own recovery or died. Keep
				// its control for the failed display, park input and refuse
				// to reattach pinned DMA or offer a blind F12 retry.
				display_watch = 0
				stop_grid(.Scene)
			} else { recover_display(sessions[0]) }
		}
		if rt.is_ready(&events, abi.SELF) {
			serve_launch(index, desktop.wait)
			now = rt.monotonic_ns()
			for &r in shells { after_receive(&r, now) }
			after_receive(&desktop, now)
		}
	}
}
