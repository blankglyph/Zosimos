package store

import "os:abi"
import "os:sha256"
import fs "os:storage"

Page :: [4096]u8
Operation :: enum { Read, Write, Flush }
Transfer :: #type proc "contextless" (ctx: rawptr, op: Operation, block: u64, p: ^Page) -> bool
Device :: struct {
	ctx: rawptr,
	io: Transfer,
	blocks, id: u64,
	durable: bool,
	// Private volatile workspace indexed by physical block, never shared with the driver.
	checkpoints: []u64,
}
ENTRY_COUNT :: 256
MAX_BLOCKS :: 16384
// Little endian protected v1. Each alternating bank has two root pages.
// Object IDs increase monotonically even when table slots are reused.
Entry :: struct {
	id, parent, revision, size, first, checksum, token: u64,
	directory, count: u8,
	name: [255]u8,
	padding: [7]u8,
}
Index :: [ENTRY_COUNT]Entry
PAGES :: size_of(Index)/size_of(Page)
// Blocks 0 and 1 hold the first copies. The second copies follow both banks.
// Each checksum covers its own physical block number and parity fragment.
SECOND :: 2+2*PAGES
DATA :: SECOND+2
MAGIC :: 0x315046534f4e4944 // DINOSFP1, protected v1
Root :: struct {
	magic, volume, generation, next, blocks, digest: u64,
}
Descriptor :: struct {
	root: Root,
	checks: [PAGES]u64,
}
Parity :: [size_of(Page)/8]u64
HALF :: len(Parity)/2
Record :: struct {
	meta: Descriptor,
	block: u64,
	reserved: [2040-size_of(Descriptor)-8]u8,
	fragment: [HALF]u64,
	checksum: u64,
}
#assert(size_of(Entry) == 320 && PAGES == 20 && size_of(Record) == size_of(Page))
Volume :: struct {
	device: Device,
	transport: u64,
	root: Root,
	files: Index,
	work: Index,
	pinned: [MAX_BLOCKS]bool,
	offline, read_only: bool,
	damaged: [ENTRY_COUNT]bool,
	// Each personal app consumes at least two entries. The sealed
	// package includes its UUID, so distinct apps cannot share it.
	registrations: [(ENTRY_COUNT-5)/2]fs.Registration,
	leases: [ENTRY_COUNT]u32, // indexed by seal slot
	issued: u64,
	attempt: u8,
	registry_bad: bool,
	newer_app: bool, // retain inventory and document writes, defer installation changes
}
SEED :: 14695981039346656037
hash :: proc "contextless" (data:[]u8, seed:u64 = SEED) -> u64 {
	h := seed
	for b in data { h = (h ~ u64(b))*1099511628211 }
	return h
}
digest :: proc "contextless" (files: ^Index) -> u64 {
	return hash((cast(^[size_of(Index)]u8)files)[:])
}
name :: proc "contextless" (f:^Entry) -> string { return string(f.name[:f.count]) }
pages :: proc "contextless" (size: u64) -> u64 { return (size+4095)/4096 }
transfer :: proc "contextless" (v: ^Volume, op: Operation, block: u64, p: ^Page) -> bool {
	d := v.device
	return !v.offline && block < d.blocks && d.io(d.ctx, op, block, p)
}
find :: proc "contextless" (files: ^Index, parent: u64, key: string) -> int {
	for &f, i in files^ { if f.id != 0 && f.parent == parent && name(&f) == key { return i } }
	return -1
}
free_entry :: proc "contextless" (files: ^Index) -> int {
	for &f, i in files^ { if f.id == 0 { return i } }
	return -1
}
by_id :: proc "contextless" (files: ^Index, id: u64) -> int {
	// Empty slots have no identity. In particular zero is never a parent grant.
	if id == 0 { return -1 }
	for f, i in files^ { if f.id == id { return i } }
	return -1
}
// Validate the graph and extent ownership before trusting any disk offset.
valid :: proc "contextless" (v: ^Volume, r: Root) -> bool {
	used: [MAX_BLOCKS]bool
	for &f, i in v.work {
		if f.id == 0 { if i < 5 { return false }; continue }
		if f.id >= r.next || f.revision == 0 || f.directory > 1 || !fs.valid_name(name(&f)) ||
		   by_id(&v.work, f.id) != i || find(&v.work, f.parent, name(&f)) != i { return false }
		if i < 5 {
			if f.id != u64(i+1) || f.parent != 0 || f.directory != 1 || name(&f) != fs.NAMES[i] { return false }
		} else if f.parent == 0 && !sealed_entry(&f) && !registration_entry(&f) { return false }
		parent := f.parent
		for depth := 0; parent != 0; depth += 1 {
			j := by_id(&v.work, parent)
			if j < 0 || v.work[j].directory == 0 || depth >= ENTRY_COUNT { return false }
			parent = v.work[j].parent
		}
		if f.size == 0 { if f.first != 0 { return false }; continue }
		if f.directory != 0 || f.size > r.blocks*4096 || f.first < DATA || f.first >= r.blocks ||
		   pages(f.size) > r.blocks-f.first { return false }
		for &b in used[f.first:f.first+pages(f.size)] {
			if b { return false }
			b = true
		}
	}
	return true
}
// Keep independent page checks for locating a fault and the full digest
// for checking ordering and reconstruction. Interleave both FNV streams.
measure :: proc "contextless" (p: ^Page, whole: ^u64) -> u64 {
	h, total := u64(SEED), whole^
	for b in p^ {
		h = (h ~ u64(b))*1099511628211
		total = (total ~ u64(b))*1099511628211
	}
	whole^ = total
	return h
}
mix :: proc "contextless" (parity: ^Parity, page: ^Page) {
	for word, i in (cast(^Parity)page)^ { parity[i] ~= word }
}
write_roots :: proc "contextless" (v: ^Volume, slot: u64, meta: ^Descriptor, parity: ^Parity) -> bool {
	rec: Record
	rec.meta = meta^
	p := cast(^Page)&rec
	for i in 0..<2 {
		rec.block = slot+u64(i)*SECOND
		copy(rec.fragment[:], parity[i*HALF:][:HALF])
		rec.checksum = hash(p[:len(Page)-8])
		if !transfer(v, .Write, rec.block, p) { return false }
	}
	return true
}
commit :: proc "contextless" (v: ^Volume, meta: ^Descriptor) -> bool {
	parity: Parity
	slot := meta.root.generation%2
	meta.root.digest = SEED
	for &page, i in (cast(^[PAGES]Page)&v.work)^ {
		meta.checks[i] = measure(&page, &meta.root.digest)
		mix(&parity, &page)
		if !transfer(v, .Write, 2+slot*PAGES+u64(i), &page) { return false }
	}
	return transfer(v, .Flush, 0, nil) && write_roots(v, slot, meta, &parity) && transfer(v, .Flush, 0, nil)
}
publish :: proc "contextless" (v: ^Volume, next: u64) -> int {
	if v.offline { return fs.OFFLINE }
	if v.read_only { return abi.DENIED }
	if v.root.generation == max(u64) { return abi.NO_SPACE }
	meta := Descriptor{root={MAGIC, v.device.id, v.root.generation+1, next, v.device.blocks, 0}}
	// An indeterminate write must stop further allocations until remount.
	if !commit(v, &meta) {
		v.offline = true
		return fs.UNCERTAIN
	}
	v.root = meta.root
	v.files = v.work
	return 0
}
format :: proc "contextless" (v: ^Volume, d: Device) -> int {
	if d.blocks <= DATA || d.blocks > MAX_BLOCKS || d.blocks > u64(len(d.checkpoints)) || d.id == 0 { return abi.INVALID }
	v^={}
	v.device = d
	// A checksummed empty slot distinguishes a fresh volume from lost roots.
	empty := Descriptor{root={magic=MAGIC, volume=d.id, blocks=d.blocks}}
	zero: Parity
	for slot in 0..<2 { if !write_roots(v, u64(slot), &empty, &zero) { return fs.IO } }
	for &f, i in v.work[:5] {
		f.id = u64(i+1)
		f.directory = 1
		f.revision = 1
		f.count = u8(copy(f.name[:], transmute([]u8)fs.NAMES[i]))
	}
	return publish(v, 6)
}
// Choose the commitment before reading the index. A failed publication
// may leave two different generations in one slot. Never mix their halves.
read_index :: proc "contextless" (v: ^Volume) -> int {
	best: Descriptor
	parity: Parity
	copies := 0
	for slot: u64 = 0; slot < 2; slot += 1 {
		previous: Descriptor
		found, failed := false, false
		for i in 0..<2 {
			block := slot+u64(i)*SECOND
			rec: Record
			p := cast(^Page)&rec
			if !transfer(v, .Read, block, p) { failed = true; continue }
			if rec.block != block || rec.checksum != hash(p[:len(Page)-8]) { continue }
			r := rec.meta.root
			if r.magic != MAGIC || r.volume != v.device.id || r.blocks != v.device.blocks ||
			   r.generation != 0 && r.generation%2 != slot { return fs.CORRUPT }
			if found && r.generation == previous.root.generation && rec.meta != previous { return fs.CORRUPT }
			previous, found = rec.meta, true
			if r.generation == 0 || r.generation < best.root.generation { continue }
			if r.generation > best.root.generation {
				best, copies = rec.meta, 0
			}
			copy(parity[i*HALF:][:HALF], rec.fragment[:])
			copies += 1
		}
		if !found { return fs.IO if failed else fs.CORRUPT }
	}
	if copies == 0 { return fs.CORRUPT }
	blocks := cast(^[PAGES]Page)&v.work
	first := 2+best.root.generation%2*PAGES
	bad, total := -1, u64(SEED)
	for &p, i in blocks^ {
		ok := transfer(v, .Read, first+u64(i), &p)
		if !ok || measure(&p, &total) != best.checks[i] {
			if bad >= 0 || copies != 2 { return fs.CORRUPT if ok else fs.IO }
			bad = i
		}
	}
	if bad >= 0 {
		for &p, i in blocks^ { if i != bad { mix(&parity, &p) } }
		(cast(^Parity)&blocks[bad])^ = parity
		if hash(blocks[bad][:]) != best.checks[bad] { return fs.CORRUPT }
		total = digest(&v.work)
	}
	if total != best.root.digest || !valid(v, best.root) { return fs.CORRUPT }
	v.root = best.root
	v.files = v.work
	return 0
}
mount :: proc "contextless" (v: ^Volume, d: Device) -> int {
	if d.blocks <= DATA || d.blocks > MAX_BLOCKS || d.blocks > u64(len(d.checkpoints)) || d.id == 0 { return abi.INVALID }
	v^={}
	v.device = d
	rc := read_index(v)
	if rc != 0 { v.offline = true; return rc }
	// No client can see the checkpoints until the full payload and (for a
	// seal) its independent SHA-256 pass. Registration pages are checked
	// and decoded together by recover_registry after the seals are known.
	for &f, i in v.files {
		if f.id == 0 || f.size == 0 || registration_entry(&f) { continue }
		status := scan_payload(v, &f, d.checkpoints)
		if status == fs.CORRUPT { status = scan_payload(v, &f, d.checkpoints) }
		if status != 0 { mark_damaged(v, i) }
	}
	recover_registry(v)
	return 0
}

