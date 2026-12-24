package keyboard

import "os:abi"
import "os:drivers"
import rt "os:native"
import "os:protocol"
import "os:virtio"

COUNT :: virtio.INPUT_COUNT
#assert(COUNT <= protocol.KEY_RING)
Ring :: virtio.Input_Ring

// A nil destination discards the current snapshot on reset.
read_keys :: proc "contextless" (ring: ^Ring, dst: []protocol.Key) -> int {
	pending := virtio.input_pending(ring)
	if pending < 0 { return -1 }
	n := 0
	for _ in 0..<pending {
		event, ok := virtio.take_input(ring)
		if !ok { return -1 }
		if len(dst) > 0 && event.kind == 1 && event.value <= 2 {
			dst[n] = {event.code, u16(event.value)}
			n += 1
			if n == len(dst) { break }
		}
	}
	return n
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

await_retry :: proc "contextless" (ring: ^Ring, irq: int) -> bool {
	if read_keys(ring, nil) < 0 { return false }
	pressed := false
	keys: [COUNT]protocol.Key
	for {
		n := read_keys(ring, keys[:])
		if n < 0 { return false }
		for key in keys[:n] {
			if retry_edge(&pressed, key) { return read_keys(ring, nil) == 0 }
		}
		if rt.wait_any([]int{irq}) <= 0 || rt.invoke(abi.SYS_DEVICE_IRQ, irq) != 0 { return false }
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
	n := 0
	for {
		if n == 0 && parked == .None { n = read_keys(&ring, batch.keys[:1]) }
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
				if read_keys(&ring, nil) < 0 { rt.exit(1) }
			} else if ok && p.action == .Retry && parked == p.reason {
				if !await_retry(&ring, irq) { rt.exit(1) }
				parked = .None
			} else { ok = false }
			m^ = {}
			rt.reply(0 if ok else abi.INVALID)
			continue
		}
		if parked != .None { m^ = {}; rt.reply(abi.CLOSED); continue }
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
				read := read_keys(&ring, batch.keys[n:])
				if read < 0 { rt.exit(1) }
				n += read
				if n > 0 && !protocol.encode_keys(m, &batch, n) { rt.exit(1) }
			} else if read_keys(&ring, nil) < 0 { rt.exit(1) }
			n = 0
			when #config(GENERATION_TEST, false) {
				if final_interval { batch.generation = u64(max(int))-1; final_interval = false }
			}
			batch.generation += 1
			rt.reply(int(batch.generation))
		case protocol.KEY_EVENT:
			if n == 0 || snapshot {
				limit := len(batch.keys) if snapshot else 1
				read := read_keys(&ring, batch.keys[n:limit])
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
