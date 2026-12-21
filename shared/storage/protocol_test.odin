#+build !freestanding
package storage

import "core:testing"
import "os:abi"

@(test)
wire_and_names :: proc(t: ^testing.T) {
	for key in ([]string{"", ".", "..", "a/b", "a\x00b", "\xc1\x80", "\xed\xa0\x80", "\xf4\x90\x80\x80"}) {
		testing.expect(t, !valid_name(key))
	}
	testing.expect(t, valid_name("문서") && valid_name("résumé.txt"))
	m: abi.Message
	testing.expect(t, encode(&m, {action = .Read, revision = 17}, "\x00test"))
	h, data, ok := decode(&m)
	testing.expect(t, ok && data == "\x00test" && h.revision == 17)
	for n in ([]u64{0, SIZE-1, 513, max(u64)}) {
		m.length = n
		_, _, ok = decode(&m)
		testing.expect(t, !ok)
	}
	m.length = SIZE
	m.bytes[0] = VERSION-1 // No bound update approval.
	_, _, ok = decode(&m)
	testing.expect(t, !ok)
	m.bytes[0] = VERSION+1
	_, _, ok = decode(&m)
	testing.expect(t, !ok)

	for i in 1..<8 {
		encode(&m, {action = .Read})
		m.bytes[i] = 255
		_, _, ok = decode(&m)
		testing.expect(t, !ok)
	}
	bytes: [CHUNK+1]u8
	for &b in bytes { b = 'x' }
	testing.expect(t, !encode(&m, {action = .Write}, string(bytes[:])))
	testing.expect(t, valid_name(string(bytes[:255])) && !valid_name(string(bytes[:256])))
}
