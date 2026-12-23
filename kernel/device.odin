package kernel

import "os:abi"
import "base:intrinsics"

foreign {
	pci_read :: proc "c" (address: u32) -> u32 ---
	pci_write :: proc "c" (address, value: u32) ---
	pci_command :: proc "c" (address: u32, value: u16) ---
}

// Restricted QEMU profile. Indices are logical roles in the paired kit.
// The separate boot device is never eligible. Never recycle device pages
// after exit while a bus master might still have an outstanding operation.
Device :: struct {
	member: ^PCI_Member,
	lifetime: abi.PCI_Lifetime,
	info, exchange: u64,
	base, end: u64,
	route: PCI_Route,
	irq_base, irq_end, irq_page: u64,
	active: bool,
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
	when abi.OFFLINE_KIT {
		if slot == PAIRED_DISK && (paired_origin == nil ||
		   !pci_current(&pci_inventory, paired_origin, paired_origin.lifetime, pci_read)) { return abi.DENIED }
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
	case abi.BOOT_DISPLAY_SLOT: rc = attach_display(child, member.function)
	case: rc = attach_device(child, slot, member, pde)
	}
	if rc == 0 { member.driver = child }
	return rc
}

attach_device :: proc "contextless" (child: ^Task, slot: u64, member: ^PCI_Member, pde: ^u64) -> int {
	gpu := slot == abi.GPU_SLOT
	index := GPU_INDEX if gpu else device_index(slot)
	if index < 0 { return abi.INVALID }
	f := member.function
	addr, id := f.address, f.header.id
	input := id == abi.VIRTIO_INPUT
	storage := !input && !gpu
	bar: u32
	switch id {
	case 0x10421af4, abi.VIRTIO_INPUT, 0x10501af4: bar = 4
	case 0x29228086: bar = 5
	case 0x00101b36: bar = 0
	case: return abi.NOT_FOUND
	}
	pd := table(child.space.user_pd)
	pages := len(abi.Device_Info{}.dma)
	cost := 2+pages // Driver page table and read-only grant.
	if storage { cost += 1 }
	if gpu {
		if pci_claim.slots[abi.BOOT_DISPLAY_SLOT].driver != nil { return abi.BUSY }
		for i in 0..<GPU_TABLES { if pd[DISPLAY_PD+i] != 0 { return abi.BUSY } }
		pages += abi.GPU_PAGES
		cost += abi.GPU_PAGES+GPU_TABLES
	}
	// Check all known costs before even the fixture's reversible BAR
	// sizing. The launch stack comes from the child's own budget if held.
	available := free_count-held_frames
	if child.space.reservation == nil { available -= abi.STACK_PAGES+2 }
	else if available_frames(&child.space) < abi.STACK_PAGES+2 { return abi.NO_SPACE }
	route, status := pci_route(f, pci_read)
	if status != 0 { return status }
	irq := irq_slot(child)
	can_route := ticks_per_slice != 0 && (!gpu || abi.GPU_GRID)
	when #config(PCI_RESOURCE_TEST, false) {
		if slot == abi.POINTER_SLOT { available = cost } // No room for the supervisor table.
	}
	use_irq, rc := pci_budget(available, cost, route, can_route, input || gpu && abi.GPU_GRID, irq)
	if rc != 0 {
		when #config(TRACE_PCI, false) {
			if slot == abi.POINTER_SLOT && rc == abi.NO_SPACE { log("PCI pointer budget refused\r\n") }
		}
		return rc
	}
	if use_irq && route.control&255 == 0x11 && table(kernel_pd)[385+index] != 0 { return abi.BUSY }
	base, valid := pci_memory_bar(f, bar)
	if !valid { return abi.INVALID }
	command := u16(pci_read(addr+4))
	if gpu && (f.header.bars[bar]&7 != 4 || command&2 == 0 || base < 2<<30) { return abi.INVALID }
	reg := addr+16+bar*4
	size := pci_bar_size(addr, reg, f.header.bars[bar], command)
	if !pci_range_free(base, size, devices[:]) { return abi.DENIED }
	when abi.OFFLINE_KIT {
		if !paired_mapping(&pci_inventory, f, bar, base, size) { return abi.DENIED }
	}
	exposed := size
	switch id {
	case 0x00101b36:
		if size < 8192 { return abi.INVALID }
		exposed = 8192
	case 0x29228086:
		if size != abi.PAGE { return abi.INVALID }
	case:
		if size != 0x4000 { return abi.INVALID }
	}
	d := Device{member=member, lifetime=f.lifetime, base=base, end=base+size, route=route}
	// Keep the entire MSI-X table and pending bits outside user mappings
	// even for a polling driver. The fixture uses a single BAR for both.
	if route.control&255 == 0x11 {
		b := route.table_desc&7
		if b == bar {
			if !msix_regions(route, size, exposed) { return abi.INVALID }
			d.irq_base, d.irq_end = base, base+size
		} else {
			t, ok := pci_memory_bar(f, b)
			if !ok { return abi.INVALID }
			n := pci_bar_size(addr, addr+16+4*b, f.header.bars[b], command)
			if !pci_range_free(t, n, devices[:]) || t < base+size && base < t+n ||
			   !msix_regions(route, n, 0) { return abi.DENIED }
			when abi.OFFLINE_KIT {
				if !paired_mapping(&pci_inventory, f, b, t, n) { return abi.DENIED }
			}
			d.irq_base, d.irq_end = t, t+n
		}
	}
	if !pci_current(&pci_inventory, f, d.lifetime, pci_read) { return abi.NOT_FOUND }
	if gpu {
		d.info = gpu_backing(pd)
		if d.info == 0 { return abi.NO_SPACE }
	} else { d.info = alloc() }
	// All remaining allocations fit. Nothing can consume another
	// reservation, and no allocation is left for the driver to race.
	pt := alloc()
	pde^=pt|BRANCH
	if storage { d.exchange = alloc() }
	info := cast(^abi.Device_Info)uintptr(d.info)
	info.bar, info.bytes = u64(bar), exposed
	for &word, i in info.config { word = pci_read(addr+u32(i*4)) }
	for i: u64 = 0; i < exposed/abi.PAGE; i += 1 { table(pt)[i] = (base+i*abi.PAGE)|BRANCH|NX|0x18 }
	for &frame, i in info.dma {
		frame = alloc()
		table(pt)[16+i] = frame|BRANCH|NX
	}
	table(pt)[32] = d.info|PRESENT|USER|NX
	if storage { table(pt)[33] = d.exchange|BRANCH|NX }
	if use_irq {
		child.irq_slot = irq
		if d.irq_base != 0 { d.irq_page = alloc() }
	}
	(cast(^abi.PCI_Lifetime)uintptr(d.info+abi.PCI_LIFETIME_OFFSET))^ = d.lifetime
	resource_offer(&d)^ = {abi.PCI_RESOURCE_VERSION, u64(pages), u64(use_irq)}
	devices[index] = d
	pci_command(addr+4, (command|0x402)&~4)
	if gpu {
		when abi.GPU_TIMING {
			if attach_timing(table(pt)) { (cast(^abi.GPU_Info)info).version = abi.GPU_TIMING_VERSION }
		}
		log("Zosimos kernel: trusted virtio GPU attached\r\n")
	}
	when #config(TRACE_PCI, false) {
		if slot == abi.POINTER_SLOT { log("PCI pointer prepared\r\n") }
	}
	return 0
}

