#+build !freestanding
package store

import "core:testing"
import "os:abi"
import fs "os:storage"

Image :: [64]Page
Medium :: struct {
	stable, cache: Image,
	checkpoints: [len(Image)]u64,
	step, cut: int,
	unreadable: [len(Image)]bool,
	reads: [len(Image)]int,
	flip_once: u64,
	tear, reorder: bool,
}
simulate :: proc "contextless" (ctx: rawptr, op: Operation, block: u64, p: ^Page) -> bool {
	m := cast(^Medium)ctx
	if op == .Read {
		m.reads[block] += 1
		if m.unreadable[block] { return false }
		p^=m.cache[block]
		if block >= DATA && block == m.flip_once { p[0] ~= 1; m.flip_once = 0 }
		return true
	}
	m.step += 1
	if m.cut == m.step {
		if m.reorder {
			// A failed barrier may have persisted nonconsecutive writes,
			// including a complete new root even when the reply was lost.
			for i := len(Image)-1; i >= 0; i -= 2 { m.stable[i] = m.cache[i] }
			m.stable[0] = m.cache[0]
		}
		if m.tear && op == .Write { copy(m.stable[block][:31], p[:31]) }
		return false
	}
	if op == .Flush { m.stable = m.cache } else { m.cache[block] = p^ }
	return true
}
verify :: proc(v: ^Volume, f: ^Entry) -> bool {
	return scan_payload(v, f, nil) == 0
}

empty_document :: proc(v: ^Volume, parent: ^Session, key: string) -> (Session, int) {
	doc, rc := child(v, parent, {action=.Prepare_Create, writable=1}, key)
	if rc == 0 { rc = save(v, &doc, "", 0) }
	return doc, rc
}

