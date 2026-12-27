package init

import "os:abi"
import "os:protocol"
import rt "os:native"

// One outstanding submission at a time. Idle is normal operation, Drain
// waits only for the existing monitors and Disabled has no retry path.
Stop_Phase :: enum { Idle, Park, Freeze, Detach, Drain, Offer, Retry, Confirm, Accept, Resume, Disable, Disabled }
local_retry: bool
stopped: protocol.Stopped
phase: Stop_Phase
restoring: bool
notice_endpoint, notice_request, notice_due: int
when abi.OFFLINE_KIT { key_check: int }

when #config(LIMIT_TEST, false) { witnessed_stop: bool }

stop_grid :: proc "contextless" (reason: protocol.Stopped) {
	finish_startup(.Keyboard_Lost if reason == .Keyboard else .Desktop_Stopped)
	if stopped != .None {
		if reason == .Keyboard {
			stopped = reason
			if notice_request == 0 && phase != .Disabled { phase = .Disable }
		}
		return
	}
	stopped, restoring = reason, false
	// Wake even an idle desktop. It can no longer dispatch an action,
	// launch a view or confirm that an earlier recovery is complete.
	withdraw_desktop()
	when #config(LIMIT_TEST, false) {
		if !witnessed_stop {
			witnessed_stop = true
			abort_first_scene = reason == .Input
			if rt.set_ready(protocol.TEST_DESKTOP_LOSS, true) != 0 { rt.exit(1) }
			return
		}
	}
	publish_stop()
}

publish_stop :: proc "contextless" () {
	when #config(LIMIT_TEST, false) { if stopped != .Keyboard { retain_old_routes() } }
	phase = .Disable if stopped == .Keyboard else .Freeze if stopped == .Standby else .Park
	when abi.OFFLINE_KIT {
		// The input service has already gone. Replace the focus cue
		// before checking a potentially stalled keyboard.
		if key_check != 0 && stopped == .Input {
			phase = .Freeze
			when abi.BULK {
				// The paired scene watches PRESENT even when idle. Freeze
				// revokes it. Keep the independent scene exit watch, but
				// reuse the old command slot for the warning and Park.
				if grid.scene > 0 { rt.close(grid.scene); grid.scene = 0 }
			}
		}
	}
}

withdraw_desktop :: proc "contextless" () {
	for method in ([6]u64{protocol.SESSION_RENEW, protocol.REPLACE_INPUT, protocol.REPLACE_SCENE, protocol.WINDOW_LAUNCH,
	                      protocol.SHELL_RECOVERY, protocol.GRID_READY}) {
		if rt.revoke(method) != 0 { rt.exit(1) }
	}
}

// Once a device has failed, never infer approval from a closed endpoint,
// rejected request, abandoned reply or an unpainted prompt.
stop_failed :: proc "contextless" () {
	when abi.OFFLINE_KIT { release_keyboard() }
	if phase == .Park || phase == .Retry || phase == .Accept {
		stopped, phase = .Keyboard, .Disable
	} else { phase = .Disabled }
}

