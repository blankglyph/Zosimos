package keyboard

import "os:abi"
import rt "os:native"
import "os:protocol"
import "os:virtio"

// Q35 virtio-keyboard-pci. Each writable descriptor in the split
// event queue points to one eight-byte event. The VM trusts device DMA.
COUNT :: protocol.KEY_RING
DESC :: uintptr(abi.DEVICE_DMA)
AVAIL :: DESC+abi.PAGE
USED :: AVAIL+abi.PAGE
DATA :: USED+abi.PAGE
Descriptor :: struct { address: u64, bytes: u32, flags, next: u16 }
Event :: struct { kind, code: u16, value: u32 }
#assert(size_of(Event) == 8 && size_of(Descriptor) == 16)
#assert(COUNT*size_of(Descriptor) <= abi.PAGE)
get :: virtio.get
put :: virtio.put

start :: proc "contextless" () -> uintptr {
	dev := cast(^abi.Device_Info)uintptr(abi.DEVICE_INFO)
	r, ok := virtio.registers(dev, abi.VIRTIO_INPUT)
	if !ok || r.config == 0 { return 0 }
	notify := virtio.prepare(dev, r, COUNT, true)
	if notify == 0 { return 0 }
	// VIRTIO_INPUT_CFG_EV_BITS, EV_KEY. Reject other input devices
	// without the basic keyboard keys (Enter, A, Space).
	put(r.config, u8(0x11))
	put(r.config+1, u8(1))
	size := get(r.config+2, u8)
	for code in ([3]u8{28,30,57}) {
		if size <= code/8 || get(r.config+8+uintptr(code/8), u8)&(1<<(code%8)) == 0 { return 0 }
	}
	desc := cast(^[COUNT]Descriptor)DESC
	for &entry, i in desc {
		entry = {dev.dma[3]+u64(i*size_of(Event)), size_of(Event), 2, 0}
		put(AVAIL+4+uintptr(i*2), u16(i))
	}
	virtio.barrier()
	put(AVAIL+2, u16(COUNT))
	if !virtio.enable(r) { return 0 }
	put(notify, u16(0))
	return notify
}

Ring :: struct {
	used, avail, data, notify: uintptr,
	seen: u16,
}

// Sample the producer exactly once. Newly completed descriptors cannot
// extend a read while we repost entries. A nil destination discards on reset.
read_keys :: proc "contextless" (ring: ^Ring, dst: []protocol.Key) -> int {
	pending := get(ring.used+2, u16)-ring.seen
	if pending > COUNT { return -1 }
	virtio.barrier()
	n := 0
	for _ in 0..<pending {
		slot := uintptr(ring.seen%COUNT)
		id := get(ring.used+4+slot*8, u32)
		if id >= COUNT || get(ring.used+8+slot*8, u32) != size_of(Event) { return -1 }
		data := ring.data+uintptr(id*size_of(Event))
		event := Event{get(data,u16), get(data+2,u16), get(data+4,u32)}
		put(ring.avail+4+slot*2, u16(id))
		ring.seen += 1
		virtio.barrier()
		put(ring.avail+2, ring.seen+COUNT)
		virtio.barrier()
		put(ring.notify, u16(0))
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
	irq := rt.invoke(abi.SYS_DEVICE_IRQ)
	if irq <= 0 { rt.exit(1) }
	notify := start()
	if notify == 0 { rt.exit(1) }
	ring := Ring{used=USED, avail=AVAIL, data=DATA, notify=notify}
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
			if !protocol.encode_keys(m, &batch, n) { rt.exit(1) }
			n = 0
			rt.reply(0)
		case: rt.reply(abi.INVALID)
		}
	}
}
