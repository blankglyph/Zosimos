package keyboard

import "os:abi"
import "os:drivers"
import rt "os:native"
import "os:protocol"
import "os:virtio"

COUNT :: virtio.INPUT_COUNT
#assert(COUNT <= protocol.KEY_RING)
Ring :: virtio.Input_Ring

// Only the paired guest without a window link uses this state. Keep
// physical levels even when discarding input at a reader boundary.
Local_Retry :: struct {
	f11, f12, pressed, requested: bool,
}

local_edge :: proc "contextless" (r: ^Local_Retry, key: protocol.Key, action: protocol.Recovery_Action) -> bool {
	if key.value > 1 { return false }
	down := key.value == 1
	switch key.code {
	case 87:
		fresh := down && !r.f11
		r.f11 = down
		return action == .Accept && r.requested && fresh && !r.f12
	case 88:
		if down && !r.f12 { r.pressed = action == .Ask }
		r.f12 = down
		if !down {
			ready := r.pressed && action == .Ask
			r.pressed = false
			return ready
		}
	}
	return false
}

// A nil destination discards the current snapshot on reset.
read_keys :: proc "contextless" (ring: ^Ring, dst: []protocol.Key, levels: ^Local_Retry = nil) -> int {
	pending := virtio.input_pending(ring)
	if pending < 0 { return -1 }
	n := 0
	for _ in 0..<pending {
		event, ok := virtio.take_input(ring)
		if !ok { return -1 }
		if event.kind == 1 && event.value <= 2 {
			key := protocol.Key{event.code, u16(event.value)}
			if levels != nil { local_edge(levels,key,.Park) }
			if len(dst) == 0 { continue }
			dst[n] = key
			n += 1
			if n == len(dst) { break }
		}
	}
	return n
}

// Each request follows its own successful display reply. Drop the
// entire waiting snapshot, including any pre-typed confirmation.
await_local :: proc "contextless" (ring: ^Ring, irq: int, r: ^Local_Retry, action: protocol.Recovery_Action) -> bool {
	if read_keys(ring,nil,r) < 0 { return false }
	keys: [COUNT]protocol.Key
	for {
		n := read_keys(ring,keys[:])
		if n < 0 { return false }
		done := false
		for key in keys[:n] {
			if local_edge(r,key,action) { done = true }
		}
		if done {
			r.requested, r.pressed = action == .Ask, false
			return read_keys(ring,nil,r) == 0
		}
		if rt.wait_any([]int{irq}) <= 0 || rt.invoke(abi.SYS_DEVICE_IRQ, irq) != 0 { return false }
	}
}

// Only the driver sees raw keys while normal delivery is revoked. Require
// both edges after the display acknowledges the prompt. Repeats, an old
// release and anything following this gesture cannot enter a new session.
retry_edge :: proc "contextless" (pressed: ^bool, k: protocol.Key) -> bool {
	if k.code != 88 { return false } // F12 on the Q35 keyboard
	if k.value == 1 { pressed^ = true }
	if k.value != 0 || !pressed^ { return false }
	pressed^ = false
	return true
}

key_room :: proc "contextless" (ring: ^Ring) -> bool {
	#assert(COUNT >= protocol.WINDOW_KEYS)
	n := virtio.input_pending(ring)
	if n < 0 { rt.exit(1) }
	return n <= COUNT-protocol.WINDOW_KEYS
}

await_retry :: proc "contextless" (ring: ^Ring, irq: int) -> bool {
	if read_keys(ring, nil) < 0 { return false }
	pressed := false
	keys: [COUNT]protocol.Key
	window := 0
	when abi.OFFLINE_KIT {
		window = rt.handle(protocol.HOST_NOTICE)
		if window <= 0 { return false }
	}
	watch := [2]int{irq,window}
	for {
		n := read_keys(ring, keys[:])
		if n < 0 { return false }
		// Observe loss after sampling. A release in this snapshot may
		// never pair with a press from the other side of a focus change.
		if window > 0 {
			signal := rt.invoke(abi.SYS_IN,window)
			if signal != abi.WOULD_BLOCK {
				if signal < 0 { return false }
				if abi.capture_notice(signal) {
					// Echo a refusal. This keyboard owns only F12 recovery.
				} else if signal&3 == 0 {
					if signal&protocol.HOST_POINT != 0 { signal |= protocol.HOST_OFFLINE }
					else if !key_room(ring) { signal |= protocol.HOST_BUSY }
				} else if signal&3 != protocol.HOST_LEAVE {
					pressed, n = false, 0
					if read_keys(ring,nil) < 0 { return false }
				}
				if rt.invoke(abi.SYS_OUT,window,0,signal) != 0 { return false }
			}
		}
		for key in keys[:n] {
			if retry_edge(&pressed, key) { return read_keys(ring, nil) == 0 }
		}
		ready := rt.wait_any(watch[:1+int(window > 0)])
		if ready <= 0 || rt.ready(ready,irq) && rt.invoke(abi.SYS_DEVICE_IRQ, irq) != 0 { return false }
	}
}

