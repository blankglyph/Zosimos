package loader

import "os:abi"

// UEFI Graphics Output Protocol, x64. Inspect the current mode without
// switching it or trying to preserve protocol methods after ExitBootServices.
Graphics_Output :: struct {
	query_mode, set_mode, blt: rawptr,
	mode: ^Graphics_Mode,
}
Graphics_Mode :: struct {
	max_mode, current: u32,
	info: ^Graphics_Info,
	info_bytes, base, bytes: u64,
}
Graphics_Info :: struct {
	version, width, height, pixel_format: u32,
	masks: [4]u32,
	pixels_per_scanline: u32,
}
#assert(offset_of(Graphics_Output, mode) == 24)
#assert(offset_of(Graphics_Mode, base) == 24)
#assert(size_of(Graphics_Info) == 36)

framebuffer :: proc "contextless" (mode: ^Graphics_Mode) -> abi.Framebuffer {
	if mode == nil || mode.current >= mode.max_mode || mode.info == nil ||
	   mode.info_bytes < size_of(Graphics_Info) { return {} }
	info := mode.info
	fb := abi.Framebuffer{base=mode.base, bytes=mode.bytes, width=info.width,
	                     height=info.height, stride=info.pixels_per_scanline}
	switch info.pixel_format {
	case 0: fb.format = abi.RGBX
	case 1: fb.format = abi.BGRX
	case: return {} // PixelBitMask, PixelBltOnly or unknown
	}
	if !abi.valid_framebuffer(fb) { return {} }
	return fb
}

boot_display :: proc "contextless" (bs: ^Boot_Services) -> abi.Framebuffer {
	gop := Guid{0x9042a9de, 0x23dc, 0x4a38, {0x96, 0xfb, 0x7a, 0xde, 0xd0, 0x80, 0x51, 0x6a}}
	iface: rawptr
	if bs.locate_protocol(&gop, nil, &iface) != 0 || iface == nil { return {} }
	return framebuffer((cast(^Graphics_Output)iface).mode)
}
