package block

import fs "os:storage"
import "os:store"

// Confirm the recorded range against the medium before any request. Read
// only. A table that is damaged, inconsistent or merely unfamiliar leaves
// the drive offline. This never repairs one.
Page_Read :: #type proc "contextless" (block: u64) -> ^store.Page // nil on failure

GPT_ENTRIES :: 128
GPT_SIGNATURE :: 0x5452415020494645 // "EFI PART"
GPT_Header :: struct {
	signature: u64,
	revision, size, crc, reserved: u32,
	lba, other, first, last: u64,
	disk: [16]u8,
	entries: u64,
	count, entry_size, entries_crc: u32,
}
GPT_Entry :: struct {
	type, id: [16]u8,
	first, last, attributes: u64,
	name: [72]u8,
}
Span :: struct { first, last: u64 }
#assert(offset_of(GPT_Header, entries) == 72 && offset_of(GPT_Header, entries_crc) == 88)
#assert(size_of(GPT_Entry) == 128)

crc32 :: proc "contextless" (seed: u32, bytes: []u8) -> u32 {
	c := ~seed
	for b in bytes {
		c ~= u32(b)
		for _ in 0..<8 { c = c>>1 ~ (0xedb88320 if c&1 != 0 else 0) }
	}
	return ~c
}

gpt_header :: proc "contextless" (read: Page_Read, per_block: u32, lba, other: u64) -> (GPT_Header, bool) {
	raw: [64]u64
	bytes := (cast(^[512]u8)&raw)[:]
	page := read(lba/u64(per_block))
	if page == nil { return {}, false }
	copy(bytes, page[lba%u64(per_block)*(4096/u64(per_block)):][:512])
	h := (cast(^GPT_Header)&raw)^
	if h.signature != GPT_SIGNATURE || h.revision != 0x10000 || h.size < 92 || h.size > 512 ||
	   h.reserved != 0 || h.lba != lba || h.other != other || h.first > h.last ||
	   h.count == 0 || h.count > GPT_ENTRIES || h.entry_size != size_of(GPT_Entry) { return {}, false }
	copy(bytes[16:20], []u8{0,0,0,0})
	return h, crc32(0, bytes[:h.size]) == h.crc
}

// Both copies must be whole, in their own places and in agreement.
gpt_entries :: proc "contextless" (read: Page_Read, per_block: u32, h: GPT_Header, partition: [16]u8, spans: []Span) -> (used: int, found: Span, ok: bool) {
	sector := 4096/u64(per_block)
	crc: u32
	page: ^store.Page
	held := max(u64)
	matches := 0
	for i in 0..<u64(h.count) {
		at := h.entries*sector+i*size_of(GPT_Entry)
		if at/4096 != held {
			held = at/4096
			page = read(held)
			if page == nil { return 0, {}, false }
		}
		crc = crc32(crc, page[at%4096:][:size_of(GPT_Entry)])
		e := (cast(^GPT_Entry)&page[at%4096])^
		if e.type == {} { continue }
		if e.first < h.first || e.last > h.last || e.first > e.last { return 0, {}, false }
		for s in spans[:used] { if e.first <= s.last && s.first <= e.last { return 0, {}, false } }
		spans[used] = {e.first, e.last}
		used += 1
		if e.id == partition { found = {e.first, e.last}; matches += 1 }
	}
	return used, found, crc == h.entries_crc && matches == 1
}

check_layout :: proc "contextless" (l: fs.Block_Layout, r: fs.Block_Range, per_block: u32, read: Page_Read) -> bool {
	sectors := r.medium_blocks*u64(per_block)
	first := read(0)
	if first == nil { return false }
	partitioned := first[510] == 0x55 && first[511] == 0xaa
	protective, other := 0, 0
	for i in 0..<4 {
		entry := first[446+16*i:][:16]
		if entry[4] == 0xee && entry[8] == 1 && entry[9] == 0 && entry[10] == 0 && entry[11] == 0 { protective += 1 }
		else if entry[4] != 0 { other += 1 }
	}
	switch l.kind {
	case .None: return false
	case .Raw:
		// The image owns the medium. A partition table means someone else
		// may own part of it. Block zero of an image at the start is its own.
		if r.first != 0 && partitioned && protective+other > 0 { return false }
		return gpt_absent(first, 512) && gpt_absent(read(1), 0)
	case .GPT:
		if !partitioned || protective != 1 || other != 0 || sectors < 8 { return false }
		main, valid := gpt_header(read, per_block, 1, sectors-1)
		if !valid { return false }
		copy_, intact := gpt_header(read, per_block, sectors-1, 1)
		if !intact || main.disk != l.disk || copy_.disk != main.disk || copy_.first != main.first ||
		   copy_.last != main.last || copy_.count != main.count || copy_.entries_crc != main.entries_crc { return false }
		size := (u64(main.count)*size_of(GPT_Entry)*u64(per_block)+4095)/4096
		if main.entries < 2 || main.entries > main.first || size > main.first-main.entries ||
		   main.last >= copy_.entries || copy_.entries >= sectors-1 || size > sectors-1-copy_.entries { return false }
		spans: [GPT_ENTRIES]Span
		used, found, listed := gpt_entries(read, per_block, main, l.partition, spans[:])
		if !listed { return false }
		again, same, repeated := gpt_entries(read, per_block, copy_, l.partition, spans[:])
		if !repeated || again != used || same != found { return false }
		return found.first == r.first*u64(per_block) && r.blocks*u64(per_block) <= found.last-found.first+1
	}
	return false
}

gpt_absent :: proc "contextless" (page: ^store.Page, at: int) -> bool {
	return page != nil && (cast(^u64)&page[at])^ != GPT_SIGNATURE
}
