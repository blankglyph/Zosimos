package block

// AHCI port 0, slot 0. 4 KiB requests use a single PRDT entry.
sector_count: u32
ata :: proc "contextless" (command: u8, lba: u64, count: u32) -> bool {
	p := io+0x100
	if !wait_reg(p+0x20, 0x88, 0) { return false }
	put(p+0x10, u32(0xffffffff))
	put(dma, u32(5) | (u32(command == 0x35)<<6) | (u32(command != 0xea)<<16))
	put(dma+4, u32(0))
	put(dma+8, info.dma[2])
	ct := dma+8192
	put(ct, u32(0x8027)|(u32(command)<<16))
	put(ct+4, u32(lba&0xffffff)|0x40000000)
	put(ct+8, u32(lba>>24))
	put(ct+12, count)
	put(ct+128, info.dma[7])
	put(ct+140, u32(511) if command == 0xec else u32(4095))
	fence()
	put(io+8, u32(1))
	put(p+0x38, u32(1))
	if get(p+0x38, u32)&1 != 0 { wait_device() }
	if !wait_reg(p+0x38, 1, 0) { return false }
	fence()
	return get(p+0x10, u32)&0x7d800000 == 0 && get(p+0x20, u32)&1 == 0
}
sata_start :: proc "contextless" () -> u64 {
	put(io+4, u32(1<<31))
	if get(io+12, u32)&1 == 0 { return 0 }
	p := io+0x100
	if get(p+0x28, u32)&15 != 3 { return 0 }
	put(p+0x18, get(p+0x18, u32)&~1)
	if !wait_reg(p+0x18, 1<<15, 0) { return 0 }
	put(p+0x18, get(p+0x18, u32)&~16)
	if !wait_reg(p+0x18, 1<<14, 0) { return 0 }
	put(p, u32(info.dma[0])); put(p+4, u32(info.dma[0]>>32))
	put(p+8, u32(info.dma[1])); put(p+12, u32(info.dma[1]>>32))
	put(p+0x30, u32(0xffffffff))
	put(p+0x18, u32(0x16)); put(p+0x18, u32(0x17))
	if irq > 0 {
		put(p+0x14, u32(0x40000001))
		put(io+4, u32(0x80000002))
	}
	if !ata(0xec, 0, 0) { return 0 }
	words := cast(^[256]u16)data
	if words[83]&0x2400 != 0x2400 { return 0 }
	sector_count = 8
	if words[106]&0xd000 == 0x5000 {
		if words[117] != 2048 || words[118] != 0 { return 0 }
		sector_count = 1
	}
	return get(uintptr(data)+200, u64)
}
sata :: proc "contextless" (command: Command) -> bool {
	if command.op == .Flush { return ata(0xea, 0, 0) }
	return ata(0x35 if command.op == .Write else 0x25, command.lba, command.count)
}

// NVMe queue pairs 0 (admin) and 1 (I/O), single outstanding command.
// Completion phase flips when consuming the last entry in a ring.
Queue :: struct { tail, head: u32, phase, cid: u16 }
queues: [2]Queue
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
		if get(cq+12, u16) != queue.cid || status>>1 != 0 { return false }
		queue.head = (queue.head+1)%8
		if queue.head == 0 { queue.phase ~= 1 }
		put(bell+stride, queue.head)
		return true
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

nvme_start :: proc "contextless" () -> u64 {
	stride = uintptr(4)<<(get(io+4, u32)&15)
	if 4096+stride*4 > uintptr(info.bytes) || get(io, u16) < 7 { return 0 }
	put(io+0x14, u32(0))
	if !wait_reg(io+0x1c, 1, 0) { return 0 }
	put(io+0x24, u32(0x00070007))
	put(io+0x28, info.dma[0]); put(io+0x30, info.dma[1])
	put(io+0x14, u32(0x00460001))
	if !wait_reg(io+0x1c, 3, 1) { return 0 }
	queues[0].phase, queues[1].phase = 1, 1
	if !submit_nvme(0, 6, 1, info.dma[7], 0, 0, 0) { return 0 }
	size := get(uintptr(data), u64)
	sector_count = nvme_sectors_per_block(data)
	if sector_count == 0 { return 0 }
	if !submit_nvme(0, 5, 0, info.dma[3], 0x70001, 3 if irq > 0 else 1, 0) ||
	   !submit_nvme(0, 1, 0, info.dma[2], 0x70001, 0x10001, 0) { return 0 }
	return size
}
// One 4 KiB block spans one or eight logical sectors. CDW10 and CDW11
// hold the starting LBA, and CDW12 holds the zero-based sector count.
nvme_words :: proc "contextless" (lba: u64, count: u32) -> [3]u32 {
	return {u32(lba), u32(lba>>32), count-1}
}

nvme :: proc "contextless" (command: Command) -> bool {
	if command.op == .Flush { return submit_nvme(1, 0, 1, 0, 0, 0, 0) }
	words := nvme_words(command.lba, command.count)
	return submit_nvme(1, 1 if command.op == .Write else 2, 1, info.dma[7], words[0], words[1], words[2])
}
