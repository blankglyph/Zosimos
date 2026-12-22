package loader

// x64 UEFI uses the Microsoft calling convention and 64-bit UINTN.
Guid :: struct { a: u32, b, c: u16, d: [8]u8 }
Loaded_Image :: struct {
	revision: u32,
	parent, system, device: rawptr,
}
File :: struct {
	revision: u64,
	open: proc "c" (self: ^File, file: ^^File, name: ^u16, mode, attributes: u64) -> u64,
	close: proc "c" (self: ^File) -> u64,
	delete: rawptr,
	read: proc "c" (self: ^File, count: ^u64, data: rawptr) -> u64,
}
File_System :: struct {
	revision: u64,
	open_volume: proc "c" (self: ^File_System, root: ^^File) -> u64,
}
Boot_Services :: struct {
	header: [24]u8,
	raise_tpl, restore_tpl: rawptr,
	allocate: proc "c" (kind, memory_type: u32, pages: u64, address: ^u64) -> u64,
	free: proc "c" (address, pages: u64) -> u64,
	get_map: proc "c" (size: ^u64, data: rawptr, key, stride: ^u64, version: ^u32) -> u64,
	pool_and_events: [11]rawptr,
	handle_protocol: proc "c" (handle: rawptr, protocol: ^Guid, result: ^rawptr) -> u64,
	before_locate_path: [3]rawptr,
	locate_device_path: proc "c" (protocol: ^Guid, path: ^rawptr, device: ^rawptr) -> u64,
	images: [5]rawptr,
	exit_boot_services: proc "c" (handle: rawptr, key: u64) -> u64,
	misc: [10]rawptr,
	locate_protocol: proc "c" (protocol: ^Guid, registration: rawptr, iface: ^rawptr) -> u64,
	install_multiple, uninstall_multiple: rawptr,
	crc32: proc "c" (data: rawptr, size: u64, result: ^u32) -> u64,
}
System_Table :: struct {
	before_boot: [96]u8,
	boot: ^Boot_Services,
	count: u64,
	tables: [^]Config_Table,
}
#assert(offset_of(Boot_Services, locate_device_path) == 24+20*8)
#assert(offset_of(Boot_Services, exit_boot_services) == 24+26*8)
#assert(offset_of(Boot_Services, locate_protocol) == 24+37*8)
#assert(offset_of(Boot_Services, crc32) == 24+40*8)

volume :: proc "contextless" (bs: ^Boot_Services, handle: rawptr, source: ^rawptr) -> ^File {
	loaded_id := Guid{0x5b1b31a1, 0x9562, 0x11d2, {0x8e,0x3f,0,0xa0,0xc9,0x69,0x72,0x3b}}
	fs_id := Guid{0x964e5b22, 0x6459, 0x11d2, {0x8e,0x39,0,0xa0,0xc9,0x69,0x72,0x3b}}
	li, fs: rawptr
	root: ^File
	if bs.handle_protocol(handle, &loaded_id, &li) != 0 || li == nil { return nil }
	device := (cast(^Loaded_Image)li).device
	if device == nil || bs.handle_protocol(device, &fs_id, &fs) != 0 || fs == nil { return nil }
	system := cast(^File_System)fs
	if system.open_volume(system, &root) != 0 { return nil }
	source^ = device
	return root
}

read_file :: proc "contextless" (root: ^File, name: string, address, capacity: u64) -> u64 {
	path: [32]u16
	for c, i in name { path[i] = u16(c) }
	f: ^File
	if root.open(root, &f, &path[0], 1, 0) != 0 { return 0 }
	n := capacity
	status := f.read(f, &n, rawptr(uintptr(address)))
	extra: u8
	remaining: u64 = 1
	trailing := f.read(f, &remaining, &extra)
	f.close(f)
	if status != 0 || trailing != 0 || remaining != 0 { return 0 }
	return n
}
