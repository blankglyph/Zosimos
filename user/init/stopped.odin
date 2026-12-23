package init

import "os:abi"
import "os:protocol"
import rt "os:native"

// One outstanding submission at a time. Idle is normal operation, Drain
// waits only for the existing monitors and Disabled has no retry path.
Stop_Phase :: enum { Idle, Park, Freeze, Detach, Drain, Offer, Retry, Resume, Disable, Disabled }
stopped: protocol.Stopped
phase: Stop_Phase
restoring: bool
notice_endpoint, notice_request: int

when #config(LIMIT_TEST, false) { witnessed_stop: bool }

stop_grid :: proc "contextless" (reason: protocol.Stopped) {
	finish_startup(.Keyboard_Lost if reason == .Keyboard else .Desktop_Stopped)
	if stopped != .None {
		if reason == .Keyboard { stopped = reason }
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
	phase = .Disable if stopped == .Keyboard else .Park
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
	if phase == .Park || phase == .Retry {
		stopped, phase = .Keyboard, .Disable
	} else { phase = .Disabled }
}

drive_stop :: proc "contextless" (desktop: ^Retry) {
	if notice_request > 0 || phase == .Idle || phase == .Disabled { return }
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
		phase = .Offer
	}
	action: protocol.Recovery_Action
	owner, method := grid.display, u64(protocol.DISPLAY_STOPPED)
	switch phase {
	case .Park: action = .Park
	case .Freeze: action = .Freeze
	case .Offer: action = .Offer
	case .Retry: action = .Retry
	case .Resume: action = .Resume
	case .Disable: action = .Disable
	case .Idle, .Disabled, .Detach, .Drain: return
	}
	if phase == .Park || phase == .Retry { owner, method = grid.keyboard, protocol.KEY_RECOVERY }
	h := rt.invoke(abi.SYS_CONTROL_ENDPOINT, owner, int(method))
	if h <= 0 { stop_failed(); return }
	p := protocol.Recovery_Packet{protocol.RECOVERY_VERSION, action, stopped}
	m := rt.message()
	m^ = {op=method, length=size_of(p)}
	copy(m.bytes[:], (cast(^[size_of(p)]u8)&p)[:])
	request := rt.submit(h, abi.REPLY_VALUE)
	if request <= 0 { rt.close(h); stop_failed(); return }
	notice_endpoint, notice_request = h, request
}

finish_notice :: proc "contextless" (desktop: ^Retry) {
	result, rc := rt.collect(notice_request)
	if rc != 0 { rt.close(notice_request) }
	if notice_endpoint > 0 { rt.close(notice_endpoint) }
	notice_request, notice_endpoint = 0, 0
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
	case .Park: phase = .Freeze
	case .Freeze: phase = .Detach
	case .Offer: phase = .Retry
	case .Retry: phase = .Resume
	case .Resume:
		when #config(LIMIT_TEST, false) { check_old_routes(true) }
		stopped, phase, restoring = .None, .Idle, true
		desktop.due = 1
	case .Disable: phase = .Disabled
	case .Idle, .Drain, .Detach, .Disabled: rt.exit(1)
	}
}
