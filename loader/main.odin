#+build freestanding
package loader

import "os:abi"
import "os:image"

foreign {
	paired_cpu_ready :: proc "c" () -> u32 ---
	stop_loader :: proc "c" () -> ! ---
	nx_supported :: proc "c" () -> u32 ---
	putc :: proc "c" (c: u8) ---
	boot_status :: proc "c" (stage: abi.Boot_Stage) ---
	enter_kernel :: proc "c" (entry: u64, boot: ^abi.Boot) -> ! ---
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
	address: u64 = abi.RAM_LIMIT-1
	if bs.allocate(1, 2, pages_for(bytes), &address) != 0 { return 0 }
	if address == 0 { bs.free(address, pages_for(bytes)) }
	return address
}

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
	KERNEL_BYTES :: 8<<20
	RAW_BYTES :: 4<<20
	MAP_BYTES :: 128<<10
	kernel: u64 = abi.KERNEL_BASE
	if bs.allocate(2, 2, pages_for(KERNEL_BYTES), &kernel) != 0 { return fail("kernel address unavailable") }
	defer bs.free(kernel, pages_for(KERNEL_BYTES))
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
	b := cast(^abi.Boot)uintptr(info)
	b^ = abi.Boot{magic=abi.MAGIC, version=abi.BOOT_VERSION, bundle=bundle, memory_map=memory_map}
	capture_origin(bs, source, &b.origin)
	n := read_file(root, "KERNEL.ELF", raw, RAW_BYTES)
	if n == 0 { return fail("missing or unreadable kernel") }
	if !image.parse(raw, n, kernel, kernel+KERNEL_BYTES, &b.kernel) { return fail("invalid kernel ELF") }
	b.bundle_size = read_file(root, "BOOT.TAR", bundle, abi.MAX_BUNDLE)
	crc, expected: u32
	if b.bundle_size == 0 ||
	   read_file(root, "BOOT.CRC", u64(uintptr(&expected)), 4) != 4 ||
	   bs.crc32(rawptr(uintptr(bundle)), b.bundle_size, &crc) != 0 || crc != expected {
		return fail("damaged boot bundle")
	}
	confirm_origin(bs, source, &b.origin)
	root.close(root)
	root = nil
	init_base, init_size := image.find(bundle, b.bundle_size, transmute([]u8)string("init"))
	if !image.parse(init_base, init_size, abi.USER_BASE, abi.IMAGE_LIMIT, &b.init) {
		return fail("invalid init ELF")
	}
	for i in 0..<b.kernel.count {
		s := b.kernel.segments[i]
		dest := cast([^]u8)uintptr(s.address)
		src := cast([^]u8)uintptr(s.source)
		copy(dest[:s.file_size], src[:s.file_size])
		for j in s.file_size..<s.memory_size { dest[j] = 0 }
	}
	b.display = boot_display(bs)
	key: u64
	version: u32
	for attempt in 0..<3 {
		b.map_size = MAP_BYTES
		if bs.get_map(&b.map_size, rawptr(uintptr(memory_map)), &key, &b.stride, &version) != 0 {
			return fail("memory map unavailable")
		}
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
			enter_kernel(b.kernel.entry, b)
		}
		if status != 0x8000_0000_0000_0002 { break }
	}
	return fail("firmware handoff failed")
}
