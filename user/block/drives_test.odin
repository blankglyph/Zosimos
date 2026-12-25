#+build !freestanding
package block

import "core:testing"
import fs "os:storage"

// Exercise the shared translation followed by the actual NVMe encoder.
nvme_range :: proc(index: u64, sectors: u32) -> ([3]u32, bool) {
	lba, ok := sector_address(index, sectors)
	if !ok { return {}, false }
	return nvme_words(lba, sectors), true
}

@(test)
nvme_keeps_device_and_disk_addresses_independent :: proc(t: ^testing.T) {
	words, ok := nvme_range((3<<29)+1, 8)
	testing.expect(t, ok)
	cmd := nvme_command(7, 1, 1, 0x2_0000_1000, words[0], words[1], words[2])
	testing.expect(t, cmd == [16]u32{0x70001, 1, 0, 0, 0, 0, 0x1000, 2, 0, 0, 8, 3, 7, 0, 0, 0})
}

@(test)
nvme_uses_both_lba_words :: proc(t: ^testing.T) {
	for sectors in ([2]u32{8, 1}) {
		// First 4 KiB block requiring CDW11 at 2 TiB or 16 TiB.
		boundary := u64(1<<32)/u64(sectors)
		last := max(u32)-(sectors-1)
		before, ok := nvme_range(boundary-1, sectors)
		testing.expect(t, ok && before == [3]u32{last, 0, sectors-1})
		at, valid := nvme_range(boundary, sectors)
		testing.expect(t, valid && at == [3]u32{0, 1, sectors-1})
		after, next := nvme_range(boundary+1, sectors)
		testing.expect(t, next && after == [3]u32{sectors, 1, sectors-1})
		end, fits := nvme_range(max(u64)/u64(sectors), sectors)
		testing.expect(t, fits && end == [3]u32{last, max(u32), sectors-1})
	}
}

@(test)
nvme_rejects_unrepresentable_ranges :: proc(t: ^testing.T) {
	_, overflow := nvme_range(max(u64)/8+1, 8)
	testing.expect(t, !overflow)
	for sectors in ([3]u32{0, 2, 16}) {
		_, valid := nvme_range(0, sectors)
		testing.expect(t, !valid)
	}
}

@(test)
drive_identity_needs_real_text :: proc(t: ^testing.T) {
	words := [10]u16{0x5a31, 0x2020, 0x2020, 0x2020, 0x2020, 0x2020, 0x2020, 0x2020, 0x2020, 0x2020}
	serial: [20]u8
	ata_text(words[:], serial[:])
	testing.expect(t, string(serial[:3]) == "Z1 ")
	id := fs.drive_identity(.ATA, 0, serial)
	testing.expect(t, fs.same_drive(id, id))
	other := id
	other.child = 1
	testing.expect(t, !fs.same_drive(id, other))
	blank: [20]u8
	testing.expect(t, fs.drive_identity(.Virtio, 0, blank).kind == .None && !fs.same_drive({}, {}))
	for &c in blank { c = ' ' }
	testing.expect(t, fs.drive_identity(.NVMe, 1, blank).kind == .None)
	hidden := serial
	hidden[4], hidden[5] = 0, 'x'
	testing.expect(t, fs.drive_identity(.ATA, 0, hidden).kind == .None)
}

// The emulator only offers 512-byte SATA sectors, so check the report itself.
@(test)
sata_reads_sector_size_and_required_commands :: proc(t: ^testing.T) {
	words: [256]u16
	words[83], words[100], words[103] = 0x2400, 0x1234, 1
	words[10], words[27] = 0x4120, 0x4d20 // "A " and "M "
	testing.expect(t, sata_details(&words) == 1<<48|0x1234 && sector_count == 8 && reported.kind == .ATA)
	words[106] = 0x6003 // 512-byte sectors on 4 KiB physical blocks
	testing.expect(t, sata_details(&words) != 0 && sector_count == 8)
	words[106], words[117] = 0x5000, 2048 // native 4 KiB
	testing.expect(t, sata_details(&words) != 0 && sector_count == 1)
	for size in ([][2]u16{{1024,0},{0,1},{2048,1},{2056,0}}) {
		words[117], words[118] = size[0], size[1]
		testing.expect(t, sata_details(&words) == 0)
	}
	words[106] = 0
	for missing in ([]u16{0, 0x2000, 0x0400}) { // No durable flush or no 48-bit addresses.
		words[83] = missing
		testing.expect(t, sata_details(&words) == 0 && reported.kind == .None)
	}
}
