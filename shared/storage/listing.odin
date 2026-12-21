package storage

import "os:abi"

// A v1 volume has at most 256 entries. Bound even a faulty provider.
LIST_LIMIT :: 256
LIST_MORE :: 1
LIST_END :: 2

// The filter is a pair of literal byte strings. Neither shell syntax nor
// the rest of the command line belongs in the storage protocol.
list :: proc "contextless" (parent: int, prefix := "", suffix := "", directories := false, guard := 0) -> int {
	query: [255]u8
	if len(prefix) > len(query) || len(suffix) > len(query)-len(prefix) { return abi.INVALID }
	n := copy(query[:], transmute([]u8)prefix)
	h := Header{action=.List, offset=u64(n), directory=u8(directories)}
	n += copy(query[n:], transmute([]u8)suffix)
	_, _, cursor := rpc(parent, h, string(query[:n]), handle=true, guard=guard)
	return cursor
}

Listing :: struct {
	cursor: int,
	revision, total: u64,
	page: [CHUNK]u8,
	at, size: int,
	done: bool,
}

// Validate the entire page before exposing even the first record. Offset
// counts matching entries so sharing a cursor cannot silently skip a page.
accept_page :: proc "contextless" (r: ^Listing, h: Header, data: string) -> bool {
	if h.action != .Next || h.offset != r.total || h.revision == 0 ||
	   r.revision != 0 && r.revision != h.revision ||
	   h.token != LIST_MORE && h.token != LIST_END ||
	   r.total > LIST_LIMIT || h.length > LIST_LIMIT-r.total || len(data) > CHUNK ||
	   h.token == LIST_MORE && (h.length == 0 || r.total+h.length >= LIST_LIMIT) ||
	   h.directory != 0 || h.writable != 0 || h.durable != 0 || h.volume != 0 || h.id != 0 { return false }
	rest := data
	for _ in 0..<h.length {
		if len(rest) < 2 || rest[1] > 1 { return false }
		end := 2+int(rest[0])
		if end > len(rest) || !valid_name(rest[2:end]) { return false }
		rest = rest[end:]
	}
	if len(rest) != 0 { return false }
	r.at, r.size = 0, copy(r.page[:], transmute([]u8)data)
	r.done, r.revision = h.token == LIST_END, h.revision
	r.total += h.length
	return true
}

// Use a fresh Listing for each cursor. The name survives unrelated IPC,
// including recursive copies, until this reader fetches another page.
next_entry :: proc "contextless" (r: ^Listing, guard := 0) -> (string, bool, int) {
	if r.at == r.size {
		if r.done { return "", false, abi.NOT_FOUND }
		h, data, rc := rpc(r.cursor, {action=.Next, offset=r.total}, guard=guard)
		if rc == abi.NOT_FOUND { return "", false, abi.INVALID } // Missing end marker.
		if rc != 0 { return "", false, rc }
		if !accept_page(r, h, data) { return "", false, abi.INVALID }
	}
	return page_entry(r)
}

page_entry :: proc "contextless" (r: ^Listing) -> (string, bool, int) {
	if r.at == r.size { return "", false, abi.NOT_FOUND }
	start := r.at
	r.at += 2+int(r.page[start])
	return string(r.page[start+2:r.at]), r.page[start+1] == 1, 0
}
