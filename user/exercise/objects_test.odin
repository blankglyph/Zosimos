#+build !freestanding
package exercise

import "core:testing"
import "os:abi"

@(test)
object_requests_use_session_rights :: proc(t: ^testing.T) {
	service := Object_Service{values={'a', 'b'}}
	// Same low word. A comparison that truncates the method aliases them.
	writer := u64(0x8000_0000_0000_0007)
	reader := u64(7)
	service.sessions[0] = {root=2, method=writer, object='A', writable=true}
	service.sessions[1] = {root=3, method=reader, object='A'}
	m := abi.Message{op=writer, length=3, bytes={0='w', 1='A', 2='x'}}
	testing.expect_value(t, object_request(&service, &m), 0)
	want := [2]u8{'x', 'b'}
	testing.expect(t, service.values == want)
	m.bytes[2] = '!'
	m.op = reader
	testing.expect_value(t, object_request(&service, &m), abi.DENIED)
	testing.expect(t, service.values == want)
	m.length, m.bytes[0] = 2, 'r'
	testing.expect_value(t, object_request(&service, &m), int('x'))
	m.op, m.bytes[1] = writer, 'B'
	testing.expect_value(t, object_request(&service, &m), abi.DENIED)
	m.length, m.bytes[0] = 3, 'w'
	testing.expect_value(t, object_request(&service, &m), abi.DENIED)
	testing.expect(t, service.values == want)
	// Even a correctly shaped request using a retired method must fail.
	service.sessions[0] = {root=4, method=writer+1, object='B', writable=true}
	testing.expect_value(t, object_request(&service, &m), abi.DENIED)
	testing.expect(t, service.values == want)
	m.op = writer+1
	testing.expect_value(t, object_request(&service, &m), 0)
	testing.expect(t, service.values == ([2]u8{'x', '!'}))
}

@(test)
malformed_object_requests_preserve_both_values :: proc(t: ^testing.T) {
	service := Object_Service{values={'a', 'b'}}
	service.sessions[0] = {root=2, method=1, object='B', writable=true}
	before := service.values
	m := abi.Message{op=1, bytes={0='w', 1='B', 2='!'}}
	for size in ([5]u64{0, 1, 2, 4, len(abi.Payload)}) {
		m.length = size
		testing.expect_value(t, object_request(&service, &m), abi.INVALID)
		testing.expect(t, service.values == before)
	}
	m.length = 3
	for op in ([2]u8{'r', '?'}) {
		m.bytes[0] = op
		testing.expect_value(t, object_request(&service, &m), abi.INVALID)
		testing.expect(t, service.values == before)
	}
}
