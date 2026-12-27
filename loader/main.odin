#+build freestanding
package loader

import "os:abi"
import "os:image"
import "os:sha256"

foreign {
	approved_kit :: proc "c" () -> ^[2][32]u8 ---
	paired_cpu_ready :: proc "c" () -> u32 ---
	stop_loader :: proc "c" () -> ! ---
	nx_supported :: proc "c" () -> u32 ---
	putc :: proc "c" (c: u8) ---
	boot_status :: proc "c" (stage: abi.Boot_Stage) ---
	bridge_address :: proc "c" () -> u64 ---
	alternate_address :: proc "c" () -> u64 ---
	enter_kernel :: proc "c" (entry, info, root, alternate: u64) -> ! ---
}

log :: proc "contextless" (s: string) {
	for c in transmute([]u8)s { putc(c) }
}
fail :: proc "contextless" (reason: string, stage: abi.Boot_Stage = .Load_Failed) -> u64 {
	when abi.GPU_GRID { boot_status(stage) }
	log("loader: ")
	log(reason)
	log("\r\n")
	return 0x8000_0000_0000_0001
}

pages_for :: proc "contextless" (bytes: u64) -> u64 {
	return (bytes+abi.PAGE-1)/abi.PAGE
}

reserve :: proc "contextless" (bs: ^Boot_Services, bytes: u64) -> u64 {
	address: u64 = abi.BOOT_LIMIT-1
	if bs.allocate(1, 2, pages_for(bytes), &address) != 0 { return 0 }
	if !abi.boot_extent(address, pages_for(bytes)*abi.PAGE) { bs.free(address, pages_for(bytes)); return 0 }
	return address
}

digest :: proc "contextless" (address, size: u64) -> [32]u8 {
	hash := sha256.start_hash()
	sha256.hash_bytes(&hash, (cast([^]u8)uintptr(address))[:size])
	return sha256.finish_hash(&hash)
}

// Reuse the same staging pages on fallback. Never salvage a single file
// from an unverified attempt. The paired builder pins the entire catalogue,
// mount policy, declarations, applications and recovery images as one set.
read_set :: proc "contextless" (bs: ^Boot_Services, root: ^File, b: ^abi.Boot, raw, limit, kernel_bytes: u64, recovery: bool) -> string {
	n := read_file(root, "SAFE.ELF" if recovery else "KERNEL.ELF", raw, limit)
	if n == 0 { return "missing or unreadable kernel" }
	when abi.OFFLINE_KIT {
		if digest(raw, n) != approved_kit()[0] { return "wrong kernel build" }
	}
	if !image.parse(raw, n, abi.KERNEL_BASE, abi.KERNEL_BASE+kernel_bytes, &b.kernel) { return "invalid kernel ELF" }
	b.raw_size = n
	b.bundle_size = read_file(root, "SAFE.TAR" if recovery else "BOOT.TAR", b.bundle, abi.MAX_BUNDLE)
	crc, expected: u32
	if b.bundle_size == 0 ||
	   read_file(root, "SAFE.CRC" if recovery else "BOOT.CRC", u64(uintptr(&expected)), 4) != 4 ||
	   bs.crc32(rawptr(uintptr(b.bundle)), b.bundle_size, &crc) != 0 || crc != expected {
		return "damaged boot bundle"
	}
	when abi.OFFLINE_KIT {
		if digest(b.bundle, b.bundle_size) != approved_kit()[1] { return "wrong offline generation" }
		for key in ([?]string{"hwcoord", "display", "keyboard", "keyboard32", "block", "filesystem", "console", "grid", "grid-view", "shell", "appload"}) {
			address, size := image.find(b.bundle, b.bundle_size, transmute([]u8)key)
			elf: abi.Image
			if !image.parse(address, size, abi.USER_BASE, abi.IMAGE_LIMIT, &elf) { return key }
		}
	}
	return ""
}

firmware_ranges: abi.Physical_Map

