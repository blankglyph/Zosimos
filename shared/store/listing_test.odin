#+build !freestanding
package store

import "core:testing"
import "os:abi"
import fs "os:storage"

@(test)
filter_is_literal_and_bound_to_the_authorized_cursor :: proc(t: ^testing.T) {
	v: Volume
	m := new(Medium)
	defer free(m)
	fixture(t, &v, m)
	root := Session{kind=.Collection, id=1, write=true}
	_, _ = empty_document(&v, &root, "a*b")
	folder, _ := child(&v, &root, {action=.Make, writable=1}, "a*db")
	_, _ = empty_document(&v, &folder, "a*xb")
	_, _ = empty_document(&v, &root, "axxb")
	_, _ = empty_document(&v, &root, "a*dc")
	query := [3]u8{'a','*','b'}
	s, rc := child(&v, &root, {action=.List, offset=2, directory=1}, string(query[:]))
	testing.expect_value(t, rc, 0)
	query = {}
	h := fs.Header{action=.Next}
	data, status := request(&v, &s, &h, "")
	testing.expect(t, status == 0 && h.token == fs.LIST_END && h.length == 1 && data == "\x04\x01a*db")
	s, rc = child(&v, &root, {action=.List, offset=2}, "a*bb")
	h = {action=.Next}
	data, status = request(&v, &s, &h, "")
	testing.expect(t, rc == 0 && status == 0 && data == "" && h.token == fs.LIST_END && h.length == 0)
	_, rc = child(&v, &root, {action=.List, offset=max(u64)}, "x")
	testing.expect_value(t, rc, abi.INVALID)
	oversized: [256]u8
	_, rc = child(&v, &root, {action=.List}, string(oversized[:]))
	testing.expect_value(t, rc, abi.INVALID)
}

@(test)
listing_checks_revision_between_full_pages :: proc(t: ^testing.T) {
	v: Volume
	m := new(Medium)
	defer free(m)
	fixture(t, &v, m)
	root := Session{kind=.Collection, id=1, write=true}
	key: [255]u8
	for &c in key { c = 'x' }
	// Two records fill exactly 456 bytes. A third needs a fresh page.
	for n in ([]int{255, 197, 254}) {
		_, rc := empty_document(&v, &root, string(key[:n]))
		testing.expect_value(t, rc, 0)
	}
	for change in ([]bool{false, true}) {
		s, _ := child(&v, &root, {action=.List, offset=1}, "xx")
		h := fs.Header{action=.Next}
		data, status := request(&v, &s, &h, "")
		testing.expect(t, status == 0 && len(data) == fs.CHUNK && h.length == 2 && h.token == fs.LIST_MORE)
		testing.expect(t, data[0] == 255 && data[257] == 197 && h.revision == s.epoch)
		h = {action=.Next}
		_, status = request(&v, &s, &h, "")
		testing.expect_value(t, status, abi.INVALID)
		h = {action=.Next, offset=2}
		_, status = request(&v, &s, &h, "y")
		testing.expect_value(t, status, abi.INVALID)
		if change { _, _ = empty_document(&v, &root, "xxx") }
		data, status = request(&v, &s, &h, "")
		if change { testing.expect(t, status == fs.CONFLICT && data == "") }
		else {
			testing.expect(t, status == 0 && len(data) == 256 && data[0] == 254)
			testing.expect(t, h.token == fs.LIST_END && h.length == 1 && h.offset == 2)
		}
	}
}
