package block

import fs "os:storage"
import "os:store"

// ATA text holds two characters per word, first character in the high byte.
ata_text :: proc "contextless" (words: []u16, out: []u8) {
	for i in 0..<len(out) { out[i] = u8(words[i/2]>>(8 if i%2 == 0 else 0)) }
}

// One command at a time across all ports, always in slot 0. 4 KiB requests use
// a single PRDT entry. Each running port has its own part of the command pages.
sector_count: u32
port, lane: uintptr
port_bit: u32
use_port :: proc "contextless" (i: u32, part: int) {
	port, port_bit, lane = io+0x100+uintptr(i)*0x80, 1<<i, uintptr(part)
}
ata :: proc "contextless" (command: u8, lba: u64, count: u32) -> bool {
	p := port
	if !wait_reg(p+0x20, 0x88, 0) { return false }
	put(p+0x10, u32(0xffffffff))
	entry := dma+lane*1024
	put(entry, u32(5) | (u32(command == 0x35)<<6) | (u32(command != 0xea)<<16))
	put(entry+4, u32(0))
	put(entry+8, info.dma[2]+u64(lane)*1024)
	ct := dma+8192+lane*1024
	put(ct, u32(0x8027)|(u32(command)<<16))
	put(ct+4, u32(lba&0xffffff)|0x40000000)
	put(ct+8, u32(lba>>24))
	put(ct+12, count)
	put(ct+128, info.dma[7])
	put(ct+140, u32(511) if command == 0xec else u32(4095))
	fence()
	put(io+8, port_bit)
	put(p+0x38, u32(1))
	if get(p+0x38, u32)&1 != 0 { wait_device() }
	// A rejected command stays issued until the port stops. Leave on its error
	// bit, or this drive would use up the time of every other one.
	for spin in 0..<20000000 {
		if spin%100000 == 99999 { pause() }
		pending := get(p+0x38, u32)&1 != 0
		if get(p+0x10, u32)&0x7d800000 != 0 { return false }
		if pending { continue }
		fence()
		return get(p+0x20, u32)&1 == 0
	}
	return false
}

// Both engines must report idle before the pages can serve another port.
stop_port :: proc "contextless" () -> bool {
	p := port
	put(p+0x14, u32(0))
	put(p+0x18, get(p+0x18, u32)&~1)
	if !wait_reg(p+0x18, 1<<15, 0) { return false }
	put(p+0x18, get(p+0x18, u32)&~16)
	return wait_reg(p+0x18, 1<<14, 0)
}

start_port :: proc "contextless" (i: u32, part: int) -> u64 {
	use_port(i, part)
	p := port
	if !stop_port() { return 0 }
	list, received := info.dma[0]+u64(part)*1024, info.dma[1]+u64(part)*256
	put(p, u32(list)); put(p+4, u32(list>>32))
	put(p+8, u32(received)); put(p+12, u32(received>>32))
	put(p+0x30, u32(0xffffffff))
	put(p+0x18, u32(0x16)); put(p+0x18, u32(0x17))
	if irq > 0 {
		put(p+0x14, u32(0x40000001))
		put(io+4, u32(0x80000002))
	}
	if !ata(0xec, 0, 0) { return 0 }
	return sata_details(cast(^[256]u16)data)
}

sata_details :: proc "contextless" (words: ^[256]u16) -> u64 {
	reported = {}
	if words[83]&0x2400 != 0x2400 { return 0 }
	sector_count = 8
	if words[106]&0xd000 == 0x5000 {
		if words[117] != 2048 || words[118] != 0 { return 0 }
		sector_count = 1
	}
	serial: [20]u8
	model: [40]u8
	ata_text(words[10:20], serial[:])
	ata_text(words[27:47], model[:])
	reported = fs.drive_identity(.ATA, 0, serial, model)
	return u64(words[100])|u64(words[101])<<16|u64(words[102])<<32|u64(words[103])<<48
}

Port_Device :: enum { Empty, Disk, Other, Unknown }
port_device :: proc "contextless" (status, signature: u32) -> Port_Device {
	if status&15 == 0 || status&15 == 4 { return .Empty } // nothing there, or turned off
	if status&15 != 3 { return .Unknown }
	switch signature {
	case 0x00000101: return .Disk
	case 0xeb140101, 0xc33c0101: return .Other // optical drive, enclosure
	}
	return .Unknown // Could be a hub hiding several drives.
}