fixture :: proc(t: ^testing.T, v: ^Volume, m: ^Medium) -> (Session, Session) {
	d := Device{m, simulate, len(Image), 903, true, m.checkpoints[:]}
	testing.expect_value(t, format(v, d), 0)
	dir := Session{kind = .Collection, id = 1, write = true}
	a, rc := empty_document(v, &dir, "A")
	testing.expect_value(t, rc, 0)
	b, status := empty_document(v, &dir, "B")
	testing.expect_value(t, status, 0)
	return a, b
}
save :: proc(v: ^Volume, s: ^Session, text: string, rev: u64, token: u64 = 991) -> int {
	h := fs.Header{action = .Begin, length = u64(len(text)), revision = rev, token = token}
	_, rc := request(v, s, &h, "")
	if rc != 0 { return rc }
	h.action = .Write
	for start := 0; start < len(text); start += fs.CHUNK {
		h.offset = u64(start)
		_, rc = request(v, s, &h, text[start:min(len(text), start+fs.CHUNK)])
		if rc != 0 { return rc }
	}
	h.action = .Commit
	_, rc = request(v, s, &h, "")
	return rc
}
@(test)
interrupted_publication :: proc(t: ^testing.T) {
	v: Volume
	m := new(Medium)
	defer free(m)
	a, b := fixture(t, &v, m)
	testing.expect_value(t, save(&v, &a, "old", 1, 1001), 0)
	testing.expect_value(t, save(&v, &b, "sibling", 1), 0)
	initial, before := m.stable, v.root
	replacement: [4609]u8
	for &byte, i in replacement { byte = u8(i) }
	d := v.device
	// Two data writes, twenty index pages, two flushes and both roots.
	for cut in 1..=27 {
		for torn in 0..<3 {
			m.stable, m.cache = initial, initial
			m.step, m.cut, m.tear, m.reorder = 0, cut, torn == 1, torn == 2
			testing.expect_value(t, mount(&v, d), 0)
			rc := save(&v, &a, string(replacement[:]), 2, 1002)
			// Staging failures are definite. Once publication starts the
			// provider must stop serving even if the new root reached disk.
			testing.expect_value(t, rc, 0 if cut == 27 else (fs.IO if cut <= 2 else fs.UNCERTAIN))
			testing.expect(t, v.offline == (rc == fs.UNCERTAIN) && v.pinned == {})
			if rc == fs.UNCERTAIN {
				_, status := request(&v, &b, &fs.Header{action=.Stat}, "")
				testing.expect_value(t, status, fs.OFFLINE)
			}
			m.cache = m.stable
			testing.expect_value(t, mount(&v, d), 0)
			// Reconcile through a fresh grant using the original identity.
			root := Session{kind=.Collection, id=1, write=true}
			doc, opened := child(&v, &root, {action=.Reopen, volume=d.id, id=a.id, writable=1}, "")
			testing.expect_value(t, opened, 0)
			info := fs.Header{action=.Stat}
			_, status := request(&v, &doc, &info, "")
			testing.expect(t, status == 0 && info.volume == d.id && info.id == a.id)
			f := &v.files[find(&v.files, 1, "A")]
			sibling := &v.files[find(&v.files, 1, "B")]
			testing.expect(t, f.id == info.id && f.token == info.token && f.revision == info.revision)
			testing.expect(t, verify(&v, f) && verify(&v, sibling))
			testing.expect_value(t, sibling.checksum, hash(transmute([]u8)string("sibling")))
			if rc == 0 || cut >= 25 && m.reorder {
				testing.expect(t, info.revision == 3 && info.token == 1002 && f.checksum == hash(replacement[:]))
				testing.expect_value(t, v.root.generation, before.generation+1)
				// Simulate loss of the successful reply and a stale retry.
				step := m.step
				testing.expect_value(t, save(&v, &doc, "stale", 2, 1003), fs.CONFLICT)
				testing.expect_value(t, m.step, step)
			} else {
				testing.expect(t, info.revision == 2 && info.token == 1001 && f.checksum == hash(transmute([]u8)string("old")))
				testing.expect(t, v.root == before)
			}
		}
	}
}
@(test)
sessions_and_reuse :: proc(t: ^testing.T) {
	v: Volume
	m := new(Medium)
	defer free(m)
	a, b := fixture(t, &v, m)
	root := Session{kind = .Collection, id = 1, write = true}
	reader, rc := child(&v, &root, {action = .Open}, "A")
	testing.expect_value(t, rc, 0)
	testing.expect_value(t, save(&v, &reader, "bad", 1), abi.DENIED)
	_, rc = child(&v, &reader, {action = .Open}, "B")
	testing.expect_value(t, rc, abi.CLOSED)
	second := a
	h := fs.Header{action = .Begin, revision = 1, length = 0}
	_, rc = request(&v, &second, &h, "")
	testing.expect_value(t, rc, 0)
	testing.expect_value(t, save(&v, &a, "winner", 1), 0)
	h.action = .Commit
	_, rc = request(&v, &second, &h, "")
	testing.expect_value(t, rc, fs.CONFLICT)
	manager, _ := child(&v, &root, {action = .Manage}, "")
	h = {action = .Rename, id = a.id, revision = 2}
	_, rc = request(&v, &manager, &h, "renamed")
	testing.expect_value(t, rc, 0)
	fresh, status := empty_document(&v, &root, "A")
	testing.expect(t, status == 0 && fresh.id != a.id)
	testing.expect_value(t, save(&v, &a, "original", 2), 0)
	h = {action = .Remove, id = a.id, revision = 3}
	_, rc = request(&v, &manager, &h, "")
	testing.expect_value(t, rc, 0)
	testing.expect_value(t, save(&v, &a, "stale", 3), abi.CLOSED)
	testing.expect(t, v.files[by_id(&v.files, b.id)].size == 0 && v.files[by_id(&v.files, fresh.id)].size == 0)
}
@(test)
invalid_volume :: proc(t: ^testing.T) {
	v: Volume
	m := new(Medium)
	defer free(m)
	fixture(t, &v, m)
	d := v.device
	d.id += 1
	testing.expect_value(t, mount(&v, d), fs.CORRUPT)
	d.id -= 1
	m.cache[0] = {}
	m.cache[1] = {}
	testing.expect_value(t, mount(&v, d), 0)
	m.cache[SECOND+1] = {}
	testing.expect_value(t, mount(&v, d), fs.CORRUPT)
}

