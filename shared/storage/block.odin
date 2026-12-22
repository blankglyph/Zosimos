package storage

import "os:abi"

BLOCK :: 0x424c4b
// Init writes the provider's zero-based attempt before the volume ID
// in the unused tail of the private persistent-provider startup packet.
PROVIDER_ATTEMPTS :: 4
PROVIDER_ATTEMPT :: 503
VOLUME_OFFSET :: 504
Block_Request :: struct { op, index, id: u64 }
Block_Info :: struct { rights, transport, last: u64 }
#assert(size_of(Block_Info) == size_of(Block_Request))

// Private trusted boot records. All range quantities are in 4 KiB
// blocks. No request from a provider carries or changes a range.
MOUNTS_VERSION :: 2
BLOCK_GRANT_VERSION :: 1
BLOCK_READ :: 1
BLOCK_WRITE :: 2
Block_Range :: struct {
	medium_blocks, first, blocks, rights: u64,
}
Block_Grant :: struct {
	version: u64,
	lifetime: abi.PCI_Lifetime,
	region: Block_Range,
}

valid_region :: proc "contextless" (r: Block_Range) -> bool {
	return (r.rights == BLOCK_READ || r.rights == BLOCK_READ|BLOCK_WRITE) &&
	       r.blocks > 0 && r.first < r.medium_blocks && r.blocks <= r.medium_blocks-r.first
}

Mounts :: struct {
	version: u64,
	// Index corresponds to a provisioned PCI slot (5, 6, 7).
	volumes: [3]u64,
	collections: [5]u64,
	regions: [3]Block_Range,
}
#assert(size_of(Mounts) == 21*8 && size_of(Block_Grant) <= size_of(abi.Payload))
#assert(offset_of(abi.Startup, data)%align_of(Block_Grant) == 0)
