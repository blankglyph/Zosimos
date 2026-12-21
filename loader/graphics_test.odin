#+build !freestanding
package loader

import "core:testing"
import "os:abi"

@(test)
graphics_copies_padded_mode_above_four_gib :: proc(t: ^testing.T) {
	info := Graphics_Info{width=1920, height=1080, pixels_per_scanline=2048}
	mode := Graphics_Mode{max_mode=2, current=1, info=&info, info_bytes=size_of(info),
	                      base=0x1_2000_0000, bytes=2048*1080*4}
	rgb := framebuffer(&mode)
	info.pixel_format = 1
	bgr := framebuffer(&mode)
	info.width = 0
	testing.expect(t, rgb == abi.Framebuffer{mode.base, mode.bytes, 1920, 1080, 2048, abi.RGBX})
	testing.expect(t, bgr == abi.Framebuffer{mode.base, mode.bytes, 1920, 1080, 2048, abi.BGRX})
}

@(test)
graphics_rejects_unusable_modes :: proc(t: ^testing.T) {
	info := Graphics_Info{width=10, height=2, pixels_per_scanline=16}
	mode := Graphics_Mode{max_mode=1, info=&info, info_bytes=size_of(info), base=0x80000000, bytes=128}
	testing.expect(t, framebuffer(nil) == {})
	for format in ([3]u32{2, 3, max(u32)}) {
		info.pixel_format = format
		testing.expect(t, framebuffer(&mode) == {})
	}
	info.pixel_format = 0
	mode.current = 1
	testing.expect(t, framebuffer(&mode) == {})
	mode.current = 0
	mode.info_bytes -= 1
	testing.expect(t, framebuffer(&mode) == {})
	mode.info_bytes = size_of(info)
	mode.info = nil
	testing.expect(t, framebuffer(&mode) == {})
}

@(test)
graphics_rejects_truncated_or_overflowing_ranges :: proc(t: ^testing.T) {
	info := Graphics_Info{width=10, height=2, pixels_per_scanline=16}
	mode := Graphics_Mode{max_mode=1, info=&info, info_bytes=size_of(info), base=0x80000000, bytes=128}
	for base in ([3]u64{0, 0x80000001, max(u64)-127}) {
		mode.base = base
		testing.expect(t, framebuffer(&mode) == {})
	}
	mode.base = 0x80000000
	mode.bytes -= 1
	testing.expect(t, framebuffer(&mode) == {})
	mode.bytes = 128
	info.pixels_per_scanline = 9
	testing.expect(t, framebuffer(&mode) == {})
	info = {width=0, height=1, pixels_per_scanline=0}
	testing.expect(t, framebuffer(&mode) == {})
	info = {width=1, height=0, pixels_per_scanline=1}
	testing.expect(t, framebuffer(&mode) == {})
	// Multiplying the pitch by the height in u64 would wrap to zero.
	info = {width=1, height=1<<31, pixels_per_scanline=1<<31}
	testing.expect(t, framebuffer(&mode) == {})
}
