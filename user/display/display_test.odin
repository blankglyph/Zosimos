#+build !freestanding
package display

import "core:testing"
import "os:abi"
import "os:protocol"

@(test)
query_fill_and_tile_preserve_padding :: proc(t: ^testing.T) {
	pixels: [8]u32
	screen := Scanout{{3, 2, 4, abi.RGBX}, pixels[:]}
	m := abi.Message{op=protocol.PRESENT}
	testing.expect(t, present(&screen, &m, 0) == 0 && m.length == 8)
	extent := transmute([8]u8)protocol.Extent{3,2}
	testing.expect(t, string(m.bytes[:8]) == string(extent[:]))
	testing.expect(t, protocol.encode_rect(&m, {0,0,3,2}, []protocol.RGB{{14,21,32}}))
	testing.expect(t, present(&screen, &m, 0) == 0 && m.length == 0)
	for p, i in pixels { testing.expect(t, p == (i%4 == 3 ? 0 : 0x20150e)) }
	screen.layout.format = abi.BGRX
	colors := []protocol.RGB{{1,2,3}, {4,5,6}, {7,8,9}, {10,11,12}}
	testing.expect(t, protocol.encode_rect(&m, {1,0,2,2}, colors))
	testing.expect(t, present(&screen, &m, 0) == 0)
	testing.expect(t, pixels == {0x20150e, 0x010203, 0x040506, 0, 0x20150e, 0x070809, 0x0a0b0c, 0})
}

@(test)
reject_invalid_rectangles_before_writing :: proc(t: ^testing.T) {
	pixels: [8]u32
	screen := Scanout{{3, 2, 4, abi.BGRX}, pixels[:]}
	m: abi.Message
	red := []protocol.RGB{{255,0,0}}
	for r in ([]protocol.Rect{
		{0,0,0,1}, {0,0,1,0}, {3,0,1,1}, {0,2,1,1}, {1,0,3,2}, {0,1,1,2},
		{1,1,max(u32),1}, {max(u32),0,2,1}, {0,1,1,max(u32)},
	}) {
		testing.expect(t, protocol.encode_rect(&m, r, red))
		testing.expect(t, present(&screen, &m, 0) == abi.INVALID)
	}
	testing.expect(t, protocol.encode_rect(&m, {0,0,2,2}, []protocol.RGB{{1,0,0}, {2,0,0}}))
	testing.expect(t, present(&screen, &m, 0) == abi.INVALID)
	for n in ([]u64{1, 16, 17, 18, 20, 21, 513, max(u64)}) {
		m.length = n
		testing.expect(t, present(&screen, &m, 0) == abi.INVALID)
	}
	testing.expect(t, protocol.encode_rect(&m, {0,0,1,1}, red))
	testing.expect(t, present(&screen, &m, 1) == abi.INVALID)
	m.op = protocol.WRITE
	testing.expect(t, present(&screen, &m, 0) == abi.INVALID)
	testing.expect(t, pixels == {})
}

@(test)
reject_bad_layout_and_bound_tile_capacity :: proc(t: ^testing.T) {
	testing.expect(t, !valid_layout({3,2,4,abi.BGRX}, 7))
	testing.expect(t, !valid_layout({3,2,2,abi.BGRX}, 8))
	testing.expect(t, !valid_layout({3,2,4,0}, 8))
	testing.expect(t, !valid_layout({1,max(u32),max(u32),abi.RGBX}, max(int)))
	m: abi.Message
	tile: [protocol.MAX_PIXELS+1]protocol.RGB
	r := protocol.Rect{0,0,protocol.MAX_PIXELS,1}
	testing.expect(t, !protocol.encode_rect(&m, r, nil))
	testing.expect(t, !protocol.encode_rect(&m, r, tile[:]))
	testing.expect(t, protocol.encode_rect(&m, r, tile[:protocol.MAX_PIXELS]))
	rect, colors, ok := protocol.decode_rect(&m, {protocol.MAX_PIXELS,1})
	testing.expect(t, ok && rect == r && len(colors) == protocol.MAX_PIXELS)
}

@(test)
only_an_offered_recovery_can_resume_presentation :: proc(t: ^testing.T) {
	g: Display_Gate
	version :: protocol.RECOVERY_VERSION
	testing.expect(t, !advance_display(&g, {version, .Resume, .Scene}))
	testing.expect(t, advance_display(&g, {version, .Freeze, .Scene}))
	testing.expect(t, !advance_display(&g, {version, .Resume, .Scene}))
	testing.expect(t, !advance_display(&g, {version, .Offer, .Input}))
	testing.expect(t, advance_display(&g, {version, .Offer, .Scene}))
	testing.expect(t, !advance_display(&g, {version, .Offer, .Scene}))
	testing.expect(t, !advance_display(&g, {version, .Resume, .Desktop}))
	testing.expect(t, advance_display(&g, {version, .Resume, .Scene}) && g == {})
	testing.expect(t, advance_display(&g, {version, .Disable, .Keyboard}))
	testing.expect(t, !advance_display(&g, {version, .Freeze, .Desktop}))
	testing.expect(t, !advance_display(&g, {version, .Resume, .Keyboard}))
}

@(test)
recovery_packets_reject_wrong_version_length_role_and_offers :: proc(t: ^testing.T) {
	m := abi.Message{op=protocol.DISPLAY_STOPPED, length=3}
	m.bytes[0], m.bytes[1], m.bytes[2] = protocol.RECOVERY_VERSION, u8(protocol.Recovery_Action.Freeze), u8(protocol.Stopped.Input)
	_, ok := protocol.recovery_action(&m, 0)
	testing.expect(t, ok)
	_, ok = protocol.recovery_action(&m, 1)
	testing.expect(t, !ok)
	for value, i in ([3]u8{0, 255, u8(protocol.Stopped.Keyboard)}) {
		bad := m
		bad.bytes[i] = value
		_, ok = protocol.recovery_action(&bad, 0)
		testing.expect(t, !ok)
	}
	m.length = 1
	_, ok = protocol.recovery_action(&m, 0)
	testing.expect(t, !ok)
}