@(test)
bounded_edits_and_reopening :: proc(t: ^testing.T) {
	v: Volume
	m := new(Medium)
	defer free(m)
	a, b := fixture(t, &v, m)
	parent := Session{kind = .Collection, id = 1, write = true}
	list, _ := child(&v, &parent, {action = .List}, "")
	h := fs.Header{action = .Capabilities}
	request(&v, &list, &h, "")
	testing.expect(t, h.token & fs.FEATURE_REOPEN != 0 && h.offset == len(Image)-DATA)
	h = {action = .Begin, revision = 1, length = h.offset*4096}
	_, status := request(&v, &a, &h, "")
	testing.expect_value(t, status, 0)
	testing.expect_value(t, save(&v, &b, "full", 1), abi.NO_SPACE)
	discard(&v, &a)
	testing.expect_value(t, save(&v, &b, "released", 1), 0)
	h = {action = .Reopen, volume = v.device.id, id = b.id}
	other := Session{kind = .Collection, id = 2, write = true}
	_, denied := child(&v, &other, h, "")
	testing.expect_value(t, denied, abi.NOT_FOUND)
	reader, rc := child(&v, &parent, h, "")
	testing.expect(t, rc == 0 && reader.id == b.id && !reader.write)
	_, rc = child(&v, &parent, {action = .Make}, "新")
	testing.expect_value(t, rc, 0)
	h = {action = .Next}
	_, rc = request(&v, &list, &h, "")
	testing.expect_value(t, rc, fs.CONFLICT)
}

@(test)
creation_requires_a_single_use_grant_for_one_name :: proc(t: ^testing.T) {
	v: Volume
	m := new(Medium)
	defer free(m)
	fixture(t, &v, m)
	root := Session{kind=.Collection, id=1, write=true}
	read_only := Session{kind=.Collection, id=1}
	prepare := fs.Header{action=.Prepare_Create, writable=1}
	apply := fs.Header{action=.Apply_Create}
	stat := fs.Header{action=.Stat}
	before := v.root
	_, denied := child(&v, &read_only, prepare, "note")
	_, invalid := child(&v, &root, prepare, "a/b")
	_, exists := child(&v, &root, prepare, "A")
	testing.expect(t, denied == abi.DENIED && invalid == abi.INVALID && exists == fs.EXISTS)
	dropped, rc := child(&v, &root, prepare, "note")
	testing.expect_value(t, rc, 0)
	discard(&v, &dropped)
	doc, status := child(&v, &root, prepare, "note")
	testing.expect(t, status == 0 && v.root == before && find(&v.files, 1, "note") < 0)
	_, access := request(&v, &doc, &stat, "")
	_, rename := request(&v, &doc, &apply, "other")
	testing.expect(t, access == abi.DENIED && rename != 0 && v.root == before)
	_, rc = request(&v, &doc, &apply, "")
	testing.expect_value(t, rc, abi.DENIED)
	rc = save(&v, &doc, "", 0)
	testing.expect(t, rc == 0 && doc.kind == .Document && doc.write && doc.id == before.next)
	_, rc = request(&v, &doc, &apply, "")
	testing.expect(t, rc < 0 && v.root.next == before.next+1 && find(&v.files, 1, "other") < 0)
	testing.expect_value(t, save(&v, &doc, "contents", 1), 0)
}

@(test)
competing_creators_cannot_replace_or_inherit_the_winner :: proc(t: ^testing.T) {
	v: Volume
	m := new(Medium)
	defer free(m)
	fixture(t, &v, m)
	root := Session{kind=.Collection, id=1, write=true}
	file, a := child(&v, &root, {action=.Prepare_Create, writable=1}, "item")
	dir, b := child(&v, &root, {action=.Prepare_Create, writable=1, directory=1}, "item")
	testing.expect(t, a == 0 && b == 0)
	apply := fs.Header{action=.Apply_Create}
	_, rc := request(&v, &dir, &apply, "")
	i := find(&v.files, 1, "item")
	testing.expect(t, rc == 0 && dir.kind != .Collection && i >= 0 && v.files[i].directory == 1)
	before := v.root
	testing.expect_value(t, save(&v, &file, "lose", 0), fs.EXISTS)
	_, rc = request(&v, &dir, &apply, "")
	testing.expect(t, rc == abi.CLOSED && dir.id == 0 && v.root == before)
}

