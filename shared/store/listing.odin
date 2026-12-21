package store

import "os:abi"
import fs "os:storage"

#assert(ENTRY_COUNT <= fs.LIST_LIMIT)
#assert(fs.CHUNK+255 <= size_of(Page))

// Cursors have no document cache. Keep their filter beyond the reply
// area of the existing page, independent of the request's IPC buffer.
listing :: proc "contextless" (source: ^Session, revision: u64, h: fs.Header, query: string) -> (Session, int) {
	if len(query) > 255 || h.offset > u64(len(query)) || h.directory > 1 ||
	   h != (fs.Header{version=h.version, action=.List, offset=h.offset, directory=h.directory}) {
		return {}, abi.INVALID
	}
	s := Session{kind=.Cursor, id=source.id, write=source.write, epoch=revision,
	             directories=h.directory == 1, prefix=u8(h.offset), filter_size=u8(len(query))}
	copy(s.page[fs.CHUNK:], transmute([]u8)query)
	return s, 0
}

list_page :: proc "contextless" (v: ^Volume, s: ^Session, h: ^fs.Header, data: string) -> (string, int) {
	if data != "" || h^ != (fs.Header{version=h.version, action=.Next, offset=u64(s.listed)}) {
		return "", abi.INVALID
	}
	query := string(s.page[fs.CHUNK:][:s.filter_size])
	left, right := query[:s.prefix], query[s.prefix:]
	n := 0
	// Each call examines at most the fixed v1 metadata table. Leave the
	// next matching entry in place if its complete record does not fit.
	for s.pos < len(v.files) {
		e := &v.files[s.pos]
		if e.parent == s.id && (!s.directories || e.directory == 1) && e.count >= s.filter_size {
			key := name(e)
			if key[:len(left)] == left && key[len(key)-len(right):] == right {
				if n+2+len(key) > fs.CHUNK { break }
				s.page[n], s.page[n+1] = e.count, e.directory
				n += 2
				n += copy(s.page[n:], transmute([]u8)key)
				s.listed += 1
			}
		}
		s.pos += 1
	}
	h.length, h.revision = u64(s.listed)-h.offset, s.epoch
	h.token = fs.LIST_END if s.pos == len(v.files) else fs.LIST_MORE
	return string(s.page[:n]), 0
}
