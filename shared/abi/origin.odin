package abi

// The upper word versions the private loader layout. Reject older handoffs
// before reading the new field, without changing the native syscall ABI.
BOOT_VERSION :: (2<<32) | VERSION
ORIGIN_VERSION :: 1

Origin_Status :: enum u8 {
	Missing,
	Captured,
	Malformed,
	Oversized,
	Unsupported,
	Conflict,
}

// One complete device path including End Entire, never a filename or
// firmware pointer. parent_bytes counts the verified whole-disk prefix
// without its end node. Capacities use the corresponding logical block.
Boot_Origin :: struct {
	version: u32,
	status: Origin_Status,
	partition: u8,
	length, parent_bytes: u16,
	unit, parent_unit: u32,
	media, parent_media: u32, // Compare only across the loader's own file reads.
	blocks, parent_blocks: u64,
	path: [256]u8,
}

// Private diagnostic request. Only the three fixture slots 5..7 are
// disclosed to the resolver. They convey no right to use those devices.
Origin_Sample :: struct {
	origin: Boot_Origin,
	slots: [3]PCI_Observation,
}
#assert(size_of(Origin_Sample) <= size_of(Payload))
#assert(offset_of(Startup, data)%align_of(Origin_Sample) == 0)
