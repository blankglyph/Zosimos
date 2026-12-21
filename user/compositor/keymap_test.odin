#+build !freestanding
package compositor

import "core:testing"
import "os:protocol"

@(test)
boot_keys_distinguish_press_repeat_and_release :: proc(t: ^testing.T) {
	k: Keymap
	testing.expect(t, translate(&k, {30,2}) == 0)
	testing.expect(t, translate(&k, {30,1}) == 'a')
	testing.expect(t, translate(&k, {30,1}) == 0)
	testing.expect(t, translate(&k, {30,2}) == 'a')
	testing.expect(t, translate(&k, {30,0}) == 0)
	testing.expect(t, translate(&k, {30,2}) == 0)
	testing.expect(t, translate(&k, {128,1}) == 0 && translate(&k, {30,3}) == 0)
}

@(test)
boot_keymap_shortcuts_and_modifiers :: proc(t: ^testing.T) {
	k: Keymap
	translate(&k, {42,1})
	testing.expect(t, translate(&k, {3,1}) == '@')
	testing.expect(t, translate(&k, {30,1}) == 'A')
	translate(&k, {58,1})
	testing.expect(t, translate(&k, {31,1}) == 's')
	translate(&k, {42,0})
	testing.expect(t, translate(&k, {32,1}) == 'D')
	translate(&k, {56,1})
	testing.expect(t, translate(&k, {33,1}) == 0)
	translate(&k, {56,0})
	translate(&k, {97,1})
	testing.expect(t, translate(&k, {27,1}) == 0x1d)
	testing.expect(t, translate(&k, {27,2}) == 0)
	testing.expect(t, translate(&k, {20,1}) == 0x14)
	testing.expect(t, translate(&k, {20,2}) == 0)
	for code in ([2]u16{28, 96}) {
		testing.expect(t, translate(&k, {code,1}) == 0x0e)
		testing.expect(t, translate(&k, {code,2}) == 0)
	}
	testing.expect(t, translate(&k, {49,1}) == 0)
	testing.expect(t, translate(&k, {49,2}) == 0)
	testing.expect(t, translate(&k, {17,1}) == 0x17)
	testing.expect(t, translate(&k, {17,2}) == 0)
}

@(test)
picker_shortcuts_are_single_presses :: proc(t: ^testing.T) {
	k: Keymap
	testing.expect_value(t, translate(&k, {1,1}), protocol.KEY_ESCAPE)
	translate(&k, {29,1})
	testing.expect_value(t, translate(&k, {37,1}), protocol.KEY_SAVE_AS)
	testing.expect_value(t, translate(&k, {37,2}), 0)
	testing.expect_value(t, translate(&k, {31,1}), protocol.KEY_CTRL_S)
	translate(&k, {31,0})
	translate(&k, {42,1})
	testing.expect_value(t, translate(&k, {31,1}), protocol.KEY_SAVE_AS)
	testing.expect_value(t, translate(&k, {31,2}), 0)
}
