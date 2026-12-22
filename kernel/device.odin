package kernel

import "os:abi"
import "base:intrinsics"

foreign {
	pci_read :: proc "c" (address: u32) -> u32 ---
	pci_write :: proc "c" (address, value: u32) ---
	pci_command :: proc "c" (address: u32, value: u16) ---
}

// Restricted QEMU profile. Only these explicit bus 0 slots are provisioned.
// The separate boot device is never eligible. Never recycle device pages
// after exit while a bus master might still have an outstanding operation.
Device :: struct {
	member: ^PCI_Member,
	lifetime: abi.PCI_Lifetime,
	info, exchange: u64,
	base, end: u64,
	irq_reg, irq_enable: u32,
	pending: bool,
}
GPU_INDEX :: 4
DEVICE_SLOTS := [GPU_INDEX+2]u64{5, 6, 7, abi.KEYBOARD_SLOT, abi.GPU_SLOT, abi.POINTER_SLOT}
devices: [len(DEVICE_SLOTS)]Device

device_index :: proc "contextless" (slot: u64) -> int {
	// The GPU shares interrupt routing, never the disk exchange path.
	for n, i in DEVICE_SLOTS { if i != GPU_INDEX && n == slot { return i } }
	return -1
}

// Input functions share a Virtio ID. Pin each diagnostic grant to
// the expected PCI class before mapping it. Drivers also check event bits.
input_class :: proc "contextless" (slot: u64, class: u32) -> bool {
	if slot == abi.KEYBOARD_SLOT { return class == 0x0900 }
	return slot == abi.POINTER_SLOT && (class == 0x0902 || class == 0x0980)
}

// Probe only a known, idle PCI function. Restore the BAR before decoding it again.
pci_bar_size :: proc "contextless" (addr, reg, lo: u32, command: u16) -> u64 {
	pci_command(addr+4, command&~6)
	pci_write(reg, 0xffffffff)
	mask := pci_read(reg)&0xfffffff0
	pci_write(reg, lo)
	pci_command(addr+4, command)
	return u64(~mask)+1
}

device_current :: proc "contextless" (dev: ^Device) -> bool {
	return dev.member != nil && dev.member.driver != nil &&
	       pci_current(&pci_inventory, dev.member.function, dev.lifetime, pci_read)
}

// A queued vector may arrive after the route was disabled. No bus reads
// or group walk on the interrupt path.
device_signal :: proc "contextless" (dev: ^Device) {
	if dev.irq_reg != 0 && dev.member != nil && dev.member.driver != nil && !dev.member.function.retired {
		dev.pending = true
	}
}

attach :: proc "contextless" (caller, child: ^Task, slot, source: u64, expected: abi.PCI_Lifetime) -> int {
	if caller != pci_claim.owner { return abi.DENIED }
	when #config(TRACE_PCI, false) {
		if slot == abi.POINTER_SLOT && source == 0 {
			log("PCI pointer requested\r\n")
			when #config(PCI_CHANGE_SLOT, 0) != 0 { pci_simulate_replacement() }
		}
	}
	pde := &table(child.space.user_pd)[(abi.DEVICE_BASE-abi.USER_BASE)>>21]
	if source != 0 {
		// The provider gets no membership, IRQ or direct hardware role.
		if slot < 5 || slot > 7 || pci_claim.slots[abi.BOOT_DISPLAY_SLOT].driver == child { return abi.DENIED }
		dev := &devices[device_index(slot)]
		driver := lookup(caller, source)
		if driver.kind != .Control || dev.member == nil || driver.target != dev.member.driver ||
		   expected != dev.lifetime || !device_current(dev) { return abi.DENIED }
		if pde^ != 0 { return abi.BUSY }
		pt := private_frame(&child.space)
		if pt == 0 { return abi.NO_SPACE }
		pde^=pt|BRANCH
		table(pt)[33] = dev.exchange|BRANCH|NX
		return 0
	}
	member, rc := pci_direct_member(&pci_claim, caller, child, slot, expected)
	if rc != 0 { return rc }
	if pde^ != 0 { return abi.BUSY }
	if !pci_current(&pci_inventory, member.function, expected, pci_read) { return abi.NOT_FOUND }
	switch slot {
	case abi.GPU_SLOT: rc = attach_gpu(child, member)
	case abi.BOOT_DISPLAY_SLOT: rc = attach_display(child, member.function)
	case: rc = attach_device(slot, member, pde)
	}
	if rc == 0 { member.driver = child }
	return rc
}

