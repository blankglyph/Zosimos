#+build !freestanding
package shell

import "core:testing"
import "os:protocol"

@(test)
recall_restores_draft_and_preserves_command_spelling :: proc(t: ^testing.T) {
	h: History
	r: Recall
	buf: [LINE_LIMIT]u8
	n := copy(buf[:], transmute([]u8)string("echo 'a b' c\\ d"))
	remember(&h, buf[:n])
	words: Words
	count, issue := split(buf[:n], &words)
	testing.expect(t, issue == .None && count == 3 && words[1] == "a b" && words[2] == "c d")
	for text in ([]string{"echo two", "   ", "", "echo two"}) {
		remember(&h, transmute([]u8)text)
	}
	testing.expect_value(t, h.count, 2)
	n = copy(buf[:], transmute([]u8)string("echo draft"))
	at := 6
	testing.expect(t, !recall(&h, &r, protocol.KEY_DOWN, &buf, &n, &at))
	testing.expect(t, recall(&h, &r, protocol.KEY_UP, &buf, &n, &at))
	testing.expect(t, string(buf[:n]) == "echo two" && at == n)
	buf[0] = 'x'
	testing.expect(t, recall(&h, &r, protocol.KEY_UP, &buf, &n, &at))
	testing.expect(t, string(buf[:n]) == "echo 'a b' c\\ d" && at == n)
	testing.expect(t, !recall(&h, &r, protocol.KEY_UP, &buf, &n, &at))
	testing.expect(t, recall(&h, &r, protocol.KEY_DOWN, &buf, &n, &at))
	testing.expect_value(t, string(buf[:n]), "echo two")
	testing.expect(t, recall(&h, &r, protocol.KEY_DOWN, &buf, &n, &at))
	testing.expect(t, string(buf[:n]) == "echo draft" && at == 6)
}

@(test)
history_wraps_at_capacity_with_full_length_commands :: proc(t: ^testing.T) {
	h: History
	r: Recall
	buf: [LINE_LIMIT]u8
	n, at := 0, 0
	testing.expect(t, !recall(&h, &r, protocol.KEY_UP, &buf, &n, &at))
	for i in 0..<len(h.lines)+3 {
		for &c in buf { c = u8('!'+i) }
		remember(&h, buf[:])
	}
	testing.expect_value(t, h.count, len(h.lines))
	for i in 0..<len(h.lines) {
		testing.expect(t, recall(&h, &r, protocol.KEY_UP, &buf, &n, &at))
		testing.expect(t, n == LINE_LIMIT && at == n)
		testing.expect(t, buf[0] == u8('!'+len(h.lines)+2-i) && buf[n-1] == buf[0])
	}
	testing.expect(t, !recall(&h, &r, protocol.KEY_UP, &buf, &n, &at))
}
