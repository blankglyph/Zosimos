package block

import fs "os:storage"
import "os:store"
import transport "os:virtio"

common, doorbell: uintptr
sequence: u16

virtio_start :: proc "contextless" (recovering := false) -> u64 {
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
	if !transport.reset_device(c, 200, recovering) { return 0 }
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
		put(c+36+uintptr(i*8), u32(info.dma[i]>>32))
	}
	if irq > 0 {
		put(c+26, u16(0))
		if get(c+26, u16) != 0 { return 0 }
	} else { put(dma+4096, u16(1)) }
	put(c+28, u16(1))
	put(c+20, u8(15))
	return u64(get(device+4, u32))<<32|u64(get(device, u32))
}

Descriptor :: struct { addr: u64, size: u32, flags, next: u16 }
Virtio_Result :: enum { Unresolved, Success, Device_Error }
Virtio_Issue :: #type proc "contextless" (command: Command) -> Virtio_Result
Virtio_Start :: #type proc "contextless" (recovering: bool) -> u64

// Retire each attempt independently. A device error has a matching
// completion and needs no reset. Only a read can be attempted twice.
virtio_transfer :: proc "contextless" (command: Command, sectors: u64, resets: ^int, issue: Virtio_Issue, start: Virtio_Start) -> Virtio_Result {
	retried := false
	for {
		result := issue(command)
		when #config(POWER_TEST, false) {
			if resets^ == 0 && command.op == .Flush { result = .Unresolved }
		}
		when #config(RESET_TEST, false) {
			if resets^ == 0 && command.op == .Read { result = .Unresolved }
		}
		if result == .Success { return .Success }
		if result == .Unresolved {
			if resets^ >= 2 { return .Unresolved }
			resets^ += 1
			if start(true) != sectors { return .Unresolved }
		}
		if command.op != .Read || retried { return .Device_Error }
		retried = true
	}
}

virtio_result :: proc "contextless" (head: u32, status: u8) -> Virtio_Result {
	if head != 0 { return .Unresolved }
	switch status {
	case 0: return .Success
	case 1, 2: return .Device_Error
	case: return .Unresolved
	}
}

when #config(RETRY_TEST, false) {
	// Paired diagnostic only. Ignore both completions of the first
	// data-page read after a write, through the normal poll deadline.
	retry_armed: bool
	ignored: int
}

virtio :: proc "contextless" (command: Command) -> Virtio_Result {
	return virtio_request(u32(4) if command.op == .Flush else u32(command.op), command.lba, 4096, command)
}

// GET_ID returns up to 20 bytes and a device may leave it unsupported.
virtio_identity :: proc "contextless" () {
	data^ = {}
	if virtio_request(8, 0, 20, {op=.Read}) != .Success { return }
	reported = fs.drive_identity(.Virtio, 0, (cast(^[20]u8)data)^)
}

virtio_request :: proc "contextless" (kind: u32, lba: u64, size: u32, command: Command) -> Virtio_Result {
	op := command.op
	descs := cast(^[8]Descriptor)dma
	header := dma+3*4096
	put(header, kind)
	put(header+8, lba)
	put(header+16, u8(255))
	descs[0] = {info.dma[3], 16, 1, 2 if op == .Flush else 1}
	descs[1] = {info.dma[7], size, 3 if op == .Read else 1, 2}
	descs[2] = {info.dma[3]+16, 1, 2, 0}
	avail, used := dma+4096, dma+8192
	slot := uintptr(sequence%8)
	put(avail+4+slot*2, u16(0))
	sequence += 1
	fence()
	put(avail+2, sequence)
	fence()
	put(doorbell, u16(0))
	when #config(RETRY_TEST, false) {
		if op == .Write { retry_armed = true }
		if retry_armed && op == .Read && command.lba == store.DATA*8 && ignored < 2 {
			ignored += 1
			for _ in 0..<200 { pause() }
			return .Unresolved
		}
	}
	if get(used+2, u16) != sequence { wait_device() }
	for spin in 0..<20000000 {
		if spin%100000 == 99999 { pause() }
		if get(used+2, u16) == sequence {
			fence()
			return virtio_result(get(used+4+slot*8, u32), get(header+16, u8))
		}
	}
	return .Unresolved
}
