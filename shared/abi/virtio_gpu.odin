package abi

// Opt-in trusted Q35 fixture only. These are guest physical ranges, not IOVAs.
// The version covers the diagnostic grant independently of the boot record.
GPU_SLOT :: 8
GPU_GRID :: #config(GPU_GRID, false)
OFFLINE_KIT :: GPU_GRID && #config(OFFLINE_KIT, false)
GPU_TIMING :: GPU_GRID && #config(GPU_TIMING, false)
// Version 3 adds two optional pages to the paired grant. The record
// layout is identical and a timing build still accepts version 2.
GPU_TIMING_VERSION :: 3
GPU_TIMING_PAGE :: 34
GPU_GRANT_VERSION :: 2 when GPU_GRID else 1
GPU_IMAGE_BYTES :: 8 << 20
GPU_BYTES :: 2*GPU_IMAGE_BYTES when GPU_GRID else GPU_IMAGE_BYTES
GPU_PAGES :: GPU_BYTES / PAGE
GPU_Range :: struct { address: u64, bytes, reserved: u32 }
GPU_Info :: struct {
	device: Device_Info,
	version, count: u32,
	ranges: [128]GPU_Range,
}
#assert(size_of(GPU_Info) <= PAGE && GPU_BYTES <= DISPLAY_LIMIT)
#assert(size_of(GPU_Range) == 16)
