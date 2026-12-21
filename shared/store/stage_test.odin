#+build !freestanding
package store

import "core:testing"
import "os:abi"
import "os:sha256"
import fs "os:storage"

stage_digest :: proc(data: []u8) -> [32]u8 {
	ctx := sha256.start_hash()
	sha256.hash_bytes(&ctx, data)
	return sha256.finish_hash(&ctx)
}

stage_data :: proc(v: ^Volume, s: ^Session, data: []u8) -> int {
	factory := Session{kind=.Stage_Root}
	next, status := prepare_stage(v, &factory, {action=.Prepare_Stage}, "")
	if status != 0 { return status }
	s^ = next
	key := stage_digest(data)
	h := fs.Header{action=.Begin, length=u64(len(data))}
	_, rc := request(v, s, &h, string(key[:]))
	if rc != 0 || h.id != 0 { return rc }
	for i := 0; i < len(data); i += fs.CHUNK {
		h = {action=.Write, offset=u64(i)}
		_, rc = request(v, s, &h, string(data[i:min(len(data), i+fs.CHUNK)]))
		if rc != 0 { return rc }
	}
	return 0
}

seal_all :: proc(v: ^Volume, s: ^Session) -> int {
	size := s.staged.size
	for i: u64 = 0; i < size; i += 4096 {
		h := fs.Header{action=.Seal, offset=i}
		_, rc := request(v, s, &h, "")
		if rc != 0 { return rc }
		if h.offset != min(i+4096, size) { return abi.INVALID }
		if h.offset == size && (h.id == 0 || h.token != h.id || h.length != size ||
		                        h.revision != 1 || h.writable != 0 || h.durable != 1) { return abi.INVALID }
	}
	return 0
}

@(test)
stage_is_private_and_sealed_once :: proc(t: ^testing.T) {
	v: Volume
	m := new(Medium)
	defer free(m)
	fixture(t, &v, m)
	root := Session{kind=.Collection, write=true, id=1}
	_, refused := prepare_stage(&v, &root, {action=.Prepare_Stage}, "")
	testing.expect_value(t, refused, abi.DENIED)
	_, rc := child(&v, &root, {action=.Prepare_Stage}, "")
	testing.expect(t, rc != 0)
	s, rival: Session
	data: [4900]u8
	data[4899] = 7
	id := v.root.next
	testing.expect_value(t, stage_data(&v, &s, data[:]), 0)
	testing.expect_value(t, stage_data(&v, &rival, data[:]), 0)
	key := sha256.hex(stage_digest(data[:]))
	testing.expect(t, find(&v.files, 0, string(key[:])) < 0)
	for action in ([]fs.Action{.Stat, .Read, .Commit, .Remove, .Rename}) {
		h := fs.Header{action=action}
		_, status := request(&v, &s, &h, "")
		testing.expect_value(t, status, abi.DENIED)
	}
	testing.expect_value(t, seal_all(&v, &s), 0)
	testing.expect_value(t, seal_all(&v, &rival), fs.EXISTS)
	testing.expect(t, v.pinned == {} && s.id == id && !s.write && v.root.next == id+1)
	testing.expect_value(t, save(&v, &s, "bad", 1), abi.DENIED)
	h := fs.Header{action=.Read, offset=4899, revision=1}
	last, status := request(&v, &s, &h, "")
	testing.expect(t, last == "\x07" && status == 0)
	// ID zero identifies free rows during allocation. A zero-initialized
	// session must never become the parent of all private seals.
	empty := Session{}
	_, zero := child(&v, &empty, {action=.Open}, string(key[:]))
	testing.expect_value(t, zero, abi.CLOSED)
	wrong := Session{kind=.Document, id=id, write=true}
	testing.expect_value(t, save(&v, &wrong, "overwrite", 1), abi.DENIED)
	wrong.kind = .Collection
	_, status = child(&v, &wrong, {action=.View}, "")
	testing.expect_value(t, status, abi.CLOSED)
	for i in 1..=5 {
		root.id = u64(i)
		_, open := child(&v, &root, {action=.Open}, string(key[:]))
		_, reopen := child(&v, &root, {action=.Reopen, volume=v.device.id, id=id, writable=1}, "")
		testing.expect(t, open == abi.NOT_FOUND && reopen == abi.NOT_FOUND)
		manager, _ := child(&v, &root, {action=.Manage}, "")
		h = {action=.Remove, id=id, revision=1}
		_, access := request(&v, &manager, &h, "")
		testing.expect_value(t, access, abi.DENIED)
	}
	gen, d := v.root.generation, v.device
	testing.expect_value(t, mount(&v, d), 0)
	testing.expect_value(t, stage_data(&v, &s, data[:]), 0)
	testing.expect(t, s.id == id && !s.staging)
	testing.expect_value(t, seal_all(&v, &s), 0)
	testing.expect(t, gen == v.root.generation && s.id == id)
	// The content checksum alone cannot authenticate the digest key.
	i := by_id(&v.files, id)
	v.work = v.files
	v.work[i].name[0] = 'a' if key[0] != 'a' else 'b'
	testing.expect(t, !verify(&v, &v.work[i]))
	v.work[i].token = 0
	testing.expect(t, !valid(&v, v.root))
}

