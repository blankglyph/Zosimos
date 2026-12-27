package loader

import "os:abi"

// Keep each allocation independently returnable if a later file, map
// or firmware exit fails. Never allocate into a caller-chosen address.
release_kernel :: proc "contextless" (bs: ^Boot_Services, b: ^abi.Boot) {
	for b.run_count > 0 {
		b.run_count -= 1
		r := b.runs[b.run_count]
		bs.free(r.physical, r.bytes/abi.PAGE)
	}
}

place_kernel :: proc "contextless" (bs: ^Boot_Services, b: ^abi.Boot) -> bool {
	for s in b.kernel.segments[:b.kernel.count] {
		left := (s.memory_size+abi.PAGE-1)/abi.PAGE
		offset: u64
		for left > 0 {
			if b.run_count == len(b.runs) { return false }
			pages := left
			base: u64
			for {
				base = abi.BOOT_LIMIT-1
				if bs.allocate(1,2,pages,&base) == 0 { break }
				pages /= 2
				if pages == 0 { return false }
			}
			bytes := pages*abi.PAGE
			b.runs[b.run_count] = {s.address+offset,base,bytes}
			b.run_count += 1
			if !abi.boot_extent(base,bytes) { return false }
			dest := cast([^]u8)uintptr(base)
			n: u64
			if offset < s.file_size {
				n = min(bytes,s.file_size-offset)
				src := cast([^]u8)uintptr(s.source+offset)
				copy(dest[:n],src[:n])
			}
			for j in n..<bytes { dest[j] = 0 }
			offset += bytes
			left -= pages
		}
	}
	return true
}

Boot_Table :: [512]u64
Boot_Tables :: struct {
	root, next, limit: u64,
}
NO_EXECUTE :: u64(1)<<63
READ_ONLY :: NO_EXECUTE|1
DATA :: NO_EXECUTE|3

new_table :: proc "contextless" (t: ^Boot_Tables) -> u64 {
	if t.next >= t.limit { return 0 }
	page := t.root+t.next*abi.PAGE
	t.next += 1
	(cast(^Boot_Table)uintptr(page))^ = {}
	return page
}

map_run :: proc "contextless" (t: ^Boot_Tables, va, base, bytes, bits: u64) -> bool {
	for off: u64 = 0; off < bytes; off += abi.PAGE {
		at := t.root
		for shift := 39; shift > 12; shift -= 9 {
			entry := &(cast(^Boot_Table)uintptr(at))[(va+off)>>uint(shift)&511]
			if entry^ == 0 {
				frame := new_table(t)
				if frame == 0 { return false }
				entry^ = frame|3
			}
			at = entry^ & ~u64(abi.PAGE-1)
		}
		entry := &(cast(^Boot_Table)uintptr(at))[(va+off)>>12&511]
		if entry^ != 0 { return false }
		entry^ = (base+off)|bits
	}
	return true
}

// 48 direct-map leaves through 96 MiB, plus root, upper levels,
// linked kernel window and one jump. The final map is authoritative.
// new_table refuses a changed layout that no longer fits the pool.
table_budget :: proc "contextless" (m: ^abi.Physical_Map) -> u64 {
	for r in m.ranges[:m.count] {
		if r.base < abi.BOOT_LIMIT && r.end > 96<<20 && (abi.ordinary_ram(r) || r.kind == 2) {
			return abi.BOOT_TABLE_PAGES
		}
	}
	return abi.SMALL_BOOT_TABLE_PAGES
}

// Both sites are part of the loaded EFI executable. The identity page
// must be distinct from every linked page, including zero-filled tails.
jump_site :: proc "contextless" (b: ^abi.Boot, first, second: u64) -> (u64, bool) {
	if b.run_count == 0 || b.run_count > len(b.runs) { return 0, false }
	for site, i in ([2]u64{first,second}) {
		if site < abi.PAGE || site >= 1<<47 || site%16 != 0 { continue }
		page := site & ~u64(abi.PAGE-1)
		available := true
		for r in b.runs[:b.run_count] {
			if page >= r.virtual && page-r.virtual < r.bytes { available = false; break }
		}
		if available { return site, i == 1 }
	}
	return 0, false
}

// The only identity translation is the firmware-to-kernel jump itself.
// The linked image supplies the kernel stack. No old stack or raw file
// access is needed after CR3 changes. Only admitted RAM has a direct alias.
transition :: proc "contextless" (b: ^abi.Boot, m: ^abi.Physical_Map, bridge: u64) -> bool {
	if bridge < abi.PAGE || bridge >= 1<<47 { return false }
	t := Boot_Tables{root=b.tables,limit=b.table_pages}
	stub := bridge & ~u64(abi.PAGE-1)
	if new_table(&t) == 0 || !map_run(&t,stub,stub,abi.PAGE,1) { return false }
	for r in b.runs[:b.run_count] {
		for s in b.kernel.segments[:b.kernel.count] {
			if r.virtual < s.address || r.virtual-s.address >= s.memory_size { continue }
			bits := u64(1) if s.flags&abi.X != 0 else DATA if s.flags&abi.W != 0 else READ_ONLY
			if !map_run(&t,r.virtual,r.physical,r.bytes,bits) { return false }
			break
		}
	}
	for r in m.ranges[:m.count] {
		if !abi.ordinary_ram(r) { continue }
		for p := max(r.base,1<<20); p < min(r.end,abi.BOOT_LIMIT); p += abi.PAGE {
			if abi.intersects_display(b.display,p,p+abi.PAGE) { continue }
			if !map_run(&t,abi.DIRECT_BASE+p,p,abi.PAGE,DATA) { return false }
		}
	}
	return map_run(&t,abi.DIRECT_BASE+b.info,b.info,abi.PAGE,READ_ONLY) &&
	       map_run(&t,abi.DIRECT_BASE+b.memory_map,b.memory_map,abi.MAP_BYTES,READ_ONLY) &&
	       map_run(&t,abi.DIRECT_BASE+b.bundle,b.bundle,((b.bundle_size+abi.PAGE-1)/abi.PAGE)*abi.PAGE,READ_ONLY)
}
