#+build !freestanding
package block

import "core:testing"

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
