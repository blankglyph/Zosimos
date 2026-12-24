package virtio

import "os:abi"

// Modern Q35 Virtio input, queue zero. Each writable descriptor holds
// one little-endian event. The diagnostic VM trusts device DMA.
INPUT_COUNT :: 32 when #config(SHORT_INPUT_RING, false) else 64
Input_Event :: struct { kind, code: u16, value: u32 }
Input_Descriptor :: struct { address: u64, bytes: u32, flags, next: u16 }
Input_Ring :: struct {
	used, avail, data, notify: uintptr,
	seen: u16,
}
#assert(size_of(Input_Event) == 8 && size_of(Input_Descriptor) == 16)
#assert(INPUT_COUNT*size_of(Input_Descriptor) <= abi.PAGE)

prepare_input :: proc "contextless" () -> (Registers, Input_Ring, bool) {
	dev := cast(^abi.Device_Info)uintptr(abi.DEVICE_INFO)
	r, ok := registers(dev, abi.VIRTIO_INPUT)
	if !ok || r.config == 0 { return {}, {}, false }
	notify := prepare(dev, r, INPUT_COUNT, true)
	if notify == 0 { return {}, {}, false }
	base := uintptr(abi.DEVICE_DMA)
	return r, {avail=base+abi.PAGE, used=base+2*abi.PAGE, data=base+3*abi.PAGE, notify=notify}, true
}

// VIRTIO_INPUT_CFG_EV_BITS. Only trust bits inside the returned bitmap.
has_input_codes :: proc "contextless" (config: uintptr, kind: u8, codes: []u16) -> bool {
	put(config, u8(0x11))
	put(config+1, kind)
	size := get(config+2, u8)
	if size > 128 { return false }
	for code in codes {
		if code/8 >= u16(size) || get(config+8+uintptr(code/8), u8)&(1<<(code%8)) == 0 { return false }
	}
	return true
}

enable_input :: proc "contextless" (r: Registers, ring: ^Input_Ring) -> bool {
	dev := cast(^abi.Device_Info)uintptr(abi.DEVICE_INFO)
	desc := cast(^[INPUT_COUNT]Input_Descriptor)uintptr(abi.DEVICE_DMA)
	for &entry, i in desc {
		entry = {dev.dma[3]+u64(i*size_of(Input_Event)), size_of(Input_Event), 2, 0}
		put(ring.avail+4+uintptr(i*2), u16(i))
	}
	barrier()
	put(ring.avail+2, u16(INPUT_COUNT))
	if !enable(r) { return false }
	put(ring.notify, u16(0))
	return true
}

// Snapshot once per turn so fresh completions cannot extend a drain.
input_pending :: proc "contextless" (ring: ^Input_Ring) -> int {
	pending := get(ring.used+2, u16)-ring.seen
	if pending > INPUT_COUNT { return -1 }
	barrier()
	return int(pending)
}

// Consume only from the caller's pending count. Copy before reposting.
take_input :: proc "contextless" (ring: ^Input_Ring) -> (Input_Event, bool) {
	slot := uintptr(ring.seen%INPUT_COUNT)
	id := get(ring.used+4+slot*8, u32)
	if id >= INPUT_COUNT || get(ring.used+8+slot*8, u32) != size_of(Input_Event) { return {}, false }
	data := ring.data+uintptr(id*size_of(Input_Event))
	event := Input_Event{get(data,u16), get(data+2,u16), get(data+4,u32)}
	put(ring.avail+4+slot*2, u16(id))
	ring.seen += 1
	barrier()
	put(ring.avail+2, ring.seen+INPUT_COUNT)
	barrier()
	put(ring.notify, u16(0))
	return event, true
}
