package loader

import "os:abi"

// Only the common prefix of EFI_BLOCK_IO_MEDIA is needed.
Block_Media :: struct {
	id: u32,
	removable, present, partition, read_only, caching: u8,
	unit, alignment: u32,
	last: u64,
}
Block_IO :: struct {
	revision: u64,
	media: ^Block_Media,
}
#assert(offset_of(Block_Media, unit) == 12 && offset_of(Block_Media, last) == 24)

PATH_GUID :: Guid{0x09576e91, 0x6d3f, 0x11d2, {0x8e,0x39,0,0xa0,0xc9,0x69,0x72,0x3b}}
BLOCK_GUID :: Guid{0x964e5b21, 0x6459, 0x11d2, {0x8e,0x39,0,0xa0,0xc9,0x69,0x72,0x3b}}

// Protocol memory belongs to firmware. Follow the length of each node,
// stopping at the first terminator. Never publish a partial path.
path_bounds :: proc "contextless" (path: [^]u8, limit: int) -> (length, last: int, status: abi.Origin_Status) {
	if path == nil { return 0, 0, .Missing }
	pos, previous := 0, 0
	for pos+4 <= limit {
		n := int(path[pos+2]) | int(path[pos+3])<<8
		if n < 4 { return 0, 0, .Malformed }
		if n > limit-pos { return 0, 0, .Oversized }
		if path[pos] == 0x7f {
			if n != 4 || pos == 0 { return 0, 0, .Malformed }
			if path[pos+1] == 1 { return 0, 0, .Unsupported }
			if path[pos+1] != 0xff { return 0, 0, .Malformed }
			return pos+4, previous, .Captured
		}
		previous, pos = pos, pos+n
	}
	return 0, 0, .Oversized
}

device_path :: proc "contextless" (bs: ^Boot_Services, device: rawptr) -> [^]u8 {
	guid := PATH_GUID
	path: rawptr
	if bs.handle_protocol(device, &guid, &path) != 0 { return nil }
	return cast([^]u8)path
}

media_info :: proc "contextless" (bs: ^Boot_Services, device: rawptr) -> (^Block_Media, abi.Origin_Status) {
	guid := BLOCK_GUID
	iface: rawptr
	if bs.handle_protocol(device, &guid, &iface) != 0 || iface == nil { return nil, .Missing }
	m := (cast(^Block_IO)iface).media
	if m == nil || m.present == 0 { return nil, .Missing }
	if m.present != 1 || m.partition > 1 || m.unit == 0 || m.last == max(u64) { return nil, .Malformed }
	return m, .Captured
}

observe_volume :: proc "contextless" (bs: ^Boot_Services, device: rawptr, out: ^abi.Boot_Origin) -> abi.Origin_Status {
	path := device_path(bs, device)
	n, last, state := path_bounds(path, len(out.path))
	if state != .Captured { return state }
	out.length = u16(n)
	copy(out.path[:n], path[:n])
	m, status := media_info(bs, device)
	if status != .Captured { return status }
	out.partition, out.unit, out.blocks, out.media = m.partition, m.unit, m.last+1, m.id
	if m.partition == 0 { return .Captured }
	if last == 0 || bs.locate_device_path == nil { return .Missing }

	// Ask firmware to resolve the exact prefix before the partition.
	// LocateDevicePath can return a less specific ancestor. Require it to
	// consume every node and confirm the parent's own path independently.
	prefix := out.path
	copy(prefix[last:last+4], out.path[n-4:n])
	remaining := rawptr(&prefix[0])
	parent: rawptr
	guid := BLOCK_GUID
	if bs.locate_device_path(&guid, &remaining, &parent) != 0 || parent == nil { return .Missing }
	if parent == device || remaining != rawptr(&prefix[last]) { return .Conflict }
	p := device_path(bs, parent)
	count, _, check := path_bounds(p, len(prefix))
	if check != .Captured { return check }
	if count != last+4 { return .Conflict }
	for i in 0..<count { if p[i] != prefix[i] { return .Conflict } }
	disk, health := media_info(bs, parent)
	if health != .Captured { return health }
	if disk.partition != 0 { return .Unsupported }
	out.parent_bytes, out.parent_unit, out.parent_blocks = u16(last), disk.unit, disk.last+1
	out.parent_media = disk.id
	return .Captured
}

capture_origin :: proc "contextless" (bs: ^Boot_Services, device: rawptr, out: ^abi.Boot_Origin) {
	out^ = {version=abi.ORIGIN_VERSION}
	out.status = observe_volume(bs, device, out)
}

// A changed firmware media ID, path or geometry during file reads rules
// out automatic binding even if the final observation looks plausible.
confirm_origin :: proc "contextless" (bs: ^Boot_Services, device: rawptr, out: ^abi.Boot_Origin) {
	if out.status != .Captured { return }
	final: abi.Boot_Origin
	capture_origin(bs, device, &final)
	if final != out^ { out^ = {version=abi.ORIGIN_VERSION, status=.Conflict} }
}
