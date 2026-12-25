#+build !freestanding
package block

import "core:testing"
import fs "os:storage"
import "os:store"

// A small medium with a table written independently of the checker's reads.
MEDIUM :: 64
@(thread_local) medium: [MEDIUM]store.Page
@(thread_local) unreadable: int
@(thread_local) fetched: store.Page

fetch :: proc "contextless" (block: u64) -> ^store.Page {
	if block >= MEDIUM || int(block) == unreadable { return nil }
	fetched = medium[block]
	return &fetched
}

DISK :: [16]u8{1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16}
OURS :: [16]u8{0=0xaa,15=1}

seal :: proc(h: ^GPT_Header) {
	h.crc = 0
	h.crc = crc32(0, (cast(^[92]u8)h)[:])
}

// Entries sit at both ends. Partition blocks: 8-15 other, 16-39 ours, 40-47 other.
partitioned :: proc(per_block: u32, change: proc(h: ^GPT_Header, e: []GPT_Entry) = nil) {
	medium, unreadable = {}, -1
	bytes := (cast(^[MEDIUM*4096]u8)&medium)[:]
	sector, sectors := 4096/int(per_block), MEDIUM*u64(per_block)
	bytes[510], bytes[511] = 0x55, 0xaa
	bytes[446+4], bytes[446+8] = 0xee, 1
	entries: [GPT_ENTRIES]GPT_Entry
	n := u64(per_block)
	entries[0] = {type={0=1}, id={0=1}, first=8*n, last=16*n-1}
	entries[3] = {type={0=1}, id=OURS, first=16*n, last=40*n-1}
	entries[9] = {type={0=1}, id={0=2}, first=40*n, last=48*n-1}
	h := GPT_Header{signature=GPT_SIGNATURE, revision=0x10000, size=92, lba=1, other=sectors-1,
	                first=8*n, last=56*n-1, disk=DISK, entries=2, count=GPT_ENTRIES, entry_size=128}
	if change != nil { change(&h, entries[:]) }
	table := (cast(^[GPT_ENTRIES*128]u8)&entries)[:]
	h.entries_crc = crc32(0, table)
	copy(bytes[int(h.entries)*sector:], table)
	seal(&h)
	copy(bytes[sector:], (cast(^[92]u8)&h)[:])
	h.lba, h.other, h.entries = h.other, h.lba, sectors-1-u64(GPT_ENTRIES*128/sector)
	copy(bytes[int(h.entries)*sector:], table)
	seal(&h)
	copy(bytes[int(sectors-1)*sector:], (cast(^[92]u8)&h)[:])
}

RANGE :: fs.Block_Range{MEDIUM,16,20,3}
LAYOUT :: fs.Block_Layout{.GPT,DISK,OURS}

@(test)
layout_accepts_only_the_recorded_partition :: proc(t: ^testing.T) {
	testing.expect(t, crc32(0, transmute([]u8)string("123456789")) == 0xcbf43926)
	testing.expect(t, crc32(crc32(0, {1,2}), {3}) == crc32(0, {1,2,3}))
	for per_block in ([]u32{8,1}) {
		partitioned(per_block)
		testing.expect(t, check_layout(LAYOUT, RANGE, per_block, fetch))
		// Within the partition, starting where it starts, and no further.
		for r in ([]fs.Block_Range{{MEDIUM,15,20,3}, {MEDIUM,17,20,3}, {MEDIUM,16,25,3}, {MEDIUM,8,8,3}, {MEDIUM+1,16,20,3}}) {
			testing.expect(t, !check_layout(LAYOUT, r, per_block, fetch))
		}
		testing.expect(t, check_layout(LAYOUT, {MEDIUM,16,24,3}, per_block, fetch))
		wrong := LAYOUT
		wrong.partition[1] = 9
		testing.expect(t, !check_layout(wrong, RANGE, per_block, fetch))
		wrong = LAYOUT
		wrong.disk[1] = 9
		testing.expect(t, !check_layout(wrong, RANGE, per_block, fetch))
		// An image that owns its medium never starts on a partitioned one.
		testing.expect(t, !check_layout({kind=.Raw}, RANGE, per_block, fetch))
		testing.expect(t, !check_layout({kind=.Raw}, {MEDIUM,0,20,3}, per_block, fetch))
		testing.expect(t, !check_layout({}, RANGE, per_block, fetch))
		medium = {}
		testing.expect(t, check_layout({kind=.Raw}, RANGE, per_block, fetch) && !check_layout(LAYOUT, RANGE, per_block, fetch))
		medium[0][510], medium[0][511], medium[0][450] = 0x55, 0xaa, 0x83
		testing.expect(t, !check_layout({kind=.Raw}, RANGE, per_block, fetch))
	}
}

