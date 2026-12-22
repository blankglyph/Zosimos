#+build !freestanding
package catalog

import "core:testing"
import "os:protocol"

@(test)
exact_lookup :: proc(t: ^testing.T) {
	bytes := transmute([]u8)string("\x02\x00\x01a\x05app.0\x05shell\x01\x03a b\x05app.1\x05shell")
	index, ok := parse(bytes)
	testing.expect(t, ok)
	first, a := lookup(index, "a")
	second, b := lookup(index, "a b")
	testing.expect(t, a && b && first.key == "app.0" && second.key == "app.1")
	testing.expect(t, first.label == "shell" && second.label == first.label)
	for missing in ([]string{"", "a ", "A", "app.0", "shell", "init", "console", "display"}) {
		_, found := lookup(index, missing)
		testing.expect(t, !found)
	}
}

@(test)
reject_bad_index :: proc(t: ^testing.T) {
	record := transmute([]u8)string("\x02\x00\x01a\x05app.0\x03abc")
	for i in 0..<len(record) {
		_, ok := parse(record[:i])
		testing.expect(t, ok == (i == 1)) // A version alone is an empty index.
	}
	for bad in ([]string{
		"\x01", "\x02\x02\x01a\x05app.0\x03abc",
		"\x02\x00\x01a\x05app.0\x01a\x00\x01a\x05app.1\x01b",
		"\x02\x00\x01b\x05app.0\x01a\x00\x01a\x05app.1\x01b",
		"\x02\x00\x00\x05app.0\x01a",
		"\x02\x00\x02a\x00\x05app.0\x01a",
		"\x02\x00\x0afilesystem\x05app.0\x01a",
		"\x02\x00\x05block\x05app.0\x01a",
	"\x02\x00\x0bboot-origin\x05app.0\x01a",
	"\x02\x00\x07hwcoord\x05app.0\x01a",
		"\x02\x00\x04init\x05app.0\x01a",
		"\x02\x00\x04grid\x05app.0\x01a",
		"\x02\x00\x09grid-view\x05app.0\x01a",
		"\x02\x00\x07pointer\x05app.0\x01a",
		"\x02\x00\x08keyboard\x05app.0\x01a",
		"\x02\x00\x05shell\x05app.0\x01a",
		"\x02\x00\x07console\x05app.0\x01a",
		"\x02\x00\x07display\x05app.0\x01a",
		"\x02\x00\x0evirtio-display\x05app.0\x01a",
		"\x02\x00\x01a\x04init\x01a",
		"\x02\x00\x01a\x07console\x01a",
		"\x02\x00\x01a\x05shell\x01a",
		"\x02\x00\x01a\x05app.\x00\x01a",
		"\x02\x00\x01a\x04app.\x01a",
		"\x02\x00\x01a\x07app.a/b\x01a",
		"\x02\x00\x01a\x05app.0\x03a\x00b",
		"\x02\x00\x01a\x05app.0\x00",
		"\x02\x00\x01a\x05app.0\x21abcdefghijklmnopqrstuvwxyz1234567",
	}) {
		_, ok := parse(transmute([]u8)bad)
		testing.expect(t, !ok)
	}
}

@(test)
action_bound_to_selected_build :: proc(t: ^testing.T) {
	index, ok := parse(transmute([]u8)string("\x02\x01\x01a\x05app.0\x04tool\x00\x01b\x05app.1\x04tool"))
	reader, a := lookup(index, "a")
	other, b := lookup(index, "b")
	roles := []string{protocol.OUTPUT, protocol.READ_DOCUMENT}
	testing.expect(t, ok && a && b && reader.label == other.label)
	testing.expect(t, accepts(reader, roles, true) && !accepts(other, roles, true))
	testing.expect(t, !accepts(reader, roles, false) && !accepts(reader, roles[1:], true))
	testing.expect(t, !accepts(reader, []string{protocol.READ_DOCUMENT, protocol.OUTPUT}, true))
	testing.expect(t, !accepts(reader, []string{protocol.OUTPUT, protocol.READ_DOCUMENT, "parent"}, true))
	testing.expect(t, accepts(reader, roles[:1], false))
}
