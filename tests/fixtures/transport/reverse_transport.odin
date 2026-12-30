// Host-only transport for test_input_reverse.py. Unexpected operations fail.
package transport

import "base:intrinsics"
import "os:abi"
import "os:protocol"

State :: struct {
	turn, signal, ack, claims: int,
	now: int,
	available, expired: bool,
	wire, payload: abi.Message,
	result: abi.Request_Result,
}
state: State

message :: proc "contextless" () -> ^abi.Message { return &state.wire }
monotonic_ns :: proc "contextless" () -> int { return state.now }
exit :: proc "contextless" (_: int) -> ! { intrinsics.trap() }
close :: proc "contextless" (h: int) {
	if h != 5 && h != 9 && h != 11 { intrinsics.trap() }
}

// Parked keyboard. A notice arrives with the first prospective F12 up.
handle :: proc "contextless" (name: string) -> int {
	if name != protocol.HOST_NOTICE { intrinsics.trap() }
	return 17
}
wait_any :: proc "contextless" (watch: []int) -> int {
	if len(watch) != 2 || watch[0] != 16 || watch[1] != 17 || state.turn >= 4 { return abi.CLOSED }
	state.turn += 1
	return 1
}
ready :: proc "contextless" (_: int, _: int) -> bool { return false }

invoke :: proc "contextless" (op, h: int, offset := 0, value := 0) -> int {
	if h == 17 && op == abi.SYS_IN {
		return state.signal if state.turn == 1 else abi.WOULD_BLOCK
	}
	if h == 17 && op == abi.SYS_OUT && offset == 0 && value == state.signal && state.ack == 0 {
		state.ack = value
		return 0
	}
	if h == 11 && op == abi.SYS_ENDPOINT_INFO {
		state.wire = {op=protocol.POINTER_READ}
		return abi.REPLY_VALUE
	}
	intrinsics.trap()
}

Events :: struct { offered: bool }
wait_events :: proc "contextless" (watch: []int, timeout: int) -> (Events, int) {
	if len(watch) != 1 || watch[0] != 9 || timeout != 0 { intrinsics.trap() }
	return {state.available}, 0
}
is_ready :: proc "contextless" (e: ^Events, h: int) -> bool { return h == 9 && e.offered }
is_closed :: proc "contextless" (_: ^Events, _: int) -> bool { return false }

submit :: proc "contextless" (endpoint, kind: int) -> int {
	m := message()
	if endpoint == 9 && kind == abi.REPLY_HANDLE && m.op == protocol.POINT_SPARE {
		state.claims += 1
		return 10
	}
	if kind != abi.REPLY_VALUE { intrinsics.trap() }
	if (endpoint == 5 || endpoint == 11) && m.op == protocol.POINTER_READ { return 6 }
	if endpoint == 3 && m.op == protocol.KEY_EVENT && string(m.bytes[:m.length]) == protocol.KEY_SNAPSHOT { return 4 }
	intrinsics.trap()
}

collect :: proc "contextless" (h: int, expired: bool) -> (abi.Request_Result, int) {
	state.expired = expired
	if h == 10 && state.available { return {.Replied,11},0 }
	if h != 4 && h != 6 { intrinsics.trap() }
	state.wire = state.payload
	return state.result,0
}
