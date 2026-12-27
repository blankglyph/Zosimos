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
	later: [abi.EXCHANGE_PAGES-1]u64, // exchange pages for further volumes
}
GPU_INDEX :: 4
// Keep the original records in place, including all retired routes.
// The final two indices have their own MSI-X mappings and vectors.
DEVICE_SLOTS := [GPU_INDEX+4]u64{5, 6, 7, abi.KEYBOARD_SLOT, abi.GPU_SLOT, abi.POINTER_SLOT,
                                  abi.SPARE_KEYBOARD, abi.SPARE_POINTER}
devices: [len(DEVICE_SLOTS)]Device

device_index :: proc "contextless" (slot: u64) -> int {
	when !abi.OFFLINE_KIT {
		if slot == abi.SPARE_KEYBOARD || slot == abi.SPARE_POINTER { return -1 }
	}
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

// The paired kit uses a closed set of measured Q35 profiles. It never
// writes a sizing mask or toggles decoding to learn an extent.
device_extent :: proc "contextless" (f: ^PCI_Function, bar: u32, command: u16) -> u64 {
	when abi.OFFLINE_KIT {
		return paired_extent(f.header, bar)
	} else {
		return pci_bar_size(f.address, f.address+16+4*bar, f.header.bars[bar], command)
	}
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
	m := dev.member
	if dev.active && dev.irq_reg != 0 && m != nil && m.driver != nil && !m.quarantined &&
	   m.function != nil && dev.lifetime != 0 && dev.lifetime == m.function.lifetime && !m.function.retired {
		dev.pending = true
	}
}

attach :: proc "contextless" (caller, child: ^Task, slot, source: u64, expected: abi.PCI_Lifetime) -> int {
	if caller != pci_claim.owner { return abi.DENIED }
	page, slot := slot>>abi.EXCHANGE_SHIFT, slot&(1<<abi.EXCHANGE_SHIFT-1)
	if page >= abi.EXCHANGE_PAGES || page != 0 && source == 0 { return abi.INVALID }
	when #config(TRACE_PCI, false) {
		if slot == abi.POINTER_SLOT && source == 0 {
			log("PCI pointer requested\r\n")
			when #config(PCI_CHANGE_SLOT, 0) != 0 { pci_simulate_replacement() }
		}
	}
	when abi.OFFLINE_KIT {
		if slot >= PAIRED_DISK && slot < PAIRED_DISK+PAIRED_DISKS && (paired_origin == nil ||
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
		// Volumes behind one controller never see each other's transfers.
		// Like the first page, a later one stays with the device.
		frame := &dev.exchange if page == 0 else &dev.later[page-1]
		if frame^ == 0 {
			frame^ = alloc()
			if frame^ == 0 { return abi.NO_SPACE }
			own := table(driver.target.space.user_pd)[(abi.DEVICE_BASE-abi.USER_BASE)>>21]&ADDRESS
			table(own)[33+page] = frame^|BRANCH|NX
		}
		pt := private_frame(&child.space)
		if pt == 0 { return abi.NO_SPACE }
		pde^=pt|BRANCH
		table(pt)[33] = frame^|BRANCH|NX
		return 0
	}
	queue: u64
	when abi.OFFLINE_KIT {
		request := (cast(^abi.Paired_Attachment)uintptr(buffer(caller)+abi.ATTACHMENT_OFFSET))^
		variant, status := paired_authority(caller,slot,request)
		if status != 0 { return status }
		queue = variant
	}
	member, rc := pci_direct_member(&pci_claim, caller, child, slot, expected)
	if rc != 0 { return rc }
	if pde^ != 0 { return abi.BUSY }
	if !pci_current(&pci_inventory, member.function, expected, pci_read) { return abi.NOT_FOUND }
	switch slot {
	case abi.BOOT_DISPLAY_SLOT: rc = attach_display(child, member.function)
	case: rc = attach_device(child, slot, member, pde, queue)
	}
	if rc == 0 { member.driver = child }
	return rc
}

// Only the factory's checked grant can pin these frames. The trusted
// profile uses identity device addresses. Keep the physical list local to
// the kernel and publish device-visible values only in the read-only grant.
dma_candidate :: proc "contextless" (frames: []u64, count: int, limit: u64) -> bool {
	if count <= 0 || count > len(frames) { return false }
	previous: u64
	for p in frames[:count] {
		if p <= previous || !abi.dma_reachable(limit,p,abi.PAGE) { return false }
		previous = p
	}
	return true
}

attach_device :: proc "contextless" (child: ^Task, slot: u64, member: ^PCI_Member, pde: ^u64, queue: u64) -> int {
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
	// This trap runs through commitment without a scheduling point.
	// A prepared child spends its own hold or releases it upon refusal.
	// An expired reservation conveys no authority. The full check below
	// still applies, including all remaining protected roles.
	next: Paired_Hold
	when abi.OFFLINE_KIT {
		if gpu {
			if paired_hold.until != 0 { return abi.BUSY }
			next = paired_minimum(&pci_claim)
		} else if slot == abi.SPARE_KEYBOARD {
			// Consume the hold inside the admission trap. A failed
			// final check leaves the original grant quarantined.
			if key_hold != 0 && key_hold != f.lifetime { return abi.DENIED }
			release_keyboard_hold()
		} else { release_pending(slot) }
	}
	available := free_count-held_frames-next.keyboard-next.disk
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
	protected := pending_dma(next)
	when abi.OFFLINE_KIT { if key_hold != 0 { protected += PAIR_QUEUE_PAGES } }
	if !dma_candidate(free_list[:unissued], pages+protected, abi.dma_limit(id)) { return abi.NO_SPACE }
	pinned := free_list[:pages]
	queue_pages := len(abi.Device_Info{}.dma)
	backing: abi.GPU_Info
	if gpu && !gpu_ranges(pinned[queue_pages:], &backing) { return abi.NO_SPACE }
	if use_irq && route.control&255 == 0x11 && table(kernel_pd)[385+index] != 0 { return abi.BUSY }
	base, valid := pci_memory_bar(f, bar)
	if !valid { return abi.INVALID }
	command := u16(pci_read(addr+4))
	if gpu && (f.header.bars[bar]&7 != 4 || command&2 == 0 || base < 2<<30) { return abi.INVALID }
	size := device_extent(f, bar, command)
	if !abi.device_range(&physical_map,base,size) || !pci_range_free(base, size, devices[:]) { return abi.DENIED }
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
			n := device_extent(f, b, command)
			if !abi.device_range(&physical_map,t,n) || !pci_range_free(t, n, devices[:]) || t < base+size && base < t+n ||
			   !msix_regions(route, n, 0) { return abi.DENIED }
			when abi.OFFLINE_KIT {
				if !paired_mapping(&pci_inventory, f, b, t, n) { return abi.DENIED }
			}
			d.irq_base, d.irq_end = t, t+n
		}
	}
	if !pci_current(&pci_inventory, f, d.lifetime, pci_read) { return abi.NOT_FOUND }
	when abi.OFFLINE_KIT {
		if !paired_regions_current(&pci_inventory,pci_read) { return abi.NOT_FOUND }
	}
	// Commit exactly once, after all fallible checks. Page-table and
	// information pages may come from general RAM, including high RAM.
	when abi.OFFLINE_KIT { if gpu { hold_pending(next,monotonic_ns()) } }
	when ODIN_OS == .Freestanding { free_list = free_list[pages:] }
	unissued -= pages
	free_count -= pages
	for p in pinned { (cast(^Page)uintptr(ram_address(p)))^ = {} }
	d.info = alloc()
	if gpu {
		backing.version = abi.GPU_GRANT_VERSION
		(cast(^abi.GPU_Info)uintptr(ram_address(d.info)))^ = backing
		gpu_backing(pd,pinned[queue_pages:])
	}
	// All remaining allocations fit. Nothing can consume another
	// reservation, and no allocation is left for the driver to race.
	pt := alloc()
	pde^=pt|BRANCH
	if storage { d.exchange = alloc() }
	info := cast(^abi.Device_Info)uintptr(ram_address(d.info))
	info.bar, info.bytes = u64(bar), exposed
	for &word, i in info.config { word = pci_read(addr+u32(i*4)) }
	for i: u64 = 0; i < exposed/abi.PAGE; i += 1 { table(pt)[i] = (base+i*abi.PAGE)|BRANCH|NX|0x18 }
	for &frame, i in info.dma {
		frame = pinned[i]
		table(pt)[16+i] = pinned[i]|BRANCH|NX
	}
	table(pt)[32] = d.info|PRESENT|USER|NX
	if storage { table(pt)[33] = d.exchange|BRANCH|NX }
	if use_irq {
		child.irq_slot = irq
		if d.irq_base != 0 { d.irq_page = alloc() }
	}
	(cast(^abi.PCI_Lifetime)uintptr(ram_address(d.info)+abi.PCI_LIFETIME_OFFSET))^ = d.lifetime
	(cast(^u64)uintptr(ram_address(d.info)+abi.PAIRED_MODE_OFFSET))^ = queue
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
	when abi.OFFLINE_KIT { drop_notice_owner(&notices,task) }
	lost_output := false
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
		if i == GPU_INDEX {
			log("Zosimos kernel: trusted virtio GPU detached\r\n")
			lost_output = true
		}
	}
	pci_drop_driver(&pci_claim, task)
	when abi.OFFLINE_KIT {
		// Announce only a confirmed loss, even if init is still busy.
		// Startup failures keep their original reporting path.
		if lost_output && prompt_confirmed { paired_status(.Output_Stopped) }
	}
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
		info := cast(^abi.Device_Info)uintptr(ram_address(d.info))
		if !abi.valid_dma_pages(info) || !activation_matches(info, resource_offer(&d)^, bar, bytes, pages, vectors) { return abi.DENIED }
		if !device_current(&d) { return abi.NOT_FOUND }
		f := d.member.function
		if !pci_route_current(&pci_inventory, &d, pci_read) { return abi.NOT_FOUND }
		when abi.OFFLINE_KIT {
			if !paired_regions_current(&pci_inventory,pci_read) { return abi.NOT_FOUND }
		}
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
