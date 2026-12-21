package block

import "os:store"

common, doorbell: uintptr
sequence: u16

virtio_start :: proc "contextless" () -> u64 {
	cfg := cast(^[256]u8)&info.config
	at := int(cfg[52])
	device: uintptr
	for _ in 0..<48 {
		if at == 0 { break }
		if at < 64 || at > 240 || at%4 != 0 { return 0 }
		if cfg[at] == 9 && cfg[at+4] == u8(info.bar) && cfg[at+2] >= 16 {
			offset, size := u64(info.config[at/4+2]), u64(info.config[at/4+3])
			if offset+size > info.bytes { return 0 }
			switch cfg[at+3] {
			case 1: if size >= 56 { common = io+uintptr(offset) }
			case 2: if size >= 2 { doorbell = io+uintptr(offset) }
			case 4: if size >= 8 { device = io+uintptr(offset) }
			}
		}
		at = int(cfg[at+1])
	}
	if at != 0 || common == 0 || doorbell == 0 || device == 0 { return 0 }
	c := common
	put(c+20, u8(0))
	// Never reuse ring pages until the device has acknowledged reset.
	for i in 0..<200 {
		if get(c+20, u8) == 0 { break }
		pause()
	}
	if get(c+20, u8) != 0 { return 0 }
	sequence = 0
	(cast(^[3]store.Page)dma)^ = {}
	fence()
	put(c+20, u8(3))
	put(c, u32(0))
	features := get(c+4, u32)
	// Require FLUSH and VERSION_1. Reject read-only volumes.
	if features&0x220 != 0x200 { return 0 }
	put(c, u32(1))
	if get(c+4, u32)&1 == 0 { return 0 }
	put(c+8, u32(0)); put(c+12, u32(512))
	put(c+8, u32(1)); put(c+12, u32(1))
	put(c+20, u8(11))
	if get(c+20, u8) != 11 { return 0 }
	put(c+22, u16(0))
	if get(c+24, u16) < 8 || get(c+30, u16) != 0 { return 0 }
	put(c+24, u16(8))
	for i in 0..<3 {
		put(c+32+uintptr(i*8), u32(info.dma[i]))
		put(c+36+uintptr(i*8), u32(0))
	}
	if irq > 0 {
		put(c+26, u16(0))
		if get(c+26, u16) != 0 { return 0 }
	} else { put(dma+4096, u16(1)) }
	put(c+28, u16(1))
	put(c+20, u8(15))
	return (u64(get(device+4, u32))<<32|u64(get(device, u32)))/8
}

Descriptor :: struct { addr: u64, size: u32, flags, next: u16 }
virtio :: proc "contextless" (op: store.Operation, index: u64) -> bool {
	descs := cast(^[8]Descriptor)dma
	header := dma+3*4096
	put(header, u32(4) if op == .Flush else u32(op))
	put(header+8, index*8)
	put(header+16, u8(255))
	descs[0] = {info.dma[3], 16, 1, 2 if op == .Flush else 1}
	descs[1] = {info.dma[7], 4096, 3 if op == .Read else 1, 2}
	descs[2] = {info.dma[3]+16, 1, 2, 0}
	avail, used := dma+4096, dma+8192
	slot := uintptr(sequence%8)
	put(avail+4+slot*2, u16(0))
	sequence += 1
	fence()
	put(avail+2, sequence)
	fence()
	put(doorbell, u16(0))
	if get(used+2, u16) != sequence { wait_device() }
	for spin in 0..<20000000 {
		if spin%100000 == 99999 { pause() }
		if get(used+2, u16) == sequence {
			fence()
			return get(used+4+slot*8, u32) == 0 && get(header+16, u8) == 0
		}
	}
	return false
}