@(test)
first_publication_is_absent_or_complete :: proc(t: ^testing.T) {
	v: Volume
	m := new(Medium)
	defer free(m)
	_, sibling := fixture(t, &v, m)
	testing.expect_value(t, save(&v, &sibling, "keep", 1), 0)
	d, before, parent_rev := v.device, v.root, v.files[0].revision
	initial := m.stable
	root := Session{kind=.Collection, id=1, write=true}
	payload: [4609]u8
	for &c, i in payload { c = u8(i) }
	// Two payload pages plus one metadata bank, two barriers and both roots.
	for cut in 1..=27 {
		for mode in 0..<3 {
			m.stable, m.cache = initial, initial
			m.step, m.cut, m.tear, m.reorder = 0, cut, mode == 1, mode == 2
			testing.expect_value(t, mount(&v, d), 0)
			doc, rc := child(&v, &root, {action=.Prepare_Create, writable=1}, "new")
			testing.expect_value(t, rc, 0)
			rc = save(&v, &doc, string(payload[:]), 0)
			testing.expect_value(t, rc, 0 if cut == 27 else (fs.IO if cut <= 2 else fs.UNCERTAIN))
			testing.expect(t, v.pinned == {})
			m.cache = m.stable
			testing.expect_value(t, mount(&v, d), 0)
			i := find(&v.files, 1, "new")
			if cut == 27 || cut >= 25 && m.reorder {
				testing.expect(t, i >= 0 && v.root.next == before.next+1 && v.root.generation == before.generation+1)
				f := &v.files[i]
				testing.expect(t, f.id == before.next && f.revision == 1 && f.size == len(payload) && f.token == 991)
				testing.expect(t, verify(&v, f) && f.checksum == hash(payload[:]) && v.files[0].revision == parent_rev+1)
			} else {
				testing.expect(t, i < 0 && v.root == before && v.files[0].revision == parent_rev)
			}
			b := &v.files[by_id(&v.files, sibling.id)]
			testing.expect(t, verify(&v, b) && b.checksum == hash(transmute([]u8)string("keep")))
		}
	}
}

@(test)
concurrent_creation_and_cleanup :: proc(t: ^testing.T) {
	v: Volume
	m := new(Medium)
	defer free(m)
	fixture(t, &v, m)
	root := Session{kind=.Collection, id=1, write=true}
	prepare := fs.Header{action=.Prepare_Create, writable=1}
	first, _ := child(&v, &root, prepare, "same")
	second, _ := child(&v, &root, prepare, "same")
	before := v.root
	h := fs.Header{action=.Begin, length=4}
	_, rc := request(&v, &first, &h, "")
	testing.expect_value(t, rc, 0)
	h = {action=.Write}
	_, rc = request(&v, &first, &h, "los")
	testing.expect_value(t, rc, 0)
	h = {action=.Commit}
	_, rc = request(&v, &first, &h, "")
	testing.expect(t, rc == abi.INVALID && find(&v.files, 1, "same") < 0)
	h = {action=.Write, offset=3}
	_, rc = request(&v, &first, &h, "e")
	testing.expect(t, rc == 0 && v.root == before && v.pinned != {})
	testing.expect_value(t, save(&v, &second, "win", 0), 0)
	h = {action=.Commit}
	_, rc = request(&v, &first, &h, "")
	testing.expect(t, rc == fs.EXISTS && v.pinned == {} && v.root.generation == before.generation+1)
	h = {action=.Read, revision=1}
	_, rc = request(&v, &first, &h, "")
	testing.expect_value(t, rc, abi.DENIED)
	data, read_rc := request(&v, &second, &h, "")
	testing.expect(t, read_rc == 0 && data == "win")
	testing.expect_value(t, save(&v, &second, "again", 0), fs.CONFLICT)
}

