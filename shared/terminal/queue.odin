package terminal_io

import "os:abi"
import "os:protocol"

Queue :: struct {
	bytes: [512]u8,
	head, count: int,
}

push :: proc "contextless" (q: ^Queue, c: u8) {
	q.bytes[(q.head+q.count)%len(q.bytes)] = c
	q.count += 1
}

pop :: proc "contextless" (q: ^Queue) -> u8 {
	c := q.bytes[q.head]
	q.head = (q.head+1)%len(q.bytes)
	q.count -= 1
	return c
}

serve_read :: proc "contextless" (input: ^Queue, m: ^abi.Message) -> int {
	if m.length == len(protocol.FRESH_INPUT) && string(m.bytes[:m.length]) == protocol.FRESH_INPUT {
		input^ = {}
		m.length = 0
		return 0
	}
	size := m.length
	m.length = 0
	if size != 1 { return abi.INVALID }
	if input.count == 0 { return abi.WOULD_BLOCK }
	n := min(int(m.bytes[0])+1, input.count)
	for &c in m.bytes[:n] { c = pop(input) }
	m.length = u64(n)
	return 0
}

serve :: proc "contextless" (input, output: ^Queue, m: ^abi.Message) -> int {
	if m.op == protocol.READ { return serve_read(input, m) }
	size := m.length
	m.length = 0
	if m.op != protocol.WRITE || size > protocol.MAX_WRITE { return abi.INVALID }
	n := min(int(size), len(output.bytes)-output.count)
	if n == 0 && size != 0 { return abi.WOULD_BLOCK }
	for c in m.bytes[:n] { push(output, c) }
	return n
}