@(export=ODIN_OS == .Freestanding)
user_main :: proc "c" () -> ! {
	info := cast(^abi.Device_Info)uintptr(abi.DEVICE_INFO)
	if !drivers.accepts(info, drivers.keyboard[:]) { rt.exit(1) }
	when abi.OFFLINE_KIT {
		if (cast(^u64)uintptr(abi.DEVICE_INFO+abi.PAIRED_MODE_OFFSET))^ != COUNT { rt.exit(1) }
	}
	irq := drivers.activate(info)
	if irq <= 0 { rt.exit(1) }
	r, ring, available := virtio.prepare_input()
	// Require Enter, A and Space before enabling a keyboard.
	if !available || !virtio.has_input_codes(r.config, 1, []u16{28,30,57}) ||
	   !virtio.enable_input(r, &ring) { rt.exit(1) }
	batch := protocol.Key_Batch{generation=1}
	when #config(GENERATION_TEST, false) { final_interval := false }
	parked: protocol.Stopped
	local_keys: Local_Retry
	levels: ^Local_Retry
	when abi.OFFLINE_KIT {
		if protocol.find_grant(rt.startup(),protocol.HOST_NOTICE) == abi.NOT_FOUND { levels = &local_keys }
	}
	n := 0
	for {
		if n == 0 && parked == .None { n = read_keys(&ring, batch.keys[:1], levels) }
		if n < 0 || rt.set_ready(protocol.KEY_EVENT, n > 0) != 0 { rt.exit(1) }
		events := rt.wait_any([]int{abi.SELF, irq})
		if events < 0 { rt.exit(1) }
		if rt.ready(events, irq) && rt.invoke(abi.SYS_DEVICE_IRQ, irq) != 0 { rt.exit(1) }
		if !rt.ready(events, abi.SELF) { continue }
		m, count := rt.receive_offers(poll=true)
		if m == nil { continue }
		if m.op == protocol.KEY_RECOVERY {
			p, ok := protocol.recovery_action(m, count)
			if ok && p.action == .Park && parked == .None {
				if rt.revoke(protocol.KEY_EVENT) != 0 || rt.revoke(protocol.KEY_RESET) != 0 { rt.exit(1) }
				parked, n = p.reason, 0
				if read_keys(&ring, nil, levels) < 0 { rt.exit(1) }
			} else if ok && p.action == .Retry && parked == p.reason && levels == nil {
				if !await_retry(&ring, irq) { rt.exit(1) }
				parked = .None
			} else if ok && parked == p.reason && levels != nil &&
			          p.action == (.Accept if levels.requested else .Ask) {
				if !await_local(&ring,irq,levels,p.action) { rt.exit(1) }
				if p.action == .Accept { parked = .None }
			} else { ok = false }
			m^ = {}
			rt.reply(0 if ok else abi.INVALID)
			continue
		}
		if parked != .None { m^ = {}; rt.reply(abi.CLOSED); continue }
		when abi.OFFLINE_KIT {
			if count == 0 && m.op == protocol.KEY_EVENT && m.length == len(protocol.INPUT_ROOM) &&
			   protocol.room_request(m.bytes[:m.length]) {
				m.length = 0
				rt.reply(0 if key_room(&ring) else abi.WOULD_BLOCK)
				continue
			}
		}
		snapshot := (m.op == protocol.KEY_EVENT || m.op == protocol.KEY_RESET) && m.length == len(protocol.KEY_SNAPSHOT) &&
		            string(m.bytes[:m.length]) == protocol.KEY_SNAPSHOT
		if count != 0 || (m.length != 0 && !snapshot) { m^ = {}; rt.reply(abi.INVALID); continue }
		switch m.op {
		case protocol.KEY_READY: rt.reply(0)
		case protocol.KEY_RESET:
			if batch.generation >= u64(max(int)) { rt.exit(1) }
			when REPEAT_TEST { held = 0 }
			m^ = {}
			if snapshot {
				// Include releases behind a prefetched key in the same
				// sample that establishes the new stream boundary.
				read := read_keys(&ring, batch.keys[n:], levels)
				if read < 0 { rt.exit(1) }
				n += read
				if n > 0 && !protocol.encode_keys(m, &batch, n) { rt.exit(1) }
			} else if read_keys(&ring, nil, levels) < 0 { rt.exit(1) }
			n = 0
			when #config(GENERATION_TEST, false) {
				if final_interval { batch.generation = u64(max(int))-1; final_interval = false }
			}
			batch.generation += 1
			rt.reply(int(batch.generation))
		case protocol.KEY_EVENT:
			if n == 0 || snapshot {
				limit := len(batch.keys) if snapshot else 1
				read := read_keys(&ring, batch.keys[n:limit], levels)
				if read < 0 { rt.exit(1) }
				n += read
			}
			when REPEAT_TEST {
				for &key in batch.keys[:n] { key, _ = repeat_report(key, true) }
				if n == 0 {
					key, ok := repeat_report({}, false)
					if ok { batch.keys[0], n = key, 1 }
				}
			}
			if n == 0 { m^ = {}; rt.reply(abi.WOULD_BLOCK); continue }
			when #config(GENERATION_TEST, false) {
				for key in batch.keys[:n] {
					if key.code == 88 && key.value == 1 { final_interval = true } // F12
				}
			}
			when #config(KEY_STALL_TEST, false) {
				// Fault fixture only. Hold the accepted W release indefinitely.
				if (batch.keys[0] == protocol.Key{17,0}) {
					if rt.set_ready(protocol.PROBE_READ_HELD, true) != 0 { rt.exit(1) }
					for { rt.wait_any([]int{irq}); rt.invoke(abi.SYS_DEVICE_IRQ, irq) }
				}
			}
			if !protocol.encode_keys(m, &batch, n) { rt.exit(1) }
			n = 0
			rt.reply(0)
		case: rt.reply(abi.INVALID)
		}
	}
}
