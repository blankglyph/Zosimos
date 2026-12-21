// Native filesystem v2, phase 1. Encode individual records independently of the volume format.
package store_v2

import le "core:encoding/endian"
import fs "os:storage"

BLOCK_BYTES   :: 4096
HEADER_BYTES  :: 64
PAYLOAD_BYTES :: 128
EXTENT_BYTES  :: 24
ENTRY_PREFIX  :: 9
MAX_EXTENTS   :: PAYLOAD_BYTES / EXTENT_BYTES
MAX_ENTRIES   :: PAYLOAD_BYTES / (ENTRY_PREFIX + 1)
MTIME_VALID   :: 1

Record :: [HEADER_BYTES + PAYLOAD_BYTES]u8
#assert(size_of(Record) == 192 && MAX_EXTENTS == 5 && MAX_ENTRIES == 12)

Kind :: enum u8 { File = 1, Directory = 2 }
Tag :: enum u8 {
	Inline_Extents   = 1,
	Extent_Tree      = 2,
	Inline_Directory = 3,
	Directory_Tree   = 4,
	Inline_Data      = 5,
}

Status :: enum {
	Ok,
	Invalid,
	Needs_Tree,  // Encoding exceeded inline capacity. No partial record is returned.
	Unsupported, // Recognized representation outside phase 1.
}

Header :: struct {
	id, parent, revision: u64,
	size:                 u64, // File bytes or directory child count.
	checksum, token:      u64,
	mtime_ns:             i64,
	mtime_valid:          bool,
}

Extent :: struct {
	logical, physical, count: u64, // All in blocks.
}

Entry :: struct {
	id:   u64,
	name: string,
}

Object :: struct {
	header:       Header,
	kind:         Kind,
	extents:      [MAX_EXTENTS]Extent,
	extent_count: int,
	entries:      [MAX_ENTRIES]Entry, // First header.size entries for a directory.
}

valid_header :: proc "contextless" (h: Header, timestamps: bool) -> bool {
	if h.id == 0 || h.revision == 0 || h.parent == h.id { return false }
	if h.mtime_valid { return timestamps }
	return h.mtime_ns == 0
}

// All fixed-width accesses use proven lengths. The endian helpers also handle
// unaligned fields, including a child ID following an odd-length packed entry.
write_header :: proc "contextless" (r: ^Record, h: Header, kind: Kind, tag: Tag, used: int) {
	le.unchecked_put_u64le(r[0:], h.id)
	le.unchecked_put_u64le(r[8:], h.parent)
	le.unchecked_put_u64le(r[16:], h.revision)
	le.unchecked_put_u64le(r[24:], h.size)
	le.unchecked_put_u64le(r[32:], h.checksum)
	le.unchecked_put_u64le(r[40:], h.token)
	r[48], r[49] = u8(kind), u8(tag)
	le.unchecked_put_u16le(r[50:], MTIME_VALID if h.mtime_valid else 0)
	le.unchecked_put_u32le(r[52:], u32(used))
	le.unchecked_put_u64le(r[56:], u64(h.mtime_ns))
}

blocks_for :: proc "contextless" (size: u64) -> u64 {
	if size == 0 { return 0 }
	return 1 + (size - 1) / BLOCK_BYTES
}

// Validate each dense logical run before considering promotion. Physical
// addresses need not increase. All previous exclusive ends are already safe.
append_extent :: proc "contextless" (obj: ^Object, e: Extent, volume_blocks: u64) -> Status {
	n := obj.extent_count
	logical: u64
	if n > 0 {
		last := obj.extents[n-1]
		logical = last.logical + last.count
	}
	if e.logical != logical || e.count == 0 || e.count > blocks_for(obj.header.size) - logical ||
	   e.physical >= volume_blocks || e.count > volume_blocks - e.physical {
		return .Invalid
	}
	for prev in obj.extents[:n] {
		if e.physical < prev.physical + prev.count && prev.physical < e.physical + e.count {
			return .Invalid
		}
	}
	if n > 0 && obj.extents[n-1].physical + obj.extents[n-1].count == e.physical {
		obj.extents[n-1].count += e.count
		return .Ok
	}
	if n == MAX_EXTENTS { return .Needs_Tree }
	obj.extents[n] = e
	obj.extent_count += 1
	return .Ok
}

complete :: proc "contextless" (obj: ^Object) -> bool {
	if obj.extent_count == 0 { return obj.header.size == 0 }
	last := obj.extents[obj.extent_count-1]
	return last.logical + last.count == blocks_for(obj.header.size)
}

// Needs_Tree means the prefix exhausted the inline budget. The future tree
// writer must validate the full input, including any unexamined suffix.
encode_file :: proc "contextless" (
	h: Header, extents: []Extent, timestamps := false, volume_blocks := max(u64),
) -> (Record, Status) {
	if !valid_header(h, timestamps) { return {}, .Invalid }
	obj := Object{header = h, kind = .File}
	for e in extents {
		if status := append_extent(&obj, e, volume_blocks); status != .Ok { return {}, status }
	}
	if !complete(&obj) { return {}, .Invalid }

	r: Record
	write_header(&r, h, .File, .Inline_Extents, obj.extent_count * EXTENT_BYTES)
	for e, i in obj.extents[:obj.extent_count] {
		at := HEADER_BYTES + i * EXTENT_BYTES
		le.unchecked_put_u64le(r[at:], e.logical)
		le.unchecked_put_u64le(r[at+8:], e.physical)
		le.unchecked_put_u64le(r[at+16:], e.count)
	}
	return r, .Ok
}

