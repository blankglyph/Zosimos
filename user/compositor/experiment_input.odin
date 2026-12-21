#+build freestanding
package compositor

import "os:abi"
import rt "os:native"
import "os:protocol"

// Private requests on the test supervisor's source grant. A point requests
// a hit test. A synthetic key must carry the resulting focus revision.
SOURCE :: 14
KEYS   :: 16

Point :: [2]u32
Injected :: struct #packed { revision: u64, event: Key_Event }
#assert(size_of(Point) != size_of(Injected))

select_point :: proc "contextless" (source: int, point: Point) -> u64 {
	bytes := transmute([size_of(point)]u8)point
	revision := rt.request(source, SOURCE, string(bytes[:]))
	require(revision > 0)
	return u64(revision)
}

// Forward the scene's single-use request to the trusted renderer. It
// carries no authority outside the matching live paint endpoint.
Focus_Control :: struct #packed { version: u8, request: u64 }
FOCUS_VERSION :: 1

focus_view :: proc "contextless" (view: int, request: u64) -> int {
	control := Focus_Control{FOCUS_VERSION, request}
	packet := transmute([size_of(control)]u8)control
	return rt.request(view, CONTROL, string(packet[:]))
}

focus_id :: proc "contextless" (m: ^abi.Message) -> u64 {
	control: Focus_Control
	if m.length != size_of(control) { return 0 }
	copy((cast(^[size_of(control)]u8)&control)[:], m.bytes[:m.length])
	return control.request if control.version == FOCUS_VERSION else 0
}

inject :: proc "contextless" (source: int, revision: u64, event: Key_Event) -> int {
	packet := Injected{revision, event}
	bytes := transmute([size_of(packet)]u8)packet
	return rt.request(source, SOURCE, string(bytes[:]))
}

// This grant belongs only to the scene. Replace a closed route directly
// from init and let the provider observe loss of this scene independently
// of how quickly the desktop collects the report.
scene_focus: int

apply_focus :: proc "contextless" (target: int) -> int {
	f := protocol.Focus{version=protocol.FOCUS_VERSION, target=u8(target)}
	when BOOT_GRID && !ROUTING_TEST {
		if target > 0 && stopped_shells[target-1] { f.retry = 1 }
	}
	arg := transmute([size_of(f)]u8)f
	if scene_focus > 0 {
		rc := rt.request(scene_focus, protocol.INPUT_FOCUS, string(arg[:]))
		if rc != abi.CLOSED { return rc }
		rt.close(scene_focus)
		scene_focus = 0
	}
	// Never complete an old presentation on a replacement input service.
	// The desktop first reconnects without a target, then requests focus.
	if target != 0 { return abi.CLOSED }
	scene_focus = rt.request(rt.handle("focus_source"), protocol.SCENE_FOCUS, "")
	if scene_focus <= 0 { return abi.CLOSED }
	watch := rt.mint_endpoint(protocol.SCENE_LIFETIME)
	require(watch > 0)
	defer rt.close(watch)
	return rt.request(scene_focus, protocol.INPUT_FOCUS, string(arg[:]), watch)
}

serve_input :: proc "contextless" (k: ^Keyboard, surfaces: []Surface, frames: []Copy_Frame, m: ^abi.Message, screen: int) {
	rc := abi.INVALID
	if m.op == SOURCE {
		switch m.length {
		case size_of(Point):
			point: Point
			copy((cast(^[size_of(point)]u8)&point)[:], m.bytes[:m.length])
			target := hit_test(surfaces, point[0], point[1])
			when BOOT_GRID {
				if point == {} {
					when abi.PRESENT_TRACE {
						selecting := false
						for f in frames { if f.activation != 0 { selecting = true } }
					}
					cancel_selection(frames)
					require(change_focus(k, surfaces, 0))
					rc = int(k.revision)
					if apply_focus(0) != 0 { rc = abi.CLOSED }
					when abi.PRESENT_TRACE {
						if output_queue.request > 0 {
							// Record loss of input authority separately from
							// renderer and device completion (tag zero).
							held := rt.invoke(abi.BUFFER_SELF, protocol.FRONT_PAGES) == abi.BUSY
							phase := 1+int(output_queue.committing)+2*int(selecting)
							rt.invoke(abi.TRACE_FRAME, 0, phase, int(held), k.target)
						}
					}
					when !ROUTING_TEST { clear_indicators(screen, surfaces, frames) }
				} else {
					rc = prepare_selection(k, frames, target)
				}
			} else {
				if change_focus(k, surfaces, target) { rc = int(k.revision) }
			}
		case size_of(Injected):
			when BOOT_GRID { m^ = {}; rt.reply(abi.DENIED); return }
			packet: Injected
			copy((cast(^[size_of(packet)]u8)&packet)[:], m.bytes[:m.length])
			rc = enqueue_key(k, packet.revision, packet.event)
		}
		m^ = {}
	} else {
		target := int(m.op-KEYS)+1
		if m.length != 0 {
			m^ = {}
			rt.reply(abi.INVALID)
			return
		}
		event, status := take_key(k, target)
		rc = status
		m^ = {}
		if rc == 0 {
			m.length = size_of(event)
			copy(m.bytes[:], (cast(^[size_of(event)]u8)&event)[:])
		}
	}
	for _, i in surfaces {
		require(rt.set_ready(KEYS+u64(i), input_ready(k, i+1)) == 0)
	}
	rt.reply(rc)
}

// Both clients try to read. Only the expected client should report a press.
// The supervisor never forwards the byte directly to either client.
check_readers :: proc "contextless" (clients: [2]Peer, expected: int) {
	for peer, i in clients {
		require(rt.request(peer.route, CONTROL, "") == int(i == expected))
	}
}

type_key :: proc "contextless" (source: int, revision: u64, clients: [2]Peer, expected: int) {
	key := read_byte()
	require(inject(source, revision, {.Press,key}) == 0)
	require(inject(source, revision, {.Release,key}) == 0)
	check_readers(clients, expected)
}

read_keys :: proc "contextless" (input: int, method: u64, value: ^u8) -> bool {
	changed := false
	for {
		events := rt.wait_any([]int{input}, 0)
		require(events >= 0)
		rc := rt.request(input, method, "")
		if events == 0 {
			require(rc == abi.WOULD_BLOCK)
			return changed
		}
		require(rt.ready(events, input) && rc == 0 && rt.message().length == size_of(Key_Event))
		event: Key_Event
		copy((cast(^[size_of(event)]u8)&event)[:], rt.message().bytes[:size_of(event)])
		if event.kind == .Press {
			value^ = event.key
			changed = true
		}
	}
}
