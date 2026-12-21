#+build !freestanding
package protocol

import "core:testing"
import "os:abi"

@(test)
picker_requests_cannot_supply_a_name :: proc(t: ^testing.T) {
	m := abi.Message{op=SAVE_AS_METHOD, length=2}
	m.bytes[0] = SAVE_AS_VERSION
	for action in Save_As_Request {
		m.bytes[1] = u8(action)
		for count in 0..=2 {
			got, ok := save_as_request(&m, count)
			testing.expect(t, got == action && ok == (count == int(action == .Choose || action == .Choose_First)))
		}
	}
	m.bytes[1] = 255
	_, valid := save_as_request(&m, 0)
	testing.expect(t, !valid)
	m.bytes[1] = u8(Save_As_Request.Choose)
	m.length, m.bytes[2] = 3, 'x'
	_, valid = save_as_request(&m, 1)
	testing.expect(t, !valid)
	m.length, m.bytes[0] = 2, SAVE_AS_VERSION+1
	_, valid = save_as_request(&m, 1)
	testing.expect(t, !valid)
	m.bytes[0], m.op = SAVE_AS_VERSION, SHELL_LIFETIME
	_, valid = save_as_request(&m, 1)
	testing.expect(t, !valid)
}
