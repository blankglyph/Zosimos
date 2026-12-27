package abi

// Private UEFI handoff. Limits on temporary boot resources do not describe
// installed memory, the size of an address or the reach of a device.
BOOT_LIMIT :: 256<<20
KERNEL_WINDOW :: 8<<20
RAW_BYTES :: 4<<20
MAP_BYTES :: 128<<10
BOOT_TABLE_PAGES :: 160
SMALL_BOOT_TABLE_PAGES :: 64
DIRECT_BASE :: u64(0xffff_8000_0000_0000)
DIRECT_SPAN :: u64(1)<<39 // One PML4 slot. Independent of usable byte count.
MAX_PHYSICAL :: u64(1)<<52
BOOT_RUNS :: 32

Boot_Run :: struct {
	virtual, physical, bytes: u64,
}

Firmware_Descriptor :: struct {
	kind: u32,
	physical, virtual, pages, attributes: u64,
}

// UEFI cache capabilities for the coherent RAM and uncached I/O
// mappings used by these fixtures. Never infer either from an address.
CACHE_UC :: 1
CACHE_WB :: 8
Physical_Range :: struct {
	base, end: u64,
	kind: u32,
	runtime: bool,
	cache: u8,
}

Physical_Map :: struct {
	ranges: [1024]Physical_Range,
	count: int,
	display: Framebuffer,
}

// Build privately and publish only on success. Keep unknown types reserved,
// even if another entry purports to make the same bytes conventional.
classify :: proc "contextless" (m: ^Physical_Map, data: rawptr, size, stride, version: u64, fb: Framebuffer) -> bool {
	m.count = 0
	if version != 1 || data == nil || uintptr(data)%8 != 0 || size == 0 || size > MAP_BYTES ||
	   stride < size_of(Firmware_Descriptor) || stride%8 != 0 || size%stride != 0 ||
	   size/stride > len(m.ranges) || (fb != {} && !valid_framebuffer(fb)) { return false }
	n: int
	for off: u64 = 0; off < size; off += stride {
		d := cast(^Firmware_Descriptor)(uintptr(data)+uintptr(off))
		if d.physical%PAGE != 0 || d.pages == 0 || d.physical >= MAX_PHYSICAL ||
		   d.pages > (MAX_PHYSICAL-d.physical)/PAGE { return false }
		r := Physical_Range{d.physical,d.physical+d.pages*PAGE,d.kind,d.attributes>>63 != 0,u8(d.attributes)&31}
		at := n
		for at > 0 && m.ranges[at-1].base > r.base {
			m.ranges[at] = m.ranges[at-1]
			at -= 1
		}
		if at > 0 && m.ranges[at-1].end > r.base || at < n && r.end > m.ranges[at].base { return false }
		m.ranges[at] = r
		n += 1
	}
	m.count, m.display = n, fb
	return true
}

intersects_display :: proc "contextless" (fb: Framebuffer, base, end: u64) -> bool {
	return base < fb.base+fb.bytes && end > fb.base
}

ordinary_ram :: proc "contextless" (r: Physical_Range) -> bool {
	return r.kind == 7 && !r.runtime && r.cache&CACHE_WB != 0
}

// A PCI hole needs independent route and extent evidence. A reserved
// descriptor cannot be treated as MMIO simply because no frame is free.
device_range :: proc "contextless" (m: ^Physical_Map, base, bytes: u64) -> bool {
	return mmio_compatible(m,base,bytes) && !intersects_display(m.display,base,base+bytes)
}

// The pixel-only grant separately verifies the scanout itself. It must
// still reject a conflicting descriptor anywhere in the whole BAR.
mmio_compatible :: proc "contextless" (m: ^Physical_Map, base, bytes: u64) -> bool {
	if m.count == 0 || bytes == 0 || base >= MAX_PHYSICAL || bytes > MAX_PHYSICAL-base { return false }
	for r in m.ranges[:m.count] {
		if r.base >= base+bytes { break }
		if base < r.end && (r.kind != 11 || r.runtime || r.cache&CACHE_UC == 0) { return false }
	}
	return true
}

boot_extent :: proc "contextless" (base, bytes: u64) -> bool {
	return base >= 1<<20 && base%PAGE == 0 && bytes != 0 && bytes%PAGE == 0 &&
	       base < BOOT_LIMIT && bytes <= BOOT_LIMIT-base
}

valid_recipe :: proc "contextless" (elf: ^Image, source, bytes, low, high: u64) -> bool {
	if elf.count == 0 || elf.count > len(elf.segments) { return false }
	entry := false
	for s, i in elf.segments[:elf.count] {
		if s.address%PAGE != 0 || s.address < low || s.address >= high || s.memory_size == 0 ||
		   s.memory_size > high-s.address || s.file_size > s.memory_size ||
		   s.source < source || s.source-source > bytes || s.file_size > bytes-(s.source-source) ||
		   (s.flags != R && s.flags != R|W && s.flags != R|X) { return false }
		for prev in elf.segments[:i] {
			if s.address < prev.address+prev.memory_size && prev.address < s.address+s.memory_size { return false }
		}
		if s.flags&X != 0 && elf.entry >= s.address && elf.entry-s.address < s.file_size { entry = true }
	}
	return entry
}

// Verify exact coverage in segment order, including the zero-filled tail.
// Loader allocations may be disjoint subranges of a merged LoaderData entry.
check_placement :: proc "contextless" (m: ^Physical_Map, b: ^Boot) -> bool {
	if b.magic != MAGIC || b.version != BOOT_VERSION || b.run_count == 0 || b.run_count > len(b.runs) ||
	   b.bundle_size == 0 || b.bundle_size > MAX_BUNDLE || b.raw_size == 0 || b.raw_size > RAW_BYTES ||
	   b.display != m.display { return false }
	used: [BOOT_RUNS+5]Boot_Run
	used[0] = {0,b.info,PAGE}
	used[1] = {0,b.memory_map,MAP_BYTES}
	used[2] = {0,b.raw,RAW_BYTES}
	used[3] = {0,b.bundle,MAX_BUNDLE}
	if b.table_pages != SMALL_BOOT_TABLE_PAGES && b.table_pages != BOOT_TABLE_PAGES { return false }
	used[4] = {0,b.tables,b.table_pages*PAGE}
	copy(used[5:], b.runs[:b.run_count])
	for u, i in used[:5+b.run_count] {
		if !boot_extent(u.physical,u.bytes) { return false }
		end := u.physical+u.bytes
		if intersects_display(m.display,u.physical,end) { return false }
		for prior in used[:i] {
			if u.physical < prior.physical+prior.bytes && end > prior.physical { return false }
		}
		found := false
		for r in m.ranges[:m.count] {
			if r.base > u.physical { break }
			if r.kind == 2 && !r.runtime && r.cache&CACHE_WB != 0 && end <= r.end { found = true; break }
		}
		if !found { return false }
	}
	if !valid_recipe(&b.kernel,b.raw,b.raw_size,KERNEL_BASE,KERNEL_BASE+KERNEL_WINDOW) ||
	   !valid_recipe(&b.init,b.bundle,b.bundle_size,USER_BASE,IMAGE_LIMIT) { return false }
	run: u64
	for s in b.kernel.segments[:b.kernel.count] {
		end := s.address+((s.memory_size+PAGE-1)&~u64(PAGE-1))
		for at := s.address; at < end; {
			if run >= b.run_count { return false }
			r := b.runs[run]
			if r.virtual != at || r.bytes > end-at { return false }
			at += r.bytes
			run += 1
		}
	}
	return run == b.run_count
}
