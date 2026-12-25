package store

// What a person can be told about a volume before anything trusts or opens it.
// Reads only. The provider still checks the whole volume when it opens it.
Summary :: struct {
	volume, generation, digest: u64,
	documents, apps: u32,
	counted: bool, // the table of contents is whole, so both counts are exact
}
Contents :: enum { Ready, Unreadable, Foreign, Older, Later }
Summary_Read :: #type proc "contextless" (block: u64) -> ^Page // nil on failure
FAMILY :: 0x00ffffffffffffff // The last letter of the magic is the format number.
UNPROTECTED :: 0x315346534f4e4944 // DINOSFS1, before protected v1. Only v0.1.0's own tools convert it.

summarize :: proc "contextless" (read: Summary_Read, blocks: u64) -> (s: Summary, contents: Contents) {
	best: Descriptor
	whole: [2]bool // Each side keeps one good root, or the volume will not open.
	failed, older, later := false, false, false
	for i in u64(0)..<4 {
		block := i%2+i/2*SECOND
		p := read(block)
		if p == nil { failed = true; continue }
		rec := cast(^Record)p
		r := rec.meta.root
		if r.magic != MAGIC {
			if r.magic&FAMILY == MAGIC&FAMILY && r.magic > MAGIC { later = true }
			if r.magic == UNPROTECTED { older = true }
			continue
		}
		if rec.block != block || rec.checksum != hash(p[:len(Page)-8]) { continue }
		found := whole != {}
		if r.volume == 0 || r.blocks != blocks || found && r.volume != best.root.volume { return {}, .Foreign }
		if !found || r.generation > best.root.generation { best = rec.meta }
		whole[i%2] = true
	}
	if later { return {}, .Later }
	if whole == {} { return {}, .Older if older else .Unreadable if failed else .Foreign }
	if whole != {true, true} { return {}, .Unreadable }
	if best.root.generation == 0 { return {}, .Foreign }
	s = {volume=best.root.volume, generation=best.root.generation, digest=best.root.digest}
	first := 2+best.root.generation%2*PAGES
	total := u64(SEED)
	entry: Entry
	bytes := (cast(^[size_of(Entry)]u8)&entry)[:]
	filled := 0
	for i in 0..<PAGES {
		p := read(first+u64(i))
		if p == nil || measure(p, &total) != best.checks[i] { s.documents, s.apps = 0, 0; return s, .Ready }
		for at := 0; at < len(p); {
			n := copy(bytes[filled:], p[at:])
			at, filled = at+n, filled+n
			if filled < len(bytes) { break }
			filled = 0
			if entry.id == 0 || entry.directory != 0 { continue }
			if entry.parent != 0 { s.documents += 1 } else if registration_entry(&entry) { s.apps += 1 }
		}
	}
	s.counted = total == best.root.digest
	return s, .Ready
}
