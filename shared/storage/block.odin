package storage

BLOCK :: 0x424c4b
// Init writes the provider's zero-based attempt before the volume ID
// in the unused tail of the private persistent-provider startup packet.
PROVIDER_ATTEMPTS :: 4
PROVIDER_ATTEMPT :: 503
VOLUME_OFFSET :: 504
Block_Request :: struct { op, index, id: u64 }

Mounts :: struct {
	// Index corresponds to a provisioned PCI slot (5, 6, 7).
	volumes: [3]u64,
	collections: [5]u64,
}
