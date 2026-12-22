#+build !freestanding
package loader

import "core:testing"
import "os:abi"

@(test)
path_capture_requires_one_complete_bounded_instance :: proc(t: ^testing.T) {
	path: [256]u8
	path[0], path[2] = 1, 252
	copy(path[252:], ([]u8{0x7f,0xff,4,0}))
	n, _, state := path_bounds(raw_data(path[:]), len(path))
	testing.expect(t, n == len(path) && state == .Captured)
	for limit in 0..<len(path) {
		length, _, status := path_bounds(raw_data(path[:]), limit)
		testing.expect(t, length == 0 && status == .Oversized)
	}
	path[253] = 1
	_, _, multi := path_bounds(raw_data(path[:]), len(path))
	testing.expect(t, multi == .Unsupported)
	for size in 0..<4 {
		path[2] = u8(size)
		_, _, bad := path_bounds(raw_data(path[:]), len(path))
		testing.expect(t, bad == .Malformed)
	}
	_, _, absent := path_bounds(nil, len(path))
	testing.expect(t, absent == .Missing)
}

Mock_Disk :: struct {
	path: [16]u8,
	media: Block_Media,
	io: Block_IO,
	short: bool,
}

mock_protocol :: proc "c" (handle: rawptr, guid: ^Guid, result: ^rawptr) -> u64 {
	d := cast(^Mock_Disk)handle
	if guid^ == PATH_GUID { result^ = &d.path[0]; return 0 }
	if guid^ == BLOCK_GUID { result^ = &d.io; return 0 }
	return 1
}

// The test uses one parent's identity local to the current test thread.
@(thread_local)
mock_parent: ^Mock_Disk
mock_locate :: proc "c" (guid: ^Guid, remaining: ^rawptr, result: ^rawptr) -> u64 {
	if guid^ != BLOCK_GUID || mock_parent == nil { return 1 }
	p := cast([^]u8)remaining^
	if p[4] != 0x7f || p[5] != 0xff { return 1 }
	if !mock_parent.short { remaining^ = &p[4] }
	result^ = mock_parent
	return 0
}

@(test)
capture_rechecks_the_exact_parent_and_rejects_media_changes :: proc(t: ^testing.T) {
	bs := Boot_Services{handle_protocol=mock_protocol, locate_device_path=mock_locate}
	disk, part: Mock_Disk
	mock_parent = &disk
	defer { mock_parent = nil }
	copy(disk.path[:], ([]u8{1,1,4,0,0x7f,0xff,4,0}))
	copy(part.path[:], ([]u8{1,1,4,0,4,1,4,0,0x7f,0xff,4,0}))
	disk.io.media, part.io.media = &disk.media, &part.media
	disk.media = {id=12, present=1, unit=512, last=99}
	part.media = {id=3, present=1, partition=1, unit=512, last=34}
	o: abi.Boot_Origin
	capture_origin(&bs, &part, &o)
	confirm_origin(&bs, &part, &o)
	testing.expect(t, o.status == .Captured && o.length == 12 && o.parent_bytes == 4)
	testing.expect(t, o.blocks == 35 && o.parent_blocks == 100 && o.unit == 512 && o.parent_unit == 512)
	disk.media.id += 1
	confirm_origin(&bs, &part, &o)
	testing.expect(t, o == abi.Boot_Origin{version=abi.ORIGIN_VERSION, status=.Conflict})
	disk.short = true
	capture_origin(&bs, &part, &o)
	testing.expect(t, o.status == .Conflict)
	disk.short = false
	disk.path[1] += 1
	capture_origin(&bs, &part, &o)
	testing.expect(t, o.status == .Conflict)
	disk.path[1] -= 1
	disk.media.last = max(u64)
	capture_origin(&bs, &part, &o)
	testing.expect(t, o.status == .Malformed)
	disk.io.media = nil
	capture_origin(&bs, &part, &o)
	testing.expect(t, o.status == .Missing)
	part.path[2] = 0
	capture_origin(&bs, &part, &o)
	testing.expect(t, o.status == .Malformed && o.length == 0 && o.path == {})
}
