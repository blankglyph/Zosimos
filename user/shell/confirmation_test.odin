#+build !freestanding
package shell

import "core:testing"
import fs "os:storage"

@(test)
review_preserves_exact_command_bytes :: proc(t: ^testing.T) {
	c: fs.Candidate
	buf: [4*255]u8
	key := "abc\r\n\"\\\x1b\xff"
	c.length = u8(copy(c.command[:], transmute([]u8)key))
	testing.expect_value(t, escaped_name(&c, &buf), "abc\\x0d\\x0a\\x22\\x5c\\x1b\\xff")
	for &b in c.command { b = 1 }
	c.length = 255
	name := escaped_name(&c, &buf)
	testing.expect_value(t, len(name), len(buf))
	for i in 0..<255 { testing.expect_value(t, name[i*4:][:4], "\\x01") }
}
