package kernel

import "os:abi"

// As for the trusted diagnostic storage drivers, keep DMA frames out of
// circulation for the rest of this boot, even after failure or task exit.
GPU_TABLES :: abi.GPU_PAGES/len(Table)
#assert(abi.GPU_PAGES%len(Table) == 0 && GPU_TABLES <= DISPLAY_TABLES)

// Coalesce a checked set of device-visible pages in virtual mapping order.
gpu_ranges :: proc "contextless" (frames: []u64, info: ^abi.GPU_Info) -> bool {
	info.count = 0
	if len(frames) > abi.GPU_PAGES { return false }
	for frame in frames {
		if !abi.dma_reachable(abi.dma_limit(0x10501af4),frame,abi.PAGE) { return false }
		if info.count > 0 {
			prev := &info.ranges[info.count-1]
			if prev.address+u64(prev.bytes) == frame {
				prev.bytes += abi.PAGE
				continue
			}
		}
		if info.count == len(info.ranges) { return false }
		info.ranges[info.count] = {frame, abi.PAGE, 0}
		info.count += 1
	}
	return info.count != 0
}

// Admission validated every run before touching hardware. These pages
// have already left the allocator and remain pinned on uncertain exit.
gpu_backing :: proc "contextless" (pd: ^Table, frames: []u64) {
	for i in 0..<GPU_TABLES {
		pt := alloc()
		pd[DISPLAY_PD+i] = pt|BRANCH
		for &entry, j in table(pt)^ {
			frame := frames[i*len(Table)+j]
			entry = frame|BRANCH|NX
		}
	}
}

when abi.GPU_TIMING {
	timing_base: u64

	// Optional plain shared RAM, no interrupts, register BAR or DMA.
	// Restrict the first page to reads and the second to this driver.
	attach_timing :: proc "contextless" (pt: ^Table) -> bool {
		// This internal fixture has no outstanding user-space selection.
		f := pci_claim.timing
		if f == nil || !pci_current(&pci_inventory, f, f.lifetime, pci_read) { return false }
		if f.header.kind&0x7f != 0 || f.header.id != 0x11101af4 || f.header.class_revision&0xffff00ff != 0x05000001 { return false }
		addr := f.address
		reg := addr+24
		lo := f.header.bars[2]
		command := u16(pci_read(addr+4))
		if lo&7 != 4 || command&2 == 0 { return false }
		base := u64(lo&0xfffffff0) | u64(f.header.bars[3])<<32
		size := pci_bar_size(addr, reg, lo, command)
		if !abi.device_range(&physical_map,base,size) || size != 2*abi.PAGE || base < 2<<30 || base > ADDRESS-size || base%size != 0 { return false }
		for other in devices {
			if base < other.end && base+size > other.base || base < other.irq_end && base+size > other.irq_base { return false }
		}
		pci_command(addr+4, (command|0x400)&~4)
		timing_base = base
		pt[abi.GPU_TIMING_PAGE] = base|PRESENT|USER|NX
		pt[abi.GPU_TIMING_PAGE+1] = (base+abi.PAGE)|BRANCH|NX
		log("Zosimos kernel: display timing pages attached\r\n")
		return true
	}
}
