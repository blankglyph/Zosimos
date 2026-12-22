#+build !freestanding
package kernel

import "core:testing"

// Fixtures are raw little-endian words laid out by hand from the UEFI
// definition: a u32 Type, four padding bytes, then four u64 fields.
@(test)
descriptor_type_ignores_adjacent_padding :: proc(t: ^testing.T) {
	Case :: struct { word: u64, usable: bool }
	cases := [?]Case{
		{0x00000000_00000007, true},
		{0xa5a5a5a5_00000007, true},
		{0xa5a5a5a5_00000004, false},
		{0x00000007_00000004, false}, // A conventional type only in the padding.
	}
	for c in cases {
		raw := [5]u64{c.word, 0x1122000, 0x3344000, 0x55, 0x66}
		// The same cast and comparison as memory_init.
		d := cast(^Descriptor)uintptr(&raw)
		testing.expectf(t, (d.kind == 7) == c.usable, "type word %x: kind %x", c.word, d.kind)
		testing.expect_value(t, d.physical, 0x1122000)
		testing.expect_value(t, d.virtual, 0x3344000)
		testing.expect_value(t, d.pages, 0x55)
		testing.expect_value(t, d.attributes, 0x66)
	}
}

@(test)
descriptor_keeps_its_prefix_at_a_longer_stride :: proc(t: ^testing.T) {
	testing.expect_value(t, size_of(Descriptor), 40)
	testing.expect_value(t, align_of(Descriptor), 8)
	testing.expect_value(t, offset_of(Descriptor, kind), 0)
	testing.expect_value(t, offset_of(Descriptor, physical), 8)
	testing.expect_value(t, offset_of(Descriptor, virtual), 16)
	testing.expect_value(t, offset_of(Descriptor, pages), 24)
	testing.expect_value(t, offset_of(Descriptor, attributes), 32)

	// Firmware may append fields, so entries can be further apart than the prefix.
	STRIDE :: 48
	raw := [12]u64{
		0x00000000_00000004, 0x1001000, 0x2002000, 0x31, 0x41, 0xbad00007,
		0x5a5a5a5a_00000007, 0x5005000, 0x6006000, 0x71, 0x81, 0xbad00007,
	}
	first := cast(^Descriptor)uintptr(&raw)
	second := cast(^Descriptor)(uintptr(&raw)+STRIDE)
	testing.expect(t, first.kind != 7)
	testing.expect_value(t, first.physical, 0x1001000)
	testing.expectf(t, second.kind == 7, "kind %x", second.kind)
	testing.expect_value(t, second.physical, 0x5005000)
	testing.expect_value(t, second.virtual, 0x6006000)
	testing.expect_value(t, second.pages, 0x71)
	testing.expect_value(t, second.attributes, 0x81)
}