valid_entry :: proc "contextless" (entry: Entry, previous: string) -> bool {
	return entry.id != 0 && fs.valid_name(entry.name) && entry.name > previous
}

// Entries must already be sorted. As for files, stop on the first overflow.
encode_directory :: proc "contextless" (h: Header, entries: []Entry, timestamps := false) -> (Record, Status) {
	if !valid_header(h, timestamps) || h.size != u64(len(entries)) { return {}, .Invalid }
	r: Record
	at := HEADER_BYTES
	previous := ""
	for entry in entries {
		if !valid_entry(entry, previous) { return {}, .Invalid }
		n := ENTRY_PREFIX + len(entry.name)
		if n > len(r) - at { return {}, .Needs_Tree }
		le.unchecked_put_u64le(r[at:], entry.id)
		r[at+8] = u8(len(entry.name))
		copy(r[at+ENTRY_PREFIX:at+n], transmute([]u8)entry.name)
		previous = entry.name
		at += n
	}
	write_header(&r, h, .Directory, .Inline_Directory, at - HEADER_BYTES)
	return r, .Ok
}

read_extents :: proc "contextless" (obj: ^Object, payload: []u8, volume_blocks: u64) -> bool {
	if len(payload) % EXTENT_BYTES != 0 { return false }
	for at := 0; at < len(payload); at += EXTENT_BYTES {
		e := Extent{
			logical  = le.unchecked_get_u64le(payload[at:]),
			physical = le.unchecked_get_u64le(payload[at+8:]),
			count    = le.unchecked_get_u64le(payload[at+16:]),
		}
		if append_extent(obj, e, volume_blocks) != .Ok { return false }
	}
	// A merged pair on input means the writer left a noncanonical split.
	return obj.extent_count * EXTENT_BYTES == len(payload) && complete(obj)
}

read_directory :: proc "contextless" (obj: ^Object, payload: []u8) -> bool {
	if obj.header.size > MAX_ENTRIES { return false }
	at := 0
	previous := ""
	for &entry in obj.entries[:int(obj.header.size)] {
		if len(payload) - at < ENTRY_PREFIX { return false }
		entry.id = le.unchecked_get_u64le(payload[at:])
		n := int(payload[at+8])
		at += ENTRY_PREFIX
		if n > len(payload) - at { return false }
		entry.name = string(payload[at:at+n])
		if !valid_entry(entry, previous) { return false }
		previous = entry.name
		at += n
	}
	return at == len(payload)
}

// Directory names borrow raw. Keep it alive and unchanged while using them.
// Pass the actual volume size when known. Allocation ownership is a volume check.
decode :: proc "contextless" (raw: []u8, timestamps := false, volume_blocks := max(u64)) -> (Object, Status) {
	if len(raw) != len(Record) { return {}, .Invalid }
	flags := le.unchecked_get_u16le(raw[50:])
	used := le.unchecked_get_u32le(raw[52:])
	if flags &~ u16(MTIME_VALID) != 0 || used > PAYLOAD_BYTES { return {}, .Invalid }
	h := Header{
		id          = le.unchecked_get_u64le(raw[0:]),
		parent      = le.unchecked_get_u64le(raw[8:]),
		revision    = le.unchecked_get_u64le(raw[16:]),
		size        = le.unchecked_get_u64le(raw[24:]),
		checksum    = le.unchecked_get_u64le(raw[32:]),
		token       = le.unchecked_get_u64le(raw[40:]),
		mtime_ns    = i64(le.unchecked_get_u64le(raw[56:])),
		mtime_valid = flags == MTIME_VALID,
	}
	if !valid_header(h, timestamps) { return {}, .Invalid }
	end := HEADER_BYTES + int(used)
	for b in raw[end:] {
		if b != 0 { return {}, .Invalid }
	}
	payload := raw[HEADER_BYTES:end]
	obj := Object{header = h}
	kind, tag := raw[48], raw[49]
	switch kind {
	case u8(Kind.File):
		obj.kind = .File
		if tag == u8(Tag.Extent_Tree) || tag == u8(Tag.Inline_Data) { return {}, .Unsupported }
		if tag != u8(Tag.Inline_Extents) || !read_extents(&obj, payload, volume_blocks) { return {}, .Invalid }
	case u8(Kind.Directory):
		obj.kind = .Directory
		if tag == u8(Tag.Directory_Tree) { return {}, .Unsupported }
		if tag != u8(Tag.Inline_Directory) || !read_directory(&obj, payload) { return {}, .Invalid }
	case:
		return {}, .Invalid
	}
	return obj, .Ok
}