sata_transport :: proc "contextless" (words: ^[256]u16) -> u64 {
	rpm := words[217]
	return 4 if rpm == 1 else 3 if rpm >= 0x401 && rpm < 0xffff else 2
}

// Ask every attached drive which one it is. Use only unique matches. A device
// that cannot answer might be a second one, so it also stops the search.
sata_start :: proc "contextless" (grant: ^fs.Block_Grant) -> bool {
	put(io+4, u32(1<<31))
	ports := get(io+12, u32)
	for i in u32(0)..<32 {
		if ports&(1<<i) == 0 { continue }
		if u64(0x180+i*0x80) > info.bytes { return false }
		p := io+0x100+uintptr(i)*0x80
		switch port_device(get(p+0x28, u32), get(p+0x24, u32)) {
		case .Empty, .Other: continue
		case .Unknown: return false
		case .Disk:
		}
		size := start_port(i, fs.VOLUMES)
		if !stop_port() || size == 0 { return false }
		unit := Unit{child=i, sectors=size, per_block=sector_count, transport=sata_transport(cast(^[256]u16)data)}
		match_drive(volumes[:], grant.volumes[:], reported, unit)
		offer_drive(reported, unit)
	}
	next: for &v, i in volumes {
		if v.state != .Found { continue }
		for other in volumes[:i] {
			if other.state == .Found && other.unit.child == v.unit.child { v.unit.lane = other.unit.lane; continue next }
		}
		v.unit.lane = i
		if start_port(v.unit.child, i) != v.unit.sectors || !fs.same_drive(grant.volumes[i].drive, reported) { return false }
	}
	return true
}
sata :: proc "contextless" (command: Command) -> bool {
	use_port(current.child, current.lane)
	if command.op == .Flush { return ata(0xea, 0, 0) }
	return ata(0x35 if command.op == .Write else 0x25, command.lba, command.count)
}

// NVMe queue pairs 0 (admin) and 1 (I/O), single outstanding command.
// Completion phase flips when consuming the last entry in a ring.
Queue :: struct { tail, head: u32, phase, cid: u16 }
queues: [2]Queue
settled: bool // the last command has completed, even if it failed
stride: uintptr
nvme_command :: proc "contextless" (cid: u16, opcode, ns: u32, ptr: u64, a, b, c: u32) -> [16]u32 {
	cmd: [16]u32
	cmd[0] = opcode|u32(cid)<<16
	cmd[1] = ns
	cmd[6], cmd[7] = u32(ptr), u32(ptr>>32)
	cmd[10], cmd[11], cmd[12] = a, b, c
	return cmd
}

submit_nvme :: proc "contextless" (q: int, opcode, ns: u32, ptr: u64, a, b, c: u32) -> bool {
	queue := &queues[q]
	settled = false
	sq := dma+uintptr(q*8192)+uintptr(queue.tail)*64
	cq := dma+uintptr(q*8192)+4096+uintptr(queue.head)*16
	cmd := cast(^[16]u32)sq
	queue.cid += 1
	cmd^ = nvme_command(queue.cid, opcode, ns, ptr, a, b, c)
	fence()
	queue.tail = (queue.tail+1)%8
	bell := io+4096+uintptr(2*q)*stride
	put(bell, queue.tail)
	if q != 0 && get(cq+14, u16)&1 != queue.phase { wait_device() }
	for spin in 0..<20000000 {
		if spin%100000 == 99999 { pause() }
		status := get(cq+14, u16)
		if status&1 != queue.phase { continue }
		fence()
		if get(cq+12, u16) != queue.cid { return false }
		settled = true
		queue.head = (queue.head+1)%8
		if queue.head == 0 { queue.phase ~= 1 }
		put(bell+stride, queue.head)
		return status>>1 == 0
	}
	return false
}
// Identify Namespace selects a zero-based format. The upper two
// index bits are above the metadata placement bit in FLBAS.
nvme_sectors_per_block :: proc "contextless" (ns: ^[4096]u8) -> u32 {
	format := int(ns[26]&15 | (ns[26]&0x60)>>1)
	if ns[26]&0x80 != 0 || ns[25] > 63 || format > int(ns[25]) || ns[29]&7 != 0 { return 0 }
	at := 128+4*format
	if ns[at] != 0 || ns[at+1] != 0 { return 0 }
	switch ns[at+2] {
	case 9: return 8
	case 12: return 1
	}
	return 0
}