@(test)
stage_checks_actual_bytes_and_discards_incomplete_work :: proc(t: ^testing.T) {
	v: Volume
	m := new(Medium)
	defer free(m)
	fixture(t, &v, m)
	data: [4609]u8
	s: Session
	gen := v.root.generation
	testing.expect_value(t, stage_data(&v, &s, data[:]), 0)
	m.cache[s.staged.first+1][512] = 1
	testing.expect_value(t, seal_all(&v, &s), fs.CORRUPT)
	testing.expect(t, v.pinned == {} && v.root.generation == gen)
	testing.expect_value(t, stage_data(&v, &s, data[:]), 0)
	h := fs.Header{action=.Seal, offset=4096}
	_, rc := request(&v, &s, &h, "")
	testing.expect(t, rc == abi.INVALID && v.pinned == {})
	s = {kind=.Stage}
	h = {action=.Begin, length=99}
	key := stage_digest(data[:])
	_, rc = request(&v, &s, &h, string(key[:]))
	testing.expect_value(t, rc, 0)
	h = {action=.Seal}
	_, rc = request(&v, &s, &h, "")
	testing.expect(t, rc == abi.INVALID && v.pinned == {})
	testing.expect_value(t, stage_data(&v, &s, data[:]), 0)
	discard(&v, &s) // last endpoint release
	testing.expect(t, v.pinned == {} && v.root.generation == gen)
	for &used in v.pinned { used = true }
	testing.expect_value(t, stage_data(&v, &s, data[:]), abi.NO_SPACE)
	v.pinned = {}
	v.read_only = true
	testing.expect_value(t, stage_data(&v, &s, data[:]), abi.DENIED)
	v.read_only, v.device.durable = false, false
	testing.expect_value(t, stage_data(&v, &s, data[:]), abi.DENIED)
}

@(test)
interrupted_seal_is_absent_or_complete :: proc(t: ^testing.T) {
	v: Volume
	m := new(Medium)
	defer free(m)
	a, _ := fixture(t, &v, m)
	testing.expect_value(t, save(&v, &a, "sibling", 1), 0)
	data: [4609]u8
	for &b, i in data { b = u8(i) }
	key := sha256.hex(stage_digest(data[:]))
	initial, d, id := m.stable, v.device, v.root.next
	// Two payload pages, a readback barrier, twenty metadata pages,
	// the bank barrier, both roots and the final flush, plus a clean run.
	for cut in 1..=28 {
		for fault in 0..<3 {
			m.stable, m.cache = initial, initial
			m.step, m.cut, m.tear, m.reorder = 0, cut, fault == 1, fault == 2
			testing.expect_value(t, mount(&v, d), 0)
			s: Session
			rc := stage_data(&v, &s, data[:])
			if rc == 0 { rc = seal_all(&v, &s) }
			testing.expect(t, (rc == 0) == (cut == 28))
			testing.expect(t, v.pinned == {})
			m.cache = m.stable
			testing.expect_value(t, mount(&v, d), 0)
			i := find(&v.files, 0, string(key[:]))
			if rc == 0 || cut >= 26 && m.reorder {
				testing.expect(t, i >= 0 && v.files[i].id == id && verify(&v, &v.files[i]))
			} else {
				testing.expect(t, i < 0 && v.root.next == id)
			}
			sibling := &v.files[by_id(&v.files, a.id)]
			testing.expect(t, verify(&v, sibling) && sibling.checksum == hash(transmute([]u8)string("sibling")))
		}
	}
}