drive_stop :: proc "contextless" (desktop: ^Retry) {
	if notice_request > 0 || phase == .Idle || phase == .Disabled { return }
	when abi.OFFLINE_KIT {
		// The display exchange may need both remaining ordinary handles.
		// Settle any outstanding pointer consultation before opening it.
		if matching.role == abi.SPARE_POINTER { finish_match(nil) }
	}
	if stopped == .Keyboard { phase = .Disable }
	if phase == .Detach {
		// PRESENT is already revoked. A busy scene sees closure on its
		// next tile. Nudge an idle one using its existing control grant.
		if grid.scene > 0 {
			rt.message()^ = {op=protocol.SESSION_CONTROL, length=1}
			rt.message().bytes[0] = 'q'
			request := rt.submit(grid.scene, abi.REPLY_HANDLE)
			if request > 0 { notice_request = request; return }
			if request != abi.CLOSED { phase = .Disabled; return }
		}
		phase = .Drain
	}
	if phase == .Drain {
		if desktop.wait > 0 || input_service.wait > 0 || scene_service.wait > 0 { return }
		when #config(LIMIT_TEST, false) { check_old_routes(false) }
		when abi.OFFLINE_KIT {
			if stopped == .Standby {
				// The freeze is visible and the old desktop has drained.
				// Reuse the notice slots for exactly one keyboard decision.
				begin_match(abi.SPARE_KEYBOARD)
				if matching.request > 0 { return }
				if !replace_keyboard() { stopped,phase = .Keyboard,.Disable; return }
			}
		}
		phase = .Park if stopped == .Standby else .Offer
	}
	action: protocol.Recovery_Action
	owner, method := grid.display, u64(protocol.DISPLAY_STOPPED)
	switch phase {
	case .Park: action = .Park
	case .Freeze: action = .Freeze
	case .Offer: action = .Offer_Local if local_retry else .Offer
	case .Retry: action = .Ask if local_retry else .Retry
	case .Confirm: action = .Confirm
	case .Accept: action = .Accept
	case .Resume: action = .Resume
	case .Disable: action = .Disable
	case .Idle, .Disabled, .Detach, .Drain: return
	}
	if phase == .Park || phase == .Retry || phase == .Accept { owner, method = grid.keyboard, protocol.KEY_RECOVERY }
	when abi.OFFLINE_KIT {
		if action == .Retry && !retry_notice(true) { stop_failed(); return }
	}
	// The keyboard may still be alive even if setup fails. Never leave
	// a route enabled for a retry that was not submitted.
	defer {
		when abi.OFFLINE_KIT {
			if action == .Retry && notice_request <= 0 { retry_notice(false) }
		}
	}
	h := rt.invoke(abi.SYS_CONTROL_ENDPOINT, owner, int(method))
	if h <= 0 { stop_failed(); return }
	p := protocol.Recovery_Packet{protocol.RECOVERY_VERSION, action, stopped}
	m := rt.message()
	m^ = {op=method, length=size_of(p)}
	copy(m.bytes[:], (cast(^[size_of(p)]u8)&p)[:])
	request := rt.submit(h, abi.REPLY_VALUE)
	if request <= 0 { rt.close(h); stop_failed(); return }
	notice_endpoint, notice_request = h, request
	when abi.OFFLINE_KIT {
		// Park is a finite state check. Retry waits for a human and
		// has no liveness deadline.
		if phase == .Park { notice_due = rt.monotonic_ns()+2_000_000_000 }
	}
}

finish_notice :: proc "contextless" (desktop: ^Retry) {
	expired := notice_due > 0 && rt.monotonic_ns() >= notice_due
	result, rc := rt.collect(notice_request,expired)
	if rc != 0 { rt.close(notice_request) }
	if notice_endpoint > 0 { rt.close(notice_endpoint) }
	notice_request, notice_endpoint, notice_due = 0, 0, 0
	when abi.OFFLINE_KIT {
		if phase == .Retry && !local_retry && !retry_notice(false) { stop_failed(); return }
		if phase == .Park && key_check != 0 {
			checked := key_check
			key_check = 0
			if checked != grid.keyboard || !driver_active(checked,keyboard_slot()) {
				stop_failed()
				return
			}
			if persistent_failure(checked,expired,result,rc) { return }
			if rc == 0 && result.kind == .Replied && result.value == 0 {
				// The original keyboard parked after the scene froze.
				phase = .Detach
				return
			}
		}
	}
	if phase == .Detach {
		// A scene can exit without replying. Drain still requires the
		// independently collected process completion.
		if result.kind == .Replied && result.value > 0 { rt.close(result.value) }
		phase = .Drain
		return
	}
	if rc != 0 || result.kind != .Replied || result.value != 0 {
		stop_failed()
		return
	}
	switch phase {
	case .Park:
		when abi.OFFLINE_KIT {
			if stopped == .Standby && !driver_active(grid.keyboard,abi.SPARE_KEYBOARD) {
				stop_failed()
				return
			}
		}
		phase = .Offer if stopped == .Standby else .Freeze
	case .Freeze:
		phase = .Detach
		when abi.OFFLINE_KIT {
			if stopped == .Input && key_check != 0 { phase = .Park }
		}
	case .Offer: phase = .Retry
	case .Retry: phase = .Confirm if local_retry else .Resume
	case .Confirm: phase = .Accept
	case .Accept: phase = .Resume
	case .Resume:
		when #config(LIMIT_TEST, false) { check_old_routes(true) }
		stopped, phase, restoring = .None, .Idle, true
		desktop.due = 1
	case .Disable: phase = .Disabled
	case .Idle, .Drain, .Detach, .Disabled: rt.exit(1)
	}
}