// The 16-byte identifier if the namespace has one, otherwise the 8-byte one.
nvme_unique :: proc "contextless" (ns: ^store.Page) -> [16]u8 {
	id := (cast(^[16]u8)&ns[104])^
	if id == {} { copy(id[:8], ns[120:128]) }
	return id
}

NAMESPACES :: fs.OFFERS // the ones looked at for a person to choose from
nvme_serial: [20]u8
nvme_model: [40]u8

// The controller holds the serial. A namespace may add its own identifier.
nvme_controller :: proc "contextless" () -> bool {
	if !submit_nvme(0, 6, 0, info.dma[7], 1, 0, 0) { return false }
	nvme_serial, nvme_model = (cast(^[20]u8)&data[4])^, (cast(^[40]u8)&data[24])^
	return true
}

// Allocated numbers may be inactive. Those have no sectors.
nvme_namespace :: proc "contextless" (number: u32) -> (unit: Unit, answered: bool) {
	if !submit_nvme(0, 6, number, info.dma[7], 0, 0, 0) { return {}, false }
	reported = fs.drive_identity(.NVMe, number, nvme_serial, nvme_model, nvme_unique(data))
	return {child=number, sectors=get(uintptr(data), u64), per_block=nvme_sectors_per_block(data), transport=5}, true
}

nvme_start :: proc "contextless" (grant: ^fs.Block_Grant) -> bool {
	stride = uintptr(4)<<(get(io+4, u32)&15)
	if 4096+stride*4 > uintptr(info.bytes) || get(io, u16) < 7 { return false }
	put(io+0x14, u32(0))
	if !wait_reg(io+0x1c, 1, 0) { return false }
	put(io+0x24, u32(0x00070007))
	put(io+0x28, info.dma[0]); put(io+0x30, info.dma[1])
	put(io+0x14, u32(0x00460001))
	if !wait_reg(io+0x1c, 3, 1) { return false }
	queues[0].phase, queues[1].phase = 1, 1
	if !nvme_controller() { return false }
	last := (cast(^u32)&data[516])^
	for &v, i in volumes {
		expected := grant.volumes[i].drive
		// A launcher assigns its serial to one drive, the controller's first.
		number: u32
		#partial switch expected.kind {
		case .NVMe: number = expected.child
		case .Assigned: number = 1
		}
		if number == 0 || number > last { continue }
		unit, answered := nvme_namespace(number)
		if !answered { return false }
		if unit.sectors == 0 || !fs.same_drive(expected, reported) { continue }
		v.unit = unit
		v.state = .Found if unit.per_block != 0 else .Refused
		if number > NAMESPACES { offer_drive(reported, unit) }
	}
	for number in u32(1)..=min(last, NAMESPACES) {
		unit, answered := nvme_namespace(number)
		if !answered { return false }
		if unit.sectors != 0 { offer_drive(reported, unit) }
	}
	return submit_nvme(0, 5, 0, info.dma[3], 0x70001, 3 if irq > 0 else 1, 0) &&
	       submit_nvme(0, 1, 0, info.dma[2], 0x70001, 0x10001, 0)
}
// One 4 KiB block spans one or eight logical sectors. CDW10 and CDW11
// hold the starting LBA, and CDW12 holds the zero-based sector count.
nvme_words :: proc "contextless" (lba: u64, count: u32) -> [3]u32 {
	return {u32(lba), u32(lba>>32), count-1}
}

nvme :: proc "contextless" (command: Command) -> bool {
	if command.op == .Flush { return submit_nvme(1, 0, current.child, 0, 0, 0, 0) }
	words := nvme_words(command.lba, command.count)
	return submit_nvme(1, 1 if command.op == .Write else 2, current.child, info.dma[7], words[0], words[1], words[2])
}
