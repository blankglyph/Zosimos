#+build freestanding
package compositor

import "base:intrinsics"
import "os:abi"
import rt "os:native"

STALL_TEST :: #config(VIEW_STALL_TEST, false)
when STALL_TEST {
	stall_count: int
	stall_renderer :: proc "contextless" () {
		until := rt.monotonic_ns()+5_000_000_000
		for rt.monotonic_ns() < until { rt.invoke(abi.SYS_SLEEP_TICK) }
	}
}

// Only this renderer and its scene communicate during normal drawing.
// A stalled renderer cannot hold a desktop request open.
grid_view :: proc "contextless" (w: ^Window, snapshot: int) -> ! {
	slot := w.method-PAINT
	bind, action := rt.handle("binding"), rt.handle("actions")
	require(bind > 0 && action > 0)
	binding: u64
	when abi.BULK { retry: View_Message }
	when GRID_REFRESH_HZ > 0 { schedule: Frame_Schedule }
	for {
		watches := [4]int{bind,action,snapshot,w.view}
		n := 4 if w.view > 0 else 2
		when abi.BULK {
			// Keep the session's dirty level intact until admission. A
			// fresh read then coalesces intervening terminal updates.
			if (unsent || awaiting_switch) && w.view > 0 { watches[2], n = w.view, 3 }
		}
		events, rc := rt.wait_events(watches[:n])
		require(rc == 0)
		if rt.is_closed(&events, bind) || rt.is_closed(&events, action) || rt.is_closed(&events, snapshot) { rt.exit(0) }
		if rt.is_closed(&events, w.view) {
			rt.close(w.view)
			w.view, w.shown.sequence = 0, 0
			when abi.BULK { unsent, awaiting_switch = false, false }
			when GRID_REFRESH_HZ > 0 { schedule = {} }
		}
		msg: View_Message
		if rt.is_ready(&events, bind) || rt.is_ready(&events, action) {
			get_bind := rt.is_ready(&events, bind)
			h := rt.request(bind if get_bind else action, (VIEW_BIND if get_bind else VIEW_ACTION)+slot, "")
			if h == abi.CLOSED { rt.exit(0) }
			if h == abi.WOULD_BLOCK { continue }
			decoded, valid := view_message(rt.message())
			require(valid && (decoded.action == .Bind) == get_bind)
			msg = decoded
			if get_bind {
				require(h > 0 && binding < msg.binding)
				if w.view > 0 {
					require(rt.invoke(abi.SYS_ENDPOINT_INFO, w.view) == abi.CLOSED)
					rt.close(w.view)
				}
				require(rt.invoke(abi.SYS_ENDPOINT_INFO, h) == abi.REPLY_VALUE && rt.message().op == w.method)
				binding, w.view, w.shown.sequence = msg.binding, h, 0
				when abi.BULK { unsent, awaiting_switch = false, false }
			} else {
				require(h == 0)
				if msg.action == .Replace {
					when #config(VIEW_FAULT_TEST, false) {
						require(send_frame(w.view, w.method, {.Acquire,0}) == 0)
						intrinsics.trap()
					}
					rt.exit(0)
				}
				if binding != msg.binding || w.view <= 0 { continue }
				// A newer desktop action supersedes the previous receipt.
				when abi.BULK { awaiting_switch = false }
				if msg.action == .Repaint { w.shown.sequence = 0 }
			}
		} else {
			when abi.BULK {
				if awaiting_switch && rt.is_ready(&events, w.view) {
					awaiting_switch = false
					packet := transmute([size_of(u64)]u8)w.shown.sequence
					rc = rt.request(w.view, w.method, string(packet[:]))
					if rc == abi.CLOSED { continue }
					require(rc == 0)
					complete_view_action(action, slot, retry)
					continue
				}
				if unsent && rt.is_ready(&events, w.view) { msg = retry }
				else if w.view == 0 || !rt.is_ready(&events, snapshot) { continue }
			} else {
				if w.view == 0 || !rt.is_ready(&events, snapshot) { continue }
			}
			when GRID_REFRESH_HZ > 0 {
				if !admit_redraw(&schedule, rt.monotonic_ns(), GRID_REFRESH_HZ) {
					// Leave the session's level set. Wait only for controls,
					// scene loss or the deadline, then resample the full set
					// so simultaneous control changes always win.
					_, wait_rc := rt.wait_until([]int{bind,action,w.view}, schedule.next)
					require(wait_rc == 0)
					continue
				}
			}
		}

		rc = refresh(w, snapshot, msg.selection)
		when abi.OFFLINE_KIT {
			if rc == abi.CANCELLED {
				// Superseded size or edit. The session already raised its dirty level.
				unsent, w.shown.sequence = false,0
				continue
			}
		}
		if rc == abi.CLOSED {
			if rt.invoke(abi.SYS_ENDPOINT_INFO, snapshot) == abi.CLOSED { rt.exit(0) }
			if rt.invoke(abi.SYS_ENDPOINT_INFO, w.view) == abi.CLOSED {
				rt.close(w.view)
				w.view, w.shown.sequence = 0, 0
			}
			continue
		}
		if msg.selection != 0 && (rc == abi.DENIED || rc == abi.INVALID) {
			// The scene superseded a selection during acquire or paint.
			// The snapshot was consumed, so publish its content neutrally.
			w.shown.sequence = 0
			rc = refresh(w, snapshot)
			if rc == abi.CLOSED { continue }
		}
		when abi.BULK {
			if rc == abi.WOULD_BLOCK || (rc == 0 && awaiting_switch) { retry = msg; continue }
		}
		require(rc == 0)
		complete_view_action(action, slot, msg)
	}
}

complete_view_action :: proc "contextless" (action: int, slot: u64, msg: View_Message) {
	if msg.binding == 0 { return }
	packet := transmute([size_of(msg)]u8)msg
	rc := rt.request(action, VIEW_ACTION+slot, string(packet[:]))
	if rc == abi.CLOSED { rt.exit(0) }
	require(rc == 0 || rc == abi.CANCELLED)
	when STALL_TEST {
		// Stop servicing the right window immediately after its
		// first selection. Even a deactivation call would stall.
		if slot == 1 && msg.action == .Select && (stall_count == 0 || stall_count == 2) {
			stall_count += 1
			stall_renderer()
		}
	}
}