@(test)
new_document_retry_and_parent_lifetime :: proc(t: ^testing.T) {
	v: Volume
	m := new(Medium)
	defer free(m)
	a, _ := fixture(t, &v, m)
	root := Session{kind=.Collection, id=1, write=true}
	dir, _ := child(&v, &root, {action=.Make, writable=1}, "dir")
	prepare := fs.Header{action=.Prepare_Create, writable=1}
	doc, _ := child(&v, &dir, prepare, "file")
	retry, _ := child(&v, &root, prepare, "retry")
	h := fs.Header{action=.Begin, length=(len(Image)-DATA)*4096, revision=1}
	_, rc := request(&v, &a, &h, "")
	testing.expect_value(t, rc, 0)
	testing.expect_value(t, save(&v, &retry, "full", 0), abi.NO_SPACE)
	testing.expect(t, find(&v.files, root.id, "retry") < 0)
	discard(&v, &a)
	testing.expect_value(t, save(&v, &retry, "retry", 0), 0)
	testing.expect(t, retry.kind == .Document && v.files[by_id(&v.files, retry.id)].revision == 1)
	h = {action=.Begin, length=4}
	_, rc = request(&v, &doc, &h, "")
	testing.expect(t, rc == 0 && v.pinned != {})
	discard(&v, &doc)
	testing.expect(t, v.pinned == {} && find(&v.files, dir.id, "file") < 0)
	stale, _ := child(&v, &dir, prepare, "gone")
	h = {action=.Begin}
	_, rc = request(&v, &stale, &h, "")
	testing.expect_value(t, rc, 0)
	manager, _ := child(&v, &root, {action=.Manage}, "")
	h = {action=.Remove, id=dir.id, revision=1}
	_, rc = request(&v, &manager, &h, "")
	testing.expect_value(t, rc, 0)
	fresh, _ := child(&v, &root, {action=.Make, writable=1}, "dir")
	h = {action=.Commit}
	_, rc = request(&v, &stale, &h, "")
	testing.expect(t, rc == abi.CLOSED && fresh.id != dir.id && find(&v.files, fresh.id, "gone") < 0)
	testing.expect_value(t, save(&v, &doc, "bad", 0), abi.CLOSED)
}

// A question about losing these files stays valid only while this counter does.
@(test)
every_visible_change_raises_the_generation :: proc(t: ^testing.T) {
	v: Volume
	m := new(Medium)
	defer free(m)
	a, _ := fixture(t, &v, m)
	root := Session{kind=.Collection, id=1, write=true}
	seen := v.root.generation
	changed :: proc(t: ^testing.T, v: ^Volume, seen: ^u64, name: string) {
		testing.expectf(t, v.root.generation > seen^, "%s left the generation alone", name)
		seen^ = v.root.generation
	}
	manage :: proc(t: ^testing.T, v: ^Volume, dir: ^Session, action: fs.Action, id, revision: u64, name := "") {
		manager, _ := child(v, dir, {action=.Manage}, "")
		h := fs.Header{action=action, id=id, revision=revision}
		_, rc := request(v, &manager, &h, name)
		testing.expect_value(t, rc, 0)
	}
	testing.expect_value(t, save(&v, &a, "same size", 1), 0)
	changed(t, &v, &seen, "first save")
	testing.expect_value(t, save(&v, &a, "SAME SIZE", 2), 0)
	changed(t, &v, &seen, "same length")
	testing.expect_value(t, save(&v, &a, "SAME SIZE", 3), 0)
	changed(t, &v, &seen, "same bytes")
	extra, _ := empty_document(&v, &root, "extra")
	changed(t, &v, &seen, "new file")
	dir, _ := child(&v, &root, {action=.Make, writable=1}, "dir")
	changed(t, &v, &seen, "new directory")
	manage(t, &v, &root, .Rename, extra.id, 1, "renamed")
	changed(t, &v, &seen, "rename")
	source, target := move_pair(t, &v, &root, &dir, "renamed", "moved")
	testing.expect_value(t, move(&v, &source, &target), 0)
	changed(t, &v, &seen, "move")
	manage(t, &v, &dir, .Remove, extra.id, 1)
	changed(t, &v, &seen, "removal")
	// Reading, listing and an abandoned write change nothing anyone could lose.
	before := v.files
	h := fs.Header{action=.Read, revision=4}
	data, rc := request(&v, &a, &h, "")
	testing.expect(t, rc == 0 && data == "SAME SIZE")
	list, _ := child(&v, &root, {action=.List}, "")
	h = {action=.Next}
	request(&v, &list, &h, "")
	h = {action=.Begin, revision=4, length=9}
	request(&v, &a, &h, "")
	h = {action=.Write}
	request(&v, &a, &h, "abandoned")
	h = {action=.Discard}
	request(&v, &a, &h, "")
	testing.expect(t, v.root.generation == seen && v.files == before)
}
