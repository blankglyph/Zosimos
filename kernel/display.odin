package kernel

import "os:abi"

boot_display: abi.Framebuffer
display_owner: ^Task
DISPLAY_PD :: (abi.DISPLAY_BASE-abi.USER_BASE)>>21
DISPLAY_TABLES :: abi.DISPLAY_LIMIT>>21
#assert(abi.DISPLAY_BASE%(2<<20) == 0 && DISPLAY_PD+DISPLAY_TABLES <= len(Table))

// A firmware pointer alone is never authority to expose physical pages.
// Match the dedicated 64 MiB pixel BAR of the 2 GiB Q35 fixture. BAR2
// contains control registers and is never mapped. Include pitch padding.
display_pages :: proc "contextless" (fb: abi.Framebuffer, bar: u32, size: u64) -> int {
	if !abi.valid_framebuffer(fb) || size != abi.DISPLAY_LIMIT || bar&15 != 8 ||
	   fb.base != u64(bar&0xfffffff0) || fb.base%size != 0 || fb.base < 2<<30 ||
	   fb.base+size > 0xfec00000 || fb.bytes > size { return 0 }
	bytes := u64(fb.stride)*u64(fb.height)*4
	return int((bytes+abi.PAGE-1)/abi.PAGE)
}

attach_display :: proc "contextless" (child: ^Task, expected: abi.PCI_Lifetime) -> int {
	if display_owner != nil || devices[GPU_INDEX].info != 0 { return abi.BUSY }
	f := pci_root_function(abi.BOOT_DISPLAY_SLOT, expected)
	if boot_display == {} || f == nil || f.header.id != 0x11111234 || f.header.class_revision>>16 != 0x0380 {
		return abi.NOT_FOUND
	}
	addr := f.address
	bar := f.header.bars[0]
	command := u16(pci_read(addr+4))
	if command&2 == 0 || bar&15 != 8 { return abi.NOT_FOUND }
	size := pci_bar_size(addr, addr+16, bar, command)
	pages := display_pages(boot_display, bar, size)
	if pages == 0 { return abi.NOT_FOUND }
	count := (pages+len(Table)-1)/len(Table)
	pd := table(child.space.user_pd)
	if available_frames(&child.space) < count+abi.STACK_PAGES+2 { return abi.NO_SPACE }
	for i in 0..<count {
		if pd[DISPLAY_PD+i] != 0 { return abi.BUSY }
	}
	for i in 0..<count {
		pt := private_frame(&child.space)
		pd[DISPLAY_PD+i] = pt|BRANCH
		first := i*len(Table)
		for j in 0..<min(len(Table), pages-first) {
			frame := boot_display.base+u64(first+j)*abi.PAGE
			table(pt)[j] = frame|BRANCH|NX|0x18 // Uncached, non-executable.
		}
	}
	display_owner = child
	log("Zosimos kernel: boot display attached\r\n")
	return 0
}
