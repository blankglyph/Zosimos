#+build !freestanding
package origin

import "core:testing"
import "os:abi"

sample_disk :: proc() -> abi.Origin_Sample {
	s: abi.Origin_Sample
	s.slots[0] = {27, 0x10421af4, 0x01000001}
	s.slots[1] = {42, 0x10421af4, 0x01000001}
	s.origin = {
		version=abi.ORIGIN_VERSION, status=.Captured, length=64, parent_bytes=18,
		partition=1, unit=512, parent_unit=512, blocks=131072, parent_blocks=135168,
	}
	p := &s.origin.path
	copy(p[:], ([]u8{2,1,12,0,0xd0,0x41,3,10,0,0,0,0,1,1,6,0,0,5,4,1,42,0}))
	p[22], p[27], p[36] = 1, 8, 2
	p[42], p[58], p[59] = 37, 2, 2
	copy(p[60:], ([]u8{0x7f,0xff,4,0}))
	return s
}

@(test)
same_partition_signature_follows_the_route :: proc(t: ^testing.T) {
	s := sample_disk()
	for slot in 5..=6 {
		s.origin.path[17] = u8(slot)
		c, status := resolve(&s)
		testing.expect(t, status == .Captured && c == Candidate{s.slots[slot-5].lifetime,2048,131072,512})
	}
	// Never fall back to the first disk, even with a matching ID.
	s.slots[1].lifetime = 0
	none, missing := resolve(&s)
	testing.expect(t, missing == .Missing && none == {})
	s.slots[1] = s.slots[0]
	_, conflict := resolve(&s)
	testing.expect(t, conflict == .Conflict)
}

@(test)
whole_disk_has_no_parent_or_partition :: proc(t: ^testing.T) {
	s := sample_disk()
	o := &s.origin
	copy(o.path[18:22], o.path[60:64])
	o.length, o.partition, o.parent_unit, o.parent_bytes, o.parent_blocks = 22,0,0,0,0
	c, status := resolve(&s)
	testing.expect(t, status == .Captured && c == Candidate{27,0,131072,512})
	o.parent_unit = 512
	_, invalid := resolve(&s)
	testing.expect(t, invalid == .Conflict)
}

@(test)
reject_incomplete_or_unrecognized_paths :: proc(t: ^testing.T) {
	for size in 0..=257 {
		if size == 64 { continue }
		s := sample_disk()
		s.origin.length = u16(size)
		c, status := resolve(&s)
		testing.expect(t, status != .Captured && c == {})
	}
	for i in ([]int{0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,58,59,60,61,62,63}) {
		s := sample_disk()
		s.origin.path[i] = 0xfe
		c, status := resolve(&s)
		testing.expect(t, status != .Captured && c == {})
	}
	for failure in ([]abi.Origin_Status{.Missing,.Malformed,.Unsupported,.Oversized,.Conflict}) {
		s := sample_disk()
		s.origin.status = failure
		c, status := resolve(&s)
		testing.expect(t, status == failure && c == {})
	}
}

@(test)
reject_conflicting_geometry_or_inventory :: proc(t: ^testing.T) {
	for i in 0..<13 {
		s := sample_disk()
		o := &s.origin
		switch i {
		case 0: o.version += 1
		case 1: o.unit = 4096
		case 2: o.parent_bytes -= 1
		case 3: o.blocks -= 1
		case 4: o.parent_blocks = 2048+131072-1
		case 5: o.parent_blocks = max(u64)
		case 6: o.path[27] = 0
		case 7: o.path[33] = 0xff
		case 8: o.path[22] = 0
		case 9: o.partition = 0
		case 10: s.slots[0].id = 0x10411af4
		case 11: s.slots[0].class_revision = 0x02000000
		case 12: o.blocks = 0
		}
		c, status := resolve(&s)
		testing.expect(t, status != .Captured && c == {})
	}
}
