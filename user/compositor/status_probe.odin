#+build freestanding
package compositor

import "os:abi"
import rt "os:native"
import "os:protocol"

// Only the status-grid image can stage these interleavings. The normal grid
// rejects one-byte INPUT_TARGET requests and never injects diagnostic keys.
INPUT_STATUS_TEST :: #config(INPUT_STATUS_TEST, false)

when INPUT_STATUS_TEST {
	race_reply: bool

	stage_input :: proc "contextless" (g: ^Input_Group, reset: int, step: u8) -> int {
		s := &g.targets[g.selected]
		if !s.active { return abi.BUSY }
		switch step {
		case 'r':
			// Republish the current snapshot before an interruption.
			s.changed, race_reply = true, true
			queue_input(s, 'a', false)
		case 'f':
			// Two focus changes before the terminal observes either one.
			for active in ([2]bool{false, true}) {
				require(reset_focus(g, reset, int(active)) == 0)
			}
			queue_input(s, 'c', false)
		case 'x':
			queue_input(s, 'x', false)
			queue_input(s, 'y', false)
		case 's':
			// Cancel unread data and signal the host through visible focus.
			input_key(s, {s.generation, {29, 1}}, 0)
			input_key(s, {s.generation, {27, 1}}, 1)
			input_key(s, {s.generation, {27, 0}}, 2)
			input_key(s, {s.generation, {29, 0}}, 3)
		case: return abi.INVALID
		}
		return 0
	}

	race_status_reply :: proc "contextless" (s: ^Input_Service) {
		if !race_reply { return }
		race_reply = false
		// Overflow after taking the snapshot but before its consumer runs.
		// The interruption belongs to the same device generation.
		for _ in 0..<len(s.bytes) { queue_input(s, 'b', false) }
		require(s.changed && s.lost && !s.active)
	}

	enter_count: int

	check_pending_enter :: proc "contextless" (s: ^Session) {
		if s.input.bytes[s.input.head] != 13 { return }
		enter_count += 1
		// Each odd Enter interrupts an edited command. The following
		// Enter submits the corrected command through the ordinary path.
		switch enter_count {
		case 1, 3:
			step := "r" if enter_count == 1 else "f"
			require(rt.request(s.job.target, s.route.target, step) == 0)
			both, rc := rt.wait_until([]int{s.status, s.keys}, rt.monotonic_ns())
			require(rc == 0 && both.expired && rt.is_ready(&both, s.status) && rt.is_ready(&both, s.keys))
		case 5:
			require(rt.request(s.job.target, s.route.target, "x") == 0)
			root := s.status
			s.status = rt.duplicate(root)
			require(s.status > 0 && rt.revoke_descendants(root) == 0)
			rt.close(root)
			mixed, rc := rt.wait_until([]int{s.status, s.keys}, rt.monotonic_ns())
			require(rc == 0 && mixed.expired && rt.is_closed(&mixed, s.status) && rt.is_ready(&mixed, s.keys))
			require(!input_current(s, &mixed) && !s.active && s.input.count == 0)
			require(s.keys == 0 && s.status == 0 && s.job.target == 0)
		}
	}

	offer_input :: proc "contextless" (bind: int, handles: []int) -> int {
		for h, i in handles { rt.handle_list()[i] = u64(h) }
		rt.message()^ = abi.Message{op=protocol.SESSION_INPUT, length=1}
		rt.message().bytes[0] = protocol.SESSION_INPUT_VERSION
		return rt.invoke(abi.SYS_CALL, bind, len(handles), abi.REPLY_VALUE)
	}

	current_status :: proc "contextless" (status: int) -> protocol.Input_Status {
		value: protocol.Input_Status
		require(rt.request(status, protocol.INPUT_STATUS, "") == 0 && rt.message().length == size_of(value))
		copy((cast(^[size_of(value)]u8)&value)[:], rt.message().bytes[:size_of(value)])
		return value
	}

	// During disconnection the issuer is the only consumer. A ready bit
	// reserves neither a key nor the caller's authority to read it.
	check_data_reads :: proc "contextless" (keys, status, target: int) {
		token := transmute([8]u8)current_status(status).generation
		copy_handle := rt.duplicate(keys)
		require(copy_handle > 0 && rt.wait_any([]int{copy_handle}, 0) > 0)
		require(rt.revoke_descendants(keys) == 0)
		require(rt.request(copy_handle, protocol.INPUT_READ, string(token[:])) == abi.CLOSED)
		rt.close(copy_handle)
		require(rt.request(keys, protocol.INPUT_READ, string(token[:])) == 'x')
		other := rt.duplicate(keys)
		require(other > 0 && rt.wait_any([]int{keys}, 0) > 0)
		require(rt.request(other, protocol.INPUT_READ, string(token[:])) == 'y')
		rt.close(other)
		require(rt.wait_any([]int{keys}, 0) == 0)
		require(rt.request(keys, protocol.INPUT_READ, string(token[:])) == abi.WOULD_BLOCK)

		require(rt.request(target, protocol.INPUT_TARGET, "f") == 0)
		require(rt.wait_any([]int{keys}) > 0)
		require(rt.request(keys, protocol.INPUT_READ, string(token[:])) == abi.DENIED)
		require(rt.wait_any([]int{keys}, 0) > 0)
		require(rt.request(target, protocol.INPUT_TARGET, "s") == 0)
		require(rt.wait_any([]int{keys}, 0) == 0)

		// Deliberately keep requesting reads until the host toggles focus.
		// The real service must still process releases and the shortcut.
		require(rt.wait_any([]int{keys}) > 0)
		active := current_status(status)
		require(active.active == 1)
		token = transmute([8]u8)active.generation
		taps, empty := 0, 0
		for {
			rc := rt.request(keys, protocol.INPUT_READ, string(token[:]))
			if rc == abi.DENIED { break }
			if rc == abi.WOULD_BLOCK { empty += 1; continue }
			require(rc == 'a')
			taps += 1
		}
		require(taps == 2 && empty > 0)
		// Let the compositor apply the toggle before reconnecting.
		for {
			require(rt.wait_any([]int{status}) > 0)
			if current_status(status).generation != active.generation { break }
		}
	}

	check_reconnection :: proc "contextless" () -> ! {
		bind, keys := rt.handle("bind"), rt.handle("keys")
		status, target := rt.handle("status"), rt.handle("target")
		require(rt.request(status, protocol.INPUT_READ, "") == abi.DENIED)
		require(rt.request(status, protocol.INPUT_FOCUS, "") == abi.DENIED)
		require(rt.request(status, protocol.SESSION_INPUT, "") == abi.DENIED)
		fresh := []int{keys, status, target}
		require(offer_input(bind, fresh) == abi.BUSY)
		require(rt.wait_any([]int{bind}) > 0)
		require(offer_input(bind, fresh[:1]) == abi.INVALID)
		require(offer_input(bind, []int{keys, target, status}) == abi.DENIED)
		require(rt.wait_any([]int{bind}, 0) > 0)
		check_data_reads(keys, status, target)
		require(offer_input(bind, fresh) == 0)
		require(rt.wait_any([]int{bind}, 0) == 0)
		rt.exit(0)
	}
}