@(test)
layout_refuses_damage_anywhere_in_either_copy :: proc(t: ^testing.T) {
	for per_block in ([]u32{8,1}) {
		partitioned(per_block)
		sector := 4096/int(per_block)
		end := (MEDIUM*int(per_block)-1)*sector
		table := GPT_ENTRIES*128
		bytes := (cast(^[MEDIUM*4096]u8)&medium)[:]
		for at in ([]int{510, 450, sector, sector+40, sector+80, 2*sector, 2*sector+3*128+32, 2*sector+table-1,
		                 end-table, end-table+3*128+40, end-1, end, end+48, end+91}) {
			bytes[at] ~= 1
			testing.expectf(t, !check_layout(LAYOUT, RANGE, per_block, fetch), "byte %v", at)
			bytes[at] ~= 1
		}
		testing.expect(t, check_layout(LAYOUT, RANGE, per_block, fetch))
		bytes[466] = 0x83 // A second, conventional record beside the protective one.
		testing.expect(t, !check_layout(LAYOUT, RANGE, per_block, fetch))
		bytes[466] = 0
		for block in ([]int{0, sector/4096, 2*sector/4096, (end-table)/4096, MEDIUM-1}) {
			unreadable = block
			testing.expect(t, !check_layout(LAYOUT, RANGE, per_block, fetch))
		}
		unreadable = -1
	}
}

@(test)
layout_refuses_well_sealed_but_unsafe_tables :: proc(t: ^testing.T) {
	Change :: proc(h: ^GPT_Header, e: []GPT_Entry)
	for change, i in ([]Change{
		proc(h: ^GPT_Header, e: []GPT_Entry) { e[9].first -= 1 }, // overlaps our end
		proc(h: ^GPT_Header, e: []GPT_Entry) { e[0].last += 1 }, // overlaps our start
		proc(h: ^GPT_Header, e: []GPT_Entry) { e[20] = e[0]; e[20].id[5] = 1 }, // others overlap
		proc(h: ^GPT_Header, e: []GPT_Entry) { e[9].id = OURS }, // two with our identifier
		proc(h: ^GPT_Header, e: []GPT_Entry) { e[3].type = {} }, // ours is unused
		proc(h: ^GPT_Header, e: []GPT_Entry) { e[3].last = e[3].first-1 },
		proc(h: ^GPT_Header, e: []GPT_Entry) { e[0].first = 2 }, // inside the table
		proc(h: ^GPT_Header, e: []GPT_Entry) { h.last = e[9].last-1 },
		proc(h: ^GPT_Header, e: []GPT_Entry) { h.first = 3; e[0].first = 3 },
		proc(h: ^GPT_Header, e: []GPT_Entry) { h.last = max(u64) },
		proc(h: ^GPT_Header, e: []GPT_Entry) { h.count = 0 },
		proc(h: ^GPT_Header, e: []GPT_Entry) { h.count = 129 },
		proc(h: ^GPT_Header, e: []GPT_Entry) { h.entry_size = 256 },
		proc(h: ^GPT_Header, e: []GPT_Entry) { h.revision = 0x20000 },
		proc(h: ^GPT_Header, e: []GPT_Entry) { h.reserved = 1 },
		proc(h: ^GPT_Header, e: []GPT_Entry) { h.other -= 1 },
	}) {
		for per_block in ([]u32{8,1}) {
			partitioned(per_block, change)
			testing.expectf(t, !check_layout(LAYOUT, RANGE, per_block, fetch), "case %v, %v sectors", i, per_block)
		}
	}
}

@(test)
drive_children_are_classified_before_use :: proc(t: ^testing.T) {
	testing.expect(t, port_device(0x123, 0x101) == .Disk && port_device(0x113, 0xeb140101) == .Other)
	testing.expect(t, port_device(0, 0x101) == .Empty && port_device(4, 0x101) == .Empty)
	for status in ([]u32{1,0x101,2,5}) { testing.expect(t, port_device(status, 0x101) == .Unknown) }
	for signature in ([]u32{0x96690101,0,max(u32)}) { testing.expect(t, port_device(0x123, signature) == .Unknown) }
	ns: store.Page
	testing.expect(t, nvme_unique(&ns) == {})
	ns[120], ns[127] = 5, 6
	testing.expect(t, nvme_unique(&ns) == {0=5,7=6})
	ns[104] = 7
	testing.expect(t, nvme_unique(&ns) == {0=7})
	recorded := fs.drive_identity(.NVMe, 2, {0='A'}, {}, {0=7})
	other := recorded
	other.child = 1
	testing.expect(t, fs.same_drive(recorded, recorded) && !fs.same_drive(recorded, other))
	other = recorded
	other.unique = {0=8} // Same number and size, created again.
	testing.expect(t, !fs.same_drive(recorded, other))
}
