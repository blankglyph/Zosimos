package abi

// The active boot display only. No firmware pointers survive the handoff.
// Each pixel has four bytes in the named order, with the last byte reserved.
RGBX :: 1
BGRX :: 2
Framebuffer :: struct {
	base, bytes: u64,
	width, height, stride, format: u32, // stride in pixels, including padding
}
#assert(size_of(Framebuffer) == 32)

// Diagnostic QEMU console only. No device or physical addresses in Startup.
BOOT_DISPLAY_SLOT :: 4
DISPLAY_BASE :: 0x6000_0000
DISPLAY_LIMIT :: 64 << 20
Display_Layout :: struct {
	width, height, stride, format: u32,
}

// Validate the complete pitched surface without multiplying untrusted
// dimensions together. The all-zero descriptor means no direct display.
valid_framebuffer :: proc "contextless" (fb: Framebuffer) -> bool {
	if fb.format != RGBX && fb.format != BGRX { return false }
	if fb.base == 0 || fb.base%4 != 0 || fb.bytes > max(u64)-fb.base { return false }
	if fb.width == 0 || fb.height == 0 || fb.stride < fb.width { return false }
	return u64(fb.height) <= fb.bytes / (4*u64(fb.stride))
}