detach :: proc "contextless" (task: ^Task) {
	for &dev, i in devices {
		if dev.member == nil || dev.member.driver != task { continue }
		disable_irq(&dev)
		// A supervisor-only table never installed in the kernel is safe
		// to release even though the device's DMA frames stay quarantined.
		if dev.irq_page != 0 {
			release(dev.irq_page)
			dev.irq_page = 0
		}
		task.irq_slot = 0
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
		if device_current(d) && pci_route_current(&pci_inventory, d, pci_read) {
			d.route.control &~= d.irq_enable
			pci_write(d.irq_reg, d.route.control)
		}
		d.irq_reg = 0
		d.pending = false
	}
}

// Bind the supplied shape to the caller's prepared grant. The driver
// cannot name a different function, interrupt route or DMA address.
activate_device :: proc "contextless" (task: ^Task, bar, bytes, pages, vectors: u64) -> int {
	for &d, i in devices {
		if d.member == nil || d.member.driver != task { continue }
		if d.active { return abi.BUSY }
		info := cast(^abi.Device_Info)uintptr(d.info)
		if !activation_matches(info, resource_offer(&d)^, bar, bytes, pages, vectors) { return abi.DENIED }
		if !device_current(&d) { return abi.NOT_FOUND }
		f := d.member.function
		if !pci_route_current(&pci_inventory, &d, pci_read) { return abi.NOT_FOUND }
		command := u16(pci_read(f.address+4))
		if command&0x406 != 0x402 { return abi.DENIED }
		handle := 0
		if vectors != 0 {
			if task.irq_slot == 0 { return abi.DENIED }
			handle = install_irq(task, &d, i, task.irq_slot)
			if handle <= 0 { return handle }
			task.irq_slot = 0
		}
		pci_command(f.address+4, command|4)
		d.active = true
		when #config(TRACE_PCI, false) {
			if DEVICE_SLOTS[i] == abi.POINTER_SLOT { log("PCI pointer activated\r\n") }
		}
		return handle
	}
	return abi.DENIED
}

