#+build freestanding
package loader

import "os:abi"
import "os:image"

foreign {
	nx_supported :: proc "c" () -> u32 ---
	putc :: proc "c" (c: u8) ---
	enter_kernel :: proc "c" (entry: u64, boot: ^abi.Boot) -> ! ---
}

log :: proc "contextless" (s: string) {
	for c in transmute([]u8)s { putc(c) }
}
fail :: proc "contextless" (reason: string) -> u64 {
	log("loader: ")
	log(reason)
	log("\r\n")
	return 0x8000_0000_0000_0001
}

reserve :: proc "contextless" (bs: ^Boot_Services, bytes: u64) -> u64 {
	address: u64 = abi.RAM_LIMIT-1
	if bs.allocate(1, 2, (bytes+4095)/4096, &address) != 0 { return 0 }
	return address
}

@(export)
efi_main :: proc "c" (handle: rawptr, system: ^System_Table) -> u64 {
	log("Zosimos loader\r\n")
	if nx_supported() == 0 { return fail("NX required") }
	bs := system.boot
	root := volume(bs, handle)
	if root == nil { return fail("cannot open boot volume") }
	kernel: u64 = abi.KERNEL_BASE
	if bs.allocate(2, 2, 2048, &kernel) != 0 { return fail("kernel address unavailable") }
	raw := reserve(bs, 4<<20)
	bundle := reserve(bs, abi.MAX_BUNDLE)
	info := reserve(bs, abi.PAGE)
	memory_map := reserve(bs, 128<<10)
	if raw == 0 || bundle == 0 || info == 0 || memory_map == 0 { return fail("out of memory") }
	b := cast(^abi.Boot)uintptr(info)
	b^ = abi.Boot{magic=abi.MAGIC, version=abi.VERSION, bundle=bundle, memory_map=memory_map}
	n := read_file(root, "KERNEL.ELF", raw, 4<<20)
	if n == 0 { return fail("missing or unreadable kernel") }
	if !image.parse(raw, n, kernel, kernel+(8<<20), &b.kernel) { return fail("invalid kernel ELF") }
	b.bundle_size = read_file(root, "BOOT.TAR", bundle, abi.MAX_BUNDLE)
	crc, expected: u32
	if b.bundle_size == 0 ||
	   read_file(root, "BOOT.CRC", u64(uintptr(&expected)), 4) != 4 ||
	   bs.crc32(rawptr(uintptr(bundle)), b.bundle_size, &crc) != 0 || crc != expected {
		return fail("damaged boot bundle")
	}
	root.close(root)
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
		b.map_size = 128<<10
		if bs.get_map(&b.map_size, rawptr(uintptr(memory_map)), &key, &b.stride, &version) != 0 {
			return fail("memory map unavailable")
		}
		platform(system, b)
		status := bs.exit_boot_services(handle, key)
		if status == 0 { enter_kernel(b.kernel.entry, b) }
		if status != 0x8000_0000_0000_0002 { break }
	}
	return fail("firmware handoff failed")
}
