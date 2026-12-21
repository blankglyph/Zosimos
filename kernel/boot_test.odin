#+build !freestanding
package kernel

import "core:testing"
import "os:abi"

@(test)
boot_accepts_headless_and_rechecks_optional_display :: proc(t: ^testing.T) {
	boot := abi.Boot{magic=abi.MAGIC, version=abi.VERSION}
	testing.expect(t, valid_handoff(&boot))
	boot.version -= 1
	testing.expect(t, !valid_handoff(&boot))
	boot.version = abi.VERSION
	boot.display = {base=0x100000004, bytes=8192, width=1024, height=2, stride=1024, format=abi.RGBX}
	testing.expect(t, valid_handoff(&boot))
	boot.display.bytes -= 1
	testing.expect(t, !valid_handoff(&boot))
	boot.display = {width=1}
	testing.expect(t, !valid_handoff(&boot))
}

@(test)
scanout_reserves_only_intersecting_frames :: proc(t: ^testing.T) {
	p := u64(abi.PAGE)
	fb := abi.Framebuffer{base=2*p+4, bytes=p, width=1024, height=1, stride=1024, format=abi.BGRX}
	testing.expect(t, !display_page({}, 2*p))
	testing.expect(t, !display_page(fb, p))
	testing.expect(t, display_page(fb, 2*p))
	testing.expect(t, display_page(fb, 3*p))
	testing.expect(t, !display_page(fb, 4*p))
	fb.base = 2*p
	testing.expect(t, !display_page(fb, p))
	testing.expect(t, !display_page(fb, 3*p))
}

@(test)
display_grant_requires_matching_pixel_bar :: proc(t: ^testing.T) {
	bar :: u32(0x80000008)
	size :: u64(abi.DISPLAY_LIMIT)
	fb := abi.Framebuffer{base=0x80000000, bytes=size, width=1024, height=2, stride=1025, format=abi.BGRX}
	testing.expect(t, display_pages(fb, bar, size) == 3) // Round the pitched extent, not the BAR.
	testing.expect(t, display_pages(fb, bar, size/2) == 0)
	testing.expect(t, display_pages(fb, bar-8, size) == 0)
	testing.expect(t, display_pages(fb, bar+4, size) == 0)
	testing.expect(t, display_pages(fb, bar+0x4000000, size) == 0)
	fb.bytes = size+1
	testing.expect(t, display_pages(fb, bar, size) == 0)
	fb.bytes = 8192
	testing.expect(t, display_pages(fb, bar, size) == 0)
	fb.bytes = size
	fb.base = 0x40000000
	testing.expect(t, display_pages(fb, 0x40000008, size) == 0)
	fb.base = 0xfc000000
	testing.expect(t, display_pages(fb, 0xfc000008, size) == 0)
	fb.base = 0x80001000
	testing.expect(t, display_pages(fb, 0x80001008, size) == 0)
}

@(test)
device_slots_isolate_input_from_disk_and_gpu_grants :: proc(t: ^testing.T) {
	for slot in 5..=7 { testing.expect(t, device_index(u64(slot)) == slot-5) }
	testing.expect(t, device_index(abi.KEYBOARD_SLOT) == 3)
	testing.expect(t, device_index(abi.POINTER_SLOT) == 5 && GPU_INDEX == 4)
	for slot in ([]u64{abi.KEYBOARD_SLOT, abi.POINTER_SLOT}) {
		testing.expect(t, input_class(slot, 0x0900) == (slot == abi.KEYBOARD_SLOT))
		testing.expect(t, input_class(slot, 0x0902) == (slot == abi.POINTER_SLOT))
		testing.expect(t, input_class(slot, 0x0980) == (slot == abi.POINTER_SLOT))
		testing.expect(t, !input_class(slot, 0x0108))
	}
	for slot in ([]u64{0, abi.BOOT_DISPLAY_SLOT, abi.GPU_SLOT, 10, max(u64)}) {
		testing.expect(t, device_index(slot) == -1)
	}
}