// Reopen a closed route only within the already activated mode.
acquire_irq :: proc "contextless" (task: ^Task) -> int {
	for &d, i in devices {
		if d.member == nil || d.member.driver != task { continue }
		if !d.active || resource_offer(&d).vectors == 0 { return abi.NOT_FOUND }
		if d.irq_reg != 0 { return abi.BUSY }
		slot := empty_slot(task)
		if slot < 0 { return slot }
		if !device_current(&d) { return abi.NOT_FOUND }
		if !pci_route_current(&pci_inventory, &d, pci_read) { return abi.NOT_FOUND }
		return install_irq(task, &d, i, slot)
	}
	return abi.NOT_FOUND
}

install_irq :: proc "contextless" (task: ^Task, dev: ^Device, i, slot: int) -> int {
	reg, cap := dev.route.reg, dev.route.control
	if reg == 0 || task.caps[slot].kind != .Empty { return abi.DENIED }
	vector := u32(48+i)
	if cap&255 == 0x11 {
		addr := dev.irq_base+u64(dev.route.table_desc&~7)
		pde := &table(kernel_pd)[385+i]
		if dev.irq_page != 0 {
			if pde^ != 0 { return abi.BUSY }
			pde^=dev.irq_page|PRESENT|WRITABLE
			dev.irq_page = 0
			table(pde^&ADDRESS)[0] = (addr&ADDRESS)|PRESENT|WRITABLE|NX|0x18
			flush_page(u64(385+i)<<21)
		}
		if pde^ == 0 { return abi.DENIED }
		va := (u64(385+i)<<21)+addr%abi.PAGE
		entry := cast(^[4]u32)uintptr(va)
		intrinsics.volatile_store(&entry[3], u32(1))
		intrinsics.volatile_store(&entry[0], u32(0xfee00000))
		intrinsics.volatile_store(&entry[1], u32(0))
		intrinsics.volatile_store(&entry[2], vector)
		intrinsics.volatile_store(&entry[3], u32(0))
		dev.irq_enable = 1<<31
		dev.route.control = (cap&~u32(1<<30))|dev.irq_enable
	} else {
		pci_write(reg+4, 0xfee00000)
		data := reg+8
		if cap&(1<<23) != 0 {
			pci_write(data, 0)
			data += 4
		}
		pci_write(data, vector)
		dev.irq_enable = 1<<16
		dev.route.control = (cap&~u32(7<<20))|dev.irq_enable
	}
	pci_write(reg, dev.route.control)
	dev.irq_reg = reg
	task.caps[slot] = Cap{kind=.Device_IRQ, op=u64(i)}
	return handle_at(task, u64(slot))
}
