#+build !freestanding
package storage

import "core:testing"
import "os:abi"

@(test)
listing_requires_complete_pages_and_consistent_progress :: proc(t: ^testing.T) {
	r: Listing
	h := Header{action=.Next, token=LIST_MORE, revision=8, length=1}
	for bad in ([]string{"", "\x02", "\x02\x00a", "\x01\x02a", "\x00\x00", "\x01\x00/", "\x01\x00a!", "\x01\x00\xff"}) {
		testing.expect(t, !accept_page(&r, h, bad))
	}
	first := "\x01\x00a"
	for invalid in ([]Header{
		{action=.Next, revision=8, length=1},
		{action=.Next, revision=8, length=1, token=3},
		{action=.Next, token=LIST_MORE, length=1},
		{action=.Next, token=LIST_MORE, revision=8},
		{action=.Next, token=LIST_END, revision=8, length=max(u64)},
		{action=.Next, token=LIST_END, revision=8, length=1, offset=1},
	}) {
		testing.expect(t, !accept_page(&r, invalid, first))
	}
	testing.expect(t, !accept_page(&r, {action=.Next, token=LIST_MORE, revision=8}, ""))
	testing.expect(t, r.total == 0 && accept_page(&r, h, first))
	testing.expect(t, !accept_page(&r, h, first))
	h.offset, h.revision = 1, 9
	testing.expect(t, !accept_page(&r, h, first))
	r.total = LIST_LIMIT-1
	h.offset, h.revision = r.total, 8
	testing.expect(t, !accept_page(&r, h, first))
	h.token = LIST_END
	testing.expect(t, accept_page(&r, h, first) && r.done)
}

@(test)
listing_owns_validated_names_and_recognizes_empty_end :: proc(t: ^testing.T) {
	r: Listing
	h := Header{action=.Next, token=LIST_END, revision=1}
	testing.expect(t, accept_page(&r, h, ""))
	_, _, rc := page_entry(&r)
	testing.expect_value(t, rc, abi.NOT_FOUND)
	r = {}
	h.length = 2
	data := [6]u8{1, 0, 'a', 1, 1, 'b'}
	testing.expect(t, accept_page(&r, h, string(data[:])))
	data = {}
	a, dir, result := page_entry(&r)
	testing.expect(t, result == 0 && a == "a" && !dir)
	b, folder, status := page_entry(&r)
	testing.expect(t, status == 0 && b == "b" && folder)
	_, _, end := page_entry(&r)
	testing.expect_value(t, end, abi.NOT_FOUND)
}
