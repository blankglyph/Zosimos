package block

import "os:abi"
import fs "os:storage"
import "os:store"

// One drive behind the controller. Volumes in separate partitions share it.
Unit :: struct {
	child: u32, // SATA port or NVMe namespace
	lane: int, // the part of the command pages that serves a SATA port
	sectors: u64,
	per_block: u32,
	transport: u64,
}
Volume :: struct {
	state: enum { Absent, Shared, Refused, Found, Held },
	done: bool, // a completion waits for its provider
	serving: bool, // a provider has used it since this driver started
	unit: Unit,
	window: Window,
	last: u64,
	completion: int,
}

// A drive has answered. Offer it to every volume that recorded this identity.
match_drive :: proc "contextless" (held: []Volume, expected: []fs.Block_Volume, found: fs.Drive_Identity, unit: Unit) {
	for &v, i in held {
		if !fs.same_drive(expected[i].drive, found) { continue }
		v.state, v.unit = .Found if v.state == .Absent else .Shared, unit
	}
}

// Volumes on one drive need separate partitions, each with its own range.
// Refuse both sides of an overlap. Neither has a better claim.
refuse_overlaps :: proc "contextless" (held: []Volume, expected: []fs.Block_Volume) {
	clash: [fs.VOLUMES]bool
	for a, i in held {
		for b, j in held[:i] {
			if a.state != .Found || b.state != .Found || a.unit.child != b.unit.child { continue }
			x, y := expected[i], expected[j]
			apart := x.region.first >= y.region.first+y.region.blocks || y.region.first >= x.region.first+x.region.blocks
			if !apart || x.layout.kind != .GPT || y.layout.kind != .GPT || x.layout.partition == y.layout.partition { clash[i], clash[j] = true, true }
		}
	}
	for &v, i in held { if clash[i] { v.state = .Refused } }
}

// Keep command construction independent of a provider's writable exchange page.
Window :: struct {
	region: fs.Block_Range,
	sectors_per_block: u32,
}
Command :: struct {
	op: store.Operation,
	lba: u64,
	count: u32,
}

valid_grant :: proc "contextless" (grant: fs.Block_Grant, lifetime: abi.PCI_Lifetime) -> bool {
	if grant.version != fs.BLOCK_GRANT_VERSION || lifetime == 0 || grant.lifetime != lifetime { return false }
	used := 0
	for v in grant.volumes {
		if v == {} { continue }
		r := v.region
		if v.layout.kind == .None || !fs.valid_region(r) || r.blocks <= store.DATA || r.blocks > store.MAX_BLOCKS { return false }
		used += 1
	}
	return used > 0
}

// Raw capacity is in the controller's own units. Reject partial blocks,
// unrepresentable ATA addresses and a different capacity after reset.
bind_window :: proc "contextless" (r: fs.Block_Range, sectors: u64, per_block: u32, ata48: bool) -> (Window, bool) {
	if !fs.valid_region(r) || per_block != 1 && per_block != 8 ||
	   ata48 && sectors > 1<<48 || sectors%u64(per_block) != 0 ||
	   sectors/u64(per_block) != r.medium_blocks { return {}, false }
	return {r,per_block}, true
}

// Check the last sector as well as the first before narrowing any fields.
sector_address :: proc "contextless" (index: u64, sectors: u32) -> (u64, bool) {
	if sectors != 1 && sectors != 8 || index > max(u64)/u64(sectors) { return 0, false }
	return index*u64(sectors), true
}

plan_command :: proc "contextless" (w: Window, request: fs.Block_Request, last: u64) -> (Command, bool) {
	r := w.region
	if request.id <= last || request.op > u64(store.Operation.Flush) || !fs.valid_region(r) ||
	   request.index >= r.blocks { return {}, false }
	op := store.Operation(request.op)
	if op != .Read && r.rights&fs.BLOCK_WRITE == 0 { return {}, false }
	if op == .Flush {
		// Flush applies to this device. It has no caller-selected LBA.
		return {op=.Flush}, request.index == 0
	}
	// valid_region proved first+blocks fits inside the exact medium.
	lba, ok := sector_address(r.first+request.index, w.sectors_per_block)
	if !ok { return {}, false }
	return {op, lba, w.sectors_per_block}, true
}
