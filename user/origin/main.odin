package origin

import "os:abi"
import rt "os:native"

// One-shot diagnostic for the single-root, direct Virtio fixtures. The
// result names a candidate, never a data range or a right to attach.
Candidate :: struct {
	lifetime: abi.PCI_Lifetime,
	first, blocks: u64,
	unit: u32,
}

little64 :: proc "contextless" (p: []u8) -> u64 {
	x: u64
	for i in 0..<8 { x |= u64(p[i]) << u32(8*i) }
	return x
}

// Parse only complete paths for the supported topology. In particular
// never search an unknown path for a familiar PCI or partition node.
resolve :: proc "contextless" (sample: ^abi.Origin_Sample) -> (Candidate, abi.Origin_Status) {
	o := &sample.origin
	if o.version != abi.ORIGIN_VERSION { return {}, .Unsupported }
	if o.status != .Captured { return {}, o.status }
	if o.length < 4 || int(o.length) > len(o.path) || o.partition > 1 { return {}, .Malformed }
	p := o.path[:o.length]
	end := len(p)-4
	if p[end] != 0x7f || p[end+1] != 0xff || p[end+2] != 4 || p[end+3] != 0 { return {}, .Malformed }
	// ACPI root PNP0A03 or PNP0A08 with UID 0 followed by one PCI node.
	if end < 18 || p[0] != 2 || p[1] != 1 || p[2] != 12 || p[3] != 0 ||
	   p[4] != 0xd0 || p[5] != 0x41 || p[6] != 3 && p[6] != 8 || p[7] != 10 ||
	   p[8] != 0 || p[9] != 0 || p[10] != 0 || p[11] != 0 ||
	   p[12] != 1 || p[13] != 1 || p[14] != 6 || p[15] != 0 || p[16] != 0 {
		return {}, .Unsupported
	}
	slot := int(p[17])-5
	if slot < 0 || slot >= len(sample.slots) { return {}, .Unsupported }
	f := sample.slots[slot]
	if f.lifetime == 0 { return {}, .Missing }
	if f.id != 0x10421af4 || f.class_revision>>16 != 0x0100 { return {}, .Conflict }
	for other, i in sample.slots {
		if i != slot && other.lifetime == f.lifetime { return {}, .Conflict }
	}
	if o.unit != 512 && o.unit != 4096 { return {}, .Unsupported }
	if o.blocks == 0 || o.blocks > max(u64)/u64(o.unit) { return {}, .Malformed }
	c := Candidate{lifetime=f.lifetime, blocks=o.blocks, unit=o.unit}
	if o.partition == 0 {
		if end != 18 || o.parent_bytes != 0 || o.parent_unit != 0 || o.parent_blocks != 0 || o.parent_media != 0 { return {}, .Conflict }
		return c, .Captured
	}
	// Exactly one 42-byte GPT hard drive node. Copied GUIDs cannot
	// distinguish two drives and play no part in choosing a route.
	if end != 60 || p[18] != 4 || p[19] != 1 || p[20] != 42 || p[21] != 0 ||
	   p[58] != 2 || p[59] != 2 { return {}, .Unsupported }
	if o.parent_bytes != 18 || o.parent_unit != o.unit ||
	   o.parent_blocks > max(u64)/u64(o.unit) { return {}, .Conflict }
	if p[22] == 0 && p[23] == 0 && p[24] == 0 && p[25] == 0 { return {}, .Malformed }
	c.first = little64(p[26:34])
	if c.first == 0 || c.first >= o.parent_blocks || c.blocks > o.parent_blocks-c.first ||
	   c.blocks != little64(p[34:42]) { return {}, .Conflict }
	return c, .Captured
}

@(export=ODIN_OS == .Freestanding)
user_main :: proc "c" () -> ! {
	start := rt.startup()
	if start.bundle_size != 0 || start.data_len != size_of(abi.Origin_Sample) { rt.exit(abi.DENIED) }
	sample := cast(^abi.Origin_Sample)&start.data[0]
	c, status := resolve(sample)
	if status != .Captured { rt.exit(-100-int(status)) }
	if rt.invoke(abi.SYS_ATTACH, abi.SELF, 5, 0, int(c.lifetime)) != abi.DENIED ||
	   rt.invoke(abi.PCI_CHECK_LOCAL_RESET) != abi.DENIED { rt.exit(abi.DENIED) }
	rt.exit(int(c.lifetime))
}