@(export)
efi_main :: proc "c" (handle: rawptr, system: ^System_Table) -> u64 {
	when abi.GPU_GRID { boot_status(.Loader) }
	log("Zosimos loader\r\n")
	if nx_supported() == 0 { return fail("NX required", .No_NX) }
	bs := system.boot
	source: rawptr
	root := volume(bs, handle, &source)
	if root == nil { return fail("cannot open boot volume") }
	defer { if root != nil { root.close(root) } }
	// A boot manager can try another image without restarting firmware.
	// Only errors return through these defers. enter_kernel never returns.
	RAW_BYTES :: abi.RAW_BYTES
	MAP_BYTES :: abi.MAP_BYTES
	KERNEL_BYTES :: abi.KERNEL_WINDOW
	raw := reserve(bs, RAW_BYTES)
	if raw == 0 { return fail("out of memory") }
	defer bs.free(raw, pages_for(RAW_BYTES))
	bundle := reserve(bs, abi.MAX_BUNDLE)
	if bundle == 0 { return fail("out of memory") }
	defer bs.free(bundle, pages_for(abi.MAX_BUNDLE))
	info := reserve(bs, abi.PAGE)
	if info == 0 { return fail("out of memory") }
	defer bs.free(info, 1)
	memory_map := reserve(bs, MAP_BYTES)
	if memory_map == 0 { return fail("out of memory") }
	defer bs.free(memory_map, pages_for(MAP_BYTES))
	pages := u64(abi.BOOT_TABLE_PAGES)
	when abi.OFFLINE_KIT {
		// Only a sizing hint. Reacquire and validate the final map after
		// every allocation, including all kernel runs and the tables.
		size, hint_key, stride, hint_version := u64(MAP_BYTES), u64(0), u64(0), u32(0)
		if bs.get_map(&size, rawptr(uintptr(memory_map)), &hint_key, &stride, &hint_version) == 0 &&
		   abi.classify(&firmware_ranges,rawptr(uintptr(memory_map)),size,stride,u64(hint_version),{}) {
			pages = table_budget(&firmware_ranges)
		}
	}
	tables := reserve(bs,pages*abi.PAGE)
	if tables == 0 { return fail("no transition tables") }
	defer bs.free(tables,pages)
	b := cast(^abi.Boot)uintptr(info)
	b^ = abi.Boot{magic=abi.MAGIC, version=abi.BOOT_VERSION, bundle=bundle, memory_map=memory_map,
	              info=info, raw=raw, tables=tables, table_pages=pages}
	capture_origin(bs, source, &b.origin)
	if problem := read_set(bs, root, b, raw, RAW_BYTES, KERNEL_BYTES, false); problem != "" {
		when abi.OFFLINE_KIT {
			log(problem)
			log("\r\n")
			if second := read_set(bs, root, b, raw, RAW_BYTES, KERNEL_BYTES, true); second != "" {
				return fail(second, .No_Set)
			}
			boot_status(.Recovery_Set)
		} else { return fail(problem) }
	}
	confirm_origin(bs, source, &b.origin)
	root.close(root)
	root = nil
	init_base, init_size := image.find(bundle, b.bundle_size, transmute([]u8)string("init"))
	if !image.parse(init_base, init_size, abi.USER_BASE, abi.IMAGE_LIMIT, &b.init) {
		return fail("invalid init ELF")
	}
	defer release_kernel(bs,b)
	if !place_kernel(bs,b) { return fail("kernel placement unavailable") }
	b.display = boot_display(bs)
	key: u64
	version: u32
	for attempt in 0..<3 {
		b.map_size = MAP_BYTES
		if bs.get_map(&b.map_size, rawptr(uintptr(memory_map)), &key, &b.stride, &version) != 0 {
			return fail("memory map unavailable")
		}
		b.map_version = u64(version)
		if !abi.classify(&firmware_ranges,rawptr(uintptr(memory_map)),b.map_size,b.stride,b.map_version,b.display) ||
		   !abi.check_placement(&firmware_ranges,b) { return fail("unsupported boot memory layout") }
		site, alternate := jump_site(b, bridge_address(), alternate_address())
		if site == 0 || !transition(b,&firmware_ranges,site) { return fail("unsupported boot memory layout") }
		platform(system, b)
		status := bs.exit_boot_services(handle, key)
		if status == 0 {
			when abi.GPU_GRID {
				if paired_cpu_ready() == 0 {
					boot_status(.CPU)
					log("loader: incompatible CPU handoff\r\n")
					stop_loader()
				}
			}
			enter_kernel(b.kernel.entry, abi.DIRECT_BASE+info, tables, u64(alternate))
		}
		if status != 0x8000_0000_0000_0002 { break }
	}
	return fail("firmware handoff failed")
}
