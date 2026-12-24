package kernel

import "os:abi"

// Keep the direct region separate from linked symbols and per-task user
// mappings. Host fixtures instead supply pointers into their private pools.
DIRECT_SLOT :: (abi.DIRECT_BASE>>39)&511
STACK_BASE :: u64(0x2000_0000)
STACK_END :: u64(0x3000_0000) // APIC and MSI-X directory slots follow.
#assert(abi.DIRECT_SPAN <= 1<<39 && STACK_END <= abi.USER_BASE)

physical_map: abi.Physical_Map

ram_address :: proc "contextless" (physical: u64) -> u64 {
	when ODIN_OS == .Freestanding {
		if physical == 0 || physical >= abi.DIRECT_SPAN { panic_kernel("invalid RAM address") }
		return abi.DIRECT_BASE+physical
	} else { return physical }
}

// Early allocations are the first eligible frames in physical order. They
// must be reachable under the loader's temporary mappings. Never use an
// interval crossing a descriptor boundary or even part of a scanout page.
Boot_Cursor :: struct {
	range_index: int,
	next: u64,
}

next_ram :: proc "contextless" (c: ^Boot_Cursor, limit: u64) -> u64 {
	for c.range_index < physical_map.count {
		r := physical_map.ranges[c.range_index]
		c.next = max(c.next,r.base,1<<20)
		if c.next >= limit { return 0 }
		if !abi.ordinary_ram(r) || c.next >= r.end {
			c.range_index += 1
			continue
		}
		p := c.next
		c.next += abi.PAGE
		if !display_page(physical_map.display,p) { return p }
	}
	return 0
}

layout_failure :: proc "contextless" (reason: string) -> ! {
	paired_status(.Memory_Layout)
	panic_kernel(reason)
}

early_frame :: proc "contextless" (c: ^Boot_Cursor) -> u64 {
	p := next_ram(c,abi.BOOT_LIMIT)
	if p == 0 { layout_failure("insufficient boot memory") }
	table(p)^ = {}
	return p
}

boot_child :: proc "contextless" (c: ^Boot_Cursor, parent, index: u64) -> u64 {
	e := &table(parent)[index]
	if e^ == 0 { e^ = early_frame(c)|PRESENT|WRITABLE }
	return e^&ADDRESS
}

boot_mapping :: proc "contextless" (c: ^Boot_Cursor, va, frame, flags: u64) {
	pdpt := boot_child(c,kernel_root,va>>39&511)
	pd := boot_child(c,pdpt,va>>30&511)
	pt := boot_child(c,pd,va>>21&511)
	e := &table(pt)[va>>12&511]
	if e^ != 0 { layout_failure("duplicate boot mapping") }
	e^ = frame|flags
}

// A descriptor cannot make a platform aperture allocatable. Check before
// the first permanent table allocation, including on guests with no GPU.
ram_supported :: proc "contextless" (r: abi.Physical_Range, ecam: u64) -> bool {
	if !abi.ordinary_ram(r) { return true }
	if r.end > abi.DIRECT_SPAN || r.base < 1<<32 && r.end > 0xfec00000 { return false }
	if ecam == 0 { return true }
	return ecam <= abi.MAX_PHYSICAL-(1<<28) && (r.end <= ecam || r.base >= ecam+(1<<28))
}

memory_init :: proc "contextless" (b: ^abi.Boot) {
	if !abi.boot_extent(b.info,abi.PAGE) || ram_address(b.info) != u64(uintptr(b)) ||
	   !abi.boot_extent(b.memory_map,abi.MAP_BYTES) ||
	   !abi.classify(&physical_map,rawptr(uintptr(ram_address(b.memory_map))),b.map_size,b.stride,b.map_version,b.display) ||
	   !abi.check_placement(&physical_map,b) { layout_failure("invalid boot memory layout") }

	// The profile currently assigns one direct slot. Never silently
	// truncate conventional memory beyond it or wrap the table index.
	for r in physical_map.ranges[:physical_map.count] {
		if !ram_supported(r,b.ecam) { layout_failure("unsupported RAM or platform overlap") }
	}
	c: Boot_Cursor
	kernel_root = early_frame(&c)
	directory := boot_child(&c,kernel_root,0)
	kernel_pd = boot_child(&c,directory,0)
	for r in b.runs[:b.run_count] {
		for s in b.kernel.segments[:b.kernel.count] {
			if r.virtual < s.address || r.virtual-s.address >= s.memory_size { continue }
			for off: u64 = 0; off < r.bytes; off += abi.PAGE {
				boot_mapping(&c,r.virtual+off,r.physical+off,page_flags(s.flags))
			}
			break
		}
	}
	boot_mapping(&c,ram_address(b.info),b.info,PRESENT|NX)
	for &t in bundle_tables { t = early_frame(&c) }
	for off: u64 = 0; off < b.bundle_size; off += abi.PAGE {
		p := b.bundle+off
		boot_mapping(&c,ram_address(p),p,PRESENT|NX)
		table(bundle_tables[off>>21])[(off>>12)&511] = p|PRESENT|USER|NX
	}
	// Build the permanent root independently. No transition code, firmware
	// map, raw ELF or writable kernel image aliases survive this switch.
	span: Boot_Cursor
	count: u64
	for {
		p := next_ram(&span,abi.DIRECT_SPAN)
		if p == 0 { break }
		boot_mapping(&c,ram_address(p),p,PRESENT|WRITABLE|NX)
		count += 1
	}
	// Charge one slot per candidate page, including a conservative allowance
	// for the pages taken by this very stack. Backing can be discontinuous.
	if count == 0 || count > (STACK_END-STACK_BASE)/size_of(u64) { layout_failure("frame stack capacity") }
	for off: u64 = 0; off < count*size_of(u64); off += abi.PAGE {
		boot_mapping(&c,STACK_BASE+off,early_frame(&c),PRESENT|WRITABLE|NX)
	}
	load_tables(kernel_root)
	when ODIN_OS == .Freestanding {
		slots := cast([^]u64)uintptr(STACK_BASE)
		free_list = slots[:count]
	}
	for {
		p := next_ram(&c,abi.DIRECT_SPAN)
		if p == 0 { break }
		release(p)
	}
	unissued = free_count
}
