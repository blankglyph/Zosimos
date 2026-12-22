package block

import "os:abi"
import fs "os:storage"
import "os:store"

// An issuer has one fixed controller and child for its lifetime. Keep
// command construction independent of the provider's writable exchange page.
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
	r := grant.region
	return grant.version == fs.BLOCK_GRANT_VERSION && lifetime != 0 && grant.lifetime == lifetime &&
	       fs.valid_region(r) && r.blocks > store.DATA && r.blocks <= store.MAX_BLOCKS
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