attach_device :: proc "contextless" (slot: u64, member: ^PCI_Member, pde: ^u64) -> int {
	index := device_index(slot)
	if index < 0 { return abi.INVALID }
	dev := &devices[index]
	if free_count-held_frames < 11 { return abi.NO_SPACE }
	f := member.function
	addr, id := f.address, f.header.id
	input := id == abi.VIRTIO_INPUT
	bar: u32
	switch id {
	case 0x10421af4, abi.VIRTIO_INPUT: bar = 4
	case 0x29228086: bar = 5 // QEMU ICH9 AHCI
	case 0x00101b36: bar = 0 // QEMU NVMe
	case: return abi.NOT_FOUND
	}
	reg := addr+16+bar*4
	lo := f.header.bars[bar]
	if lo&1 != 0 || lo&6 == 2 || lo&6 == 6 { return abi.INVALID }
	base := u64(lo&0xfffffff0)
	if lo&4 != 0 {
		if bar == 5 { return abi.INVALID }
		base |= u64(f.header.bars[bar+1])<<32
	}
	command := u16(pci_read(addr+4))
	size := pci_bar_size(addr, reg, lo, command)
	if size < 4096 || size > 65536 || size&(size-1) != 0 || base < abi.RAM_LIMIT ||
	   base > ADDRESS-size || base%size != 0 { return abi.INVALID }
	if input && size != 0x4000 { return abi.NOT_FOUND }
	for other in devices {
		if base < other.end && base+size > other.base { return abi.DENIED }
	}
	when abi.GPU_TIMING {
		if timing_base != 0 && base < timing_base+2*abi.PAGE && base+size > timing_base { return abi.DENIED }
	}
	pt := alloc()
	pde^=pt|BRANCH
	dev^={member = member, lifetime = f.lifetime, info = alloc(), base = base, end = base+size}
	if !input { dev.exchange = alloc() }
	info := cast(^abi.Device_Info)uintptr(dev.info)
	info.bar, info.bytes = u64(bar), size
	for &word, i in info.config { word = pci_read(addr+u32(i*4)) }
	if id == 0x00101b36 { size = min(size, u64(8192)); info.bytes = size } // Exclude MSI-X table.
	for i: u64 = 0; i < size/4096; i += 1 { table(pt)[i] = (base+i*4096)|BRANCH|NX|0x18 }
	for &frame, i in info.dma {
		frame = alloc()
		table(pt)[16+i] = frame|BRANCH|NX
	}
	table(pt)[32] = dev.info|PRESENT|USER|NX
	if !input { table(pt)[33] = dev.exchange|BRANCH|NX }
	pci_command(addr+4, command|0x406)
	return 0
}

detach :: proc "contextless" (task: ^Task) {
	for &dev, i in devices {
		if dev.member == nil || dev.member.driver != task { continue }
		disable_irq(&dev)
		if device_current(&dev) {
			addr := dev.member.function.address+4
			pci_command(addr, u16(pci_read(addr))&~6)
		} else {
			log("Zosimos kernel: PCI path changed, grant retired\r\n")
		}
		when #config(TRACE_PCI, false) {
			if DEVICE_SLOTS[i] == abi.POINTER_SLOT { log("PCI pointer detached\r\n") }
		}
		if i == GPU_INDEX { log("Zosimos kernel: trusted virtio GPU detached\r\n") }
	}
	pci_drop_driver(&pci_claim, task)
}

// Route one MSI-X vector per virtio or NVMe function, or an AHCI MSI.
// The kernel owns the PCI interrupt configuration and table mappings.
disable_irq :: proc "contextless" (d: ^Device) {
	if d.irq_reg != 0 {
		if device_current(d) {
			pci_write(d.irq_reg, pci_read(d.irq_reg)&~d.irq_enable)
		}
		d.irq_reg = 0
		d.pending = false
	}
}

acquire_irq :: proc "contextless" (task: ^Task) -> int {
	if ticks_per_slice == 0 { return abi.NOT_FOUND }
	for &dev, i in devices {
		if dev.member == nil || dev.member.driver != task { continue }
		if i == GPU_INDEX && !abi.GPU_GRID { return abi.NOT_FOUND }
		if dev.irq_reg != 0 { return abi.BUSY }
		slot := empty_slot(task)
		if slot < 0 { return slot }
		if !device_current(&dev) { return abi.NOT_FOUND }
		base := dev.member.function.address
		at := pci_read(base+52)&255
		vector := u32(48+i)
		for _ in 0..<48 {
			if at < 64 || at > 244 || at%4 != 0 { break }
			reg := base+at
			cap := pci_read(reg)
			if cap&255 == 0x11 {
				table_reg := pci_read(reg+4)
				bar := table_reg&7
				if bar > 5 { return abi.INVALID }
				lo := dev.member.function.header.bars[bar]
				addr := u64(lo&0xfffffff0)
				if lo&1 != 0 || bar == 5 && lo&4 != 0 { return abi.INVALID }
				if lo&4 != 0 { addr |= u64(dev.member.function.header.bars[bar+1])<<32 }
				addr += u64(table_reg&~7)
				if addr < abi.RAM_LIMIT || addr > ADDRESS || addr%4096 > 4080 { return abi.INVALID }
				// One supervisor-only mapping per device.
				pde := &table(kernel_pd)[385+i]
				if pde^ == 0 {
					if free_count <= held_frames { return abi.NO_SPACE }
					pde^=alloc()|PRESENT|WRITABLE
				}
				table(pde^&ADDRESS)[0] = (addr&ADDRESS)|PRESENT|WRITABLE|NX|0x18
				va := (u64(385+i)<<21)+addr%4096
				flush_page(va)
				entry := cast(^[4]u32)uintptr(va)
				intrinsics.volatile_store(&entry[3], u32(1))
				intrinsics.volatile_store(&entry[0], u32(0xfee00000))
				intrinsics.volatile_store(&entry[1], u32(0))
				intrinsics.volatile_store(&entry[2], vector)
				intrinsics.volatile_store(&entry[3], u32(0))
				dev.irq_enable = 1<<31
				pci_write(reg, (cap&~u32(1<<30))|dev.irq_enable)
			} else if cap&255 == 5 && dev.member.function.header.id == 0x29228086 && at <= 240 {
				pci_write(reg+4, 0xfee00000)
				data := reg+8
				if cap&(1<<23) != 0 {
					pci_write(data, 0)
					data += 4
				}
				pci_write(data, vector)
				dev.irq_enable = 1<<16
				pci_write(reg, (cap&~u32(7<<20))|dev.irq_enable)
			} else {
				at = (cap>>8)&255
				continue
			}
			dev.irq_reg = reg
			task.caps[slot] = Cap{kind = .Device_IRQ, op = u64(i)}
			return handle_at(task, u64(slot))
		}
	}
	return abi.NOT_FOUND
}