mark_damaged :: proc "contextless" (v: ^Volume, i: int) {
	v.read_only, v.damaged[i] = true, true
	if v.files[i].parent == 0 { v.registry_bad = true }
}

// Only mount supplies checkpoint storage. A diagnostic rescan must
// never replace trusted boundaries with the contents of a later read.
scan_payload :: proc "contextless" (v: ^Volume, f: ^Entry, checkpoints: []u64) -> int {
	if f.size == 0 { return 0 }
	p: Page
	h := u64(SEED)
	private := f.parent == 0 && !registration_entry(f)
	state := sha256.start_hash()
	for i: u64 = 0; i < pages(f.size); i += 1 {
		if !transfer(v, .Read, f.first+i, &p) { return fs.IO }
		data := p[:min(u64(4096), f.size-i*4096)]
		h = hash(data, h)
		if checkpoints != nil && i+1 < pages(f.size) { checkpoints[f.first+i] = h }
		if private { sha256.hash_bytes(&state, data) }
	}
	if private {
		key := sha256.hex(sha256.finish_hash(&state))
		if string(key[:]) != name(f) { return fs.CORRUPT }
	}
	return 0 if h == f.checksum else fs.CORRUPT
}

// Check the actual page that will be used. A single-page object needs
// just the seed and the committed checksum. Ignore final block padding.
read_verified :: proc "contextless" (v: ^Volume, f: ^Entry, block: u64, p: ^Page) -> int {
	before, after := u64(SEED), f.checksum
	remaining := f.size-(block-f.first)*len(Page)
	if block != f.first { before = v.device.checkpoints[block-1] }
	if remaining > len(Page) { after = v.device.checkpoints[block] }
	data := p[:min(remaining, u64(len(Page)))]
	for attempt in 0..<2 {
		if !transfer(v, .Read, block, p) {
			// A failed retry leaves the previous mismatch unresolved.
			return fs.IO if attempt == 0 else fs.CORRUPT
		}
		if hash(data, before) == after { return 0 }
	}
	return fs.CORRUPT
}
