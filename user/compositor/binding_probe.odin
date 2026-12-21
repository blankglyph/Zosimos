#+build freestanding
package compositor

import "os:abi"
import rt "os:native"
import "os:protocol"

BIND_TEST :: #config(BIND_TEST, false)

when BIND_TEST {
	// Keep actual descendants in the terminal. They cannot survive the
	// service even when neither session has been replaced.
	copies: [3]int
	press_binding: bool
	held_slots: [abi.HANDLE_COUNT]int

	copy_binding :: proc "contextless" (s: ^Session) {
		for h, i in ([3]int{s.keys, s.status, s.job.target}) {
			copies[i] = rt.duplicate(h)
			require(copies[i] > 0)
		}
	}

	check_old_binding :: proc "contextless" (s: ^Session) {
		for h in ([3]int{s.keys, s.status, s.job.target}) {
			require(rt.invoke(abi.SYS_ENDPOINT_INFO, h) == abi.CLOSED)
		}
		for &h in copies {
			require(rt.invoke(abi.SYS_ENDPOINT_INFO, h) == abi.CLOSED && rt.close(h) == 0)
			h = 0
		}
	}

	free_handles :: proc "contextless" (leave_one := false) -> int {
		n := 0
		for {
			h := rt.mint_endpoint(0)
			if h == abi.NO_SPACE { break }
			require(h > 0)
			held_slots[n] = h
			n += 1
		}
		if leave_one {
			require(n >= 3 && rt.close(held_slots[n-1]) == 0)
			held_slots[n-1] = 0
		} else { release_handles() }
		return n
	}

	release_handles :: proc "contextless" () {
		for &h in held_slots {
			if h > 0 { require(rt.close(h) == 0); h = 0 }
		}
	}

	pressure_result :: proc "contextless" (s: ^Session, index, rc: int) {
		require(index == 1 && rc == abi.NO_SPACE && !s.active && s.input.count == 0)
		require(s.keys == 0 && s.status == 0 && s.job.target == 0)
		// Exactly the slot briefly used by the READ copy is available.
		h := rt.mint_endpoint(0)
		require(h > 0 && rt.mint_endpoint(0) == abi.NO_SPACE && rt.close(h) == 0)
		release_handles()
		press_binding = false
	}

	rejected_offer :: proc "contextless" (bind: int, handles: []int, expected: int) {
		for h, i in handles { rt.handle_list()[i] = u64(h) }
		rt.message()^ = {op=protocol.SESSION_INPUT, length=1}
		rt.message().bytes[0] = protocol.SESSION_INPUT_FRESH
		require(rt.invoke(abi.SYS_CALL, bind, len(handles), abi.REPLY_VALUE) == expected)
		require(rt.wait_any([]int{bind}, 0) > 0)
		for h in handles { require(rt.wait_any(nil, 0, []int{h}) > 0) }
	}

	probe_binding :: proc "contextless" (bind, slot: int) {
		before := free_handles()
		// Neither an endpoint on a different service nor a sibling
		// route can substitute for this provider and this recipient.
		require(rt.issue_input(rt.handle("reset"), slot, bind) == abi.DENIED)
		require(rt.issue_input(abi.SELF, 1-slot, bind) == abi.DENIED)
		route := protocol.input_route(slot)
		read := rt.mint_endpoint(route.read)
		status := rt.mint_endpoint(route.status)
		target := rt.mint_endpoint(route.target)
		wrong := rt.mint_endpoint(route.status, true)
		other := rt.mint_endpoint(protocol.input_route(1-slot).target)
		rejected_offer(bind, []int{read, status}, abi.INVALID)
		rejected_offer(bind, []int{read, wrong, target}, abi.DENIED)
		rejected_offer(bind, []int{read, target, status}, abi.DENIED)
		rejected_offer(bind, []int{read, status, other}, abi.DENIED)
		for h in ([5]int{read, status, target, wrong, other}) { require(rt.close(h) == 0) }
		require(rt.request(bind, protocol.SESSION_INPUT, "pressure") == 0)
		require(rt.issue_input(abi.SELF, slot, bind) == abi.NO_SPACE)
		require(rt.wait_any([]int{bind}, 0) > 0 && free_handles() == before)
	}
}
