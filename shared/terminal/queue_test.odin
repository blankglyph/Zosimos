#+build !freestanding
package terminal_io

import "core:testing"
import "os:abi"
import "os:protocol"

@(test)
console_backpressure :: proc(t: ^testing.T) {
	input, output: Queue
	m := abi.Message{op=protocol.READ, length=1}
	testing.expect_value(t, serve(&input, &output, &m), abi.WOULD_BLOCK)
	push(&input, 0)
	push(&input, 'b')
	testing.expect_value(t, serve(&input, &output, &m), abi.INVALID)
	m.length = 1
	testing.expect_value(t, serve(&input, &output, &m), 0)
	testing.expect(t, m.bytes[0] == 0 && m.length == 1 && input.count == 1)

	// A short write reports the exact prefix. Retry only the remaining byte.
	for i in 0..<len(output.bytes)-1 { push(&output, 'a') }
	m = abi.Message{op=protocol.WRITE, length=2}
	m.bytes[0], m.bytes[1] = 'x', 'y'
	testing.expect_value(t, serve(&input, &output, &m), 1)
	m.bytes[0], m.length = 'y', 1
	testing.expect_value(t, serve(&input, &output, &m), abi.WOULD_BLOCK)
	testing.expect_value(t, pop(&output), u8('a'))
	m.length = 1
	testing.expect_value(t, serve(&input, &output, &m), 1)
	for i in 0..<len(output.bytes)-2 { testing.expect_value(t, pop(&output), u8('a')) }
	testing.expect(t, pop(&output) == 'x' && pop(&output) == 'y' && output.count == 0)
	push(&input, 'c')
	m.op, m.length, m.bytes[0] = protocol.READ, 1, 255
	testing.expect_value(t, serve(&input, &output, &m), 0)
	testing.expect(t, string(m.bytes[:m.length]) == "bc" && input.count == 0)
}

@(test)
fresh_input_rejects_bad_packets_and_drops_only_old_bytes :: proc(t: ^testing.T) {
	q: Queue
	push(&q, 'x')
	m := abi.Message{op=protocol.READ, length=2}
	m.bytes[0], m.bytes[1] = 2, 1
	testing.expect(t, serve_read(&q, &m) == abi.INVALID && q.count == 1)
	m.length, m.bytes[0] = 3, 1
	testing.expect(t, serve_read(&q, &m) == abi.INVALID && q.count == 1)
	m.length = 2
	testing.expect(t, serve_read(&q, &m) == 0 && m.length == 0 && q.count == 0)
	push(&q, 'y')
	m.length, m.bytes[0] = 1, 1
	testing.expect(t, serve_read(&q, &m) == 0 && m.length == 1 && m.bytes[0] == 'y')
}
