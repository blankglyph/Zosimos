#+build !freestanding
package display

import "base:runtime"
import "core:fmt"
import "core:testing"
import "os:abi"
import "os:protocol"

when ODIN_TEST && abi.BULK {
	// present links the guest buffer-read path even for an extent query.
	// Host fixtures must never issue a guest call.
	@(export, link_name="invoke")
	display_test_invoke :: proc "c" (number, a, b, c, d: int) -> int {
		context = runtime.default_context()
		fmt.panicf("unexpected guest operation in display host test (%#x)", number)
	}
}

extent_request :: proc(marker: string) -> abi.Message {
	m := abi.Message{op=protocol.PRESENT, length=u64(len(marker))}
	copy(m.bytes[:], transmute([]u8)marker)
	return m
}

@(test)
query_fill_and_tile_preserve_padding :: proc(t: ^testing.T) {
	pixels: [8]u32
	screen := Scanout{{3, 2, 4, abi.RGBX}, pixels[:]}
	m := extent_request(protocol.PRESENT_QUERY)
	testing.expect(t, present(&screen, &m, 0) == 0 && m.length == 8)
	testing.expect(t, m.op == protocol.PRESENT && pixels == {})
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
extent_query_requires_the_exact_marker :: proc(t: ^testing.T) {
	// Pin the wire bytes independently of the constant used by both peers.
	expected :: "\x03\x00" when abi.BULK else "\x01\x00" when abi.GPU_GRID else ""
	testing.expect_value(t, protocol.PRESENT_QUERY, expected)

	pixels := [8]u32{1,2,3,4,5,6,7,8}
	screen := Scanout{{3,2,4,abi.BGRX},pixels[:]}
	for marker in ([?]string{"", "\x01\x00", "\x02\x00", "\x03\x00", "\x01", "\x03",
	                         expected+"\x00", protocol.PRESENT_COMMIT}) {
		if marker == expected { continue }
		m := extent_request(marker)
		rc := present(&screen, &m, 0)
		testing.expectf(t, rc == abi.INVALID, "extent marker %q returned %d, expected INVALID", marker, rc)
	}
	m := extent_request(expected)
	testing.expect(t, present(&screen, &m, 1) == abi.INVALID)
	m = extent_request(expected)
	m.op = protocol.WRITE
	testing.expect(t, present(&screen, &m, 0) == abi.INVALID)
	when abi.GPU_GRID {
		// A size query must leave both images and the pending update alone.
		visible := [8]u32{9,2,3,4,5,6,7,8}
		pair := Scanout_Pair{front=visible[:], hidden=1, changed={0,0,1,1}}
		m = extent_request(expected)
		testing.expect(t, present(&screen, &m, 0, &pair) == 0 && m.length == 8)
		testing.expect(t, pair.changed == {0,0,1,1} && pair.hidden == 1 && visible == {9,2,3,4,5,6,7,8})
	}
	testing.expect(t, pixels == {1,2,3,4,5,6,7,8})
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
standby_offer_requires_a_displayed_stop_and_cannot_undo_disable :: proc(t: ^testing.T) {
	g: Display_Gate
	version :: protocol.RECOVERY_VERSION
	testing.expect(t,!advance_display(&g,{version,.Offer,.Standby}))
	testing.expect(t,advance_display(&g,{version,.Freeze,.Input}))
	testing.expect(t,advance_display(&g,{version,.Freeze,.Standby}))
	testing.expect(t,!advance_display(&g,{version,.Resume,.Standby}))
	testing.expect(t,advance_display(&g,{version,.Offer,.Standby}))
	testing.expect(t,!advance_display(&g,{version,.Resume,.Input}))
	testing.expect(t,advance_display(&g,{version,.Resume,.Standby}) && g == {})
	testing.expect(t,advance_display(&g,{version,.Freeze,.Standby}))
	testing.expect(t,advance_display(&g,{version,.Disable,.Keyboard}))
	testing.expect(t,!advance_display(&g,{version,.Offer,.Standby}))
}

@(test)
recovery_packets_require_matching_version_and_known_action :: proc(t: ^testing.T) {
	m := abi.Message{length=size_of(protocol.Recovery_Packet)}
	m.bytes[0],m.bytes[1],m.bytes[2] = 2,u8(protocol.Recovery_Action.Offer),u8(protocol.Stopped.Input)
	_, ok := protocol.recovery_action(&m,0)
	testing.expect(t,!ok)
	m.bytes[0] = protocol.RECOVERY_VERSION
	for action in ([?]protocol.Recovery_Action{.Offer_Local,.Ask,.Confirm,.Accept}) {
		m.bytes[1] = u8(action)
		p, matched := protocol.recovery_action(&m,0)
		testing.expect(t,matched && p.action == action && p.reason == .Input)
		_, offered := protocol.recovery_action(&m,1)
		testing.expect(t,!offered)
	}
	m.bytes[1] += 1
	_, ok = protocol.recovery_action(&m,0)
	testing.expect(t,!ok)
}

@(test)
local_retry_needs_two_ordered_notices_for_one_stop :: proc(t: ^testing.T) {
	version :: protocol.RECOVERY_VERSION
	g: Display_Gate
	testing.expect(t,advance_display(&g,{version,.Freeze,.Standby}))
	testing.expect(t,!advance_display(&g,{version,.Confirm,.Standby}))
	testing.expect(t,advance_display(&g,{version,.Offer_Local,.Standby}))
	for action in ([?]protocol.Recovery_Action{.Resume,.Offer,.Offer_Local,.Ask,.Accept,.Retry}) {
		testing.expect(t,!advance_display(&g,{version,action,.Standby}))
	}
	testing.expect(t,!advance_display(&g,{version,.Confirm,.Input}))
	testing.expect(t,advance_display(&g,{version,.Confirm,.Standby}))
	testing.expect(t,!advance_display(&g,{version,.Confirm,.Standby}))
	testing.expect(t,advance_display(&g,{version,.Resume,.Standby}) && g == {})
	testing.expect(t,!advance_display(&g,{version,.Confirm,.Standby}))
	testing.expect(t,advance_display(&g,{version,.Freeze,.Input}))
	testing.expect(t,advance_display(&g,{version,.Offer_Local,.Input}))
	testing.expect(t,advance_display(&g,{version,.Disable,.Keyboard}))
	testing.expect(t,!advance_display(&g,{version,.Confirm,.Input}))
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
