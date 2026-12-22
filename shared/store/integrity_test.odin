#+build !freestanding
package store

import "core:testing"
import "os:abi"
import fs "os:storage"

expect_read :: proc(t: ^testing.T, v: ^Volume, s: ^Session, rev, offset: u64, expected: string, code := 0) {
	h := fs.Header{action=.Read, revision=rev, offset=offset}
	bytes, rc := request(v, s, &h, "")
	testing.expect_value(t, rc, code)
	testing.expect_value(t, bytes, expected)
}

@(test)
verify_cache_fills_and_retry_once :: proc(t: ^testing.T) {
	v: Volume
	m := new(Medium)
	defer free(m)
	a, b := fixture(t, &v, m)
	testing.expect_value(t, save(&v, &a, "total 100", 1), 0)
	testing.expect_value(t, save(&v, &b, "keep", 1), 0)
	first := v.files[by_id(&v.files, a.id)].first
	m.flip_once = first
	expect_read(t, &v, &a, 2, 6, "100")
	expect_read(t, &v, &a, 2, 0, "total 100")
	testing.expect(t, m.reads[first] == 2 && !v.read_only)
	// Another session sees persistent corruption. Neither a cached
	// reader nor a replacement begun before discovery may bypass it.
	reader, writer := Session{kind=.Document, id=a.id}, b
	h := fs.Header{action=.Begin, revision=2, length=1}
	_, rc := request(&v, &writer, &h, "")
	testing.expect_value(t, rc, 0)
	h = {action=.Write}
	_, rc = request(&v, &writer, &h, "x")
	testing.expect_value(t, rc, 0)
	generation, writes := v.root.generation, m.step
	m.cache[first][6] ~= 8
	expect_read(t, &v, &reader, 2, 0, "", fs.CORRUPT)
	expect_read(t, &v, &a, 2, 0, "", fs.CORRUPT)
	testing.expect(t, v.read_only && !v.registry_bad && reader.cached == 0 && m.reads[first] == 4)
	h = {action=.Commit}
	_, rc = request(&v, &writer, &h, "")
	testing.expect(t, rc == abi.DENIED && v.pinned == {} && v.root.generation == generation && m.step == writes)
	testing.expect_value(t, save(&v, &b, "denied", 2), abi.DENIED)
	expect_read(t, &v, &b, 2, 0, "keep")
}

@(test)
checkpoint_boundaries_survive_mount_and_reuse :: proc(t: ^testing.T) {
	v: Volume
	m := new(Medium)
	defer free(m)
	a, _ := fixture(t, &v, m)
	payload: [2*len(Page)+7]u8
	for &b, i in payload { b = u8(i/len(Page)+1) }
	testing.expect_value(t, save(&v, &a, string(payload[:]), 1), 0)
	first := v.files[by_id(&v.files, a.id)].first
	m.checkpoints = {}
	d := v.device
	m.flip_once = first+1
	testing.expect_value(t, mount(&v, d), 0)
	testing.expect(t, !v.read_only && m.reads[first+1] == 2)
	// The partial final page excludes padding, even when read first.
	m.cache[first+2][7] ~= 8
	m.reads = {}
	for i in ([]int{2, 0, 1}) {
		offset := i*len(Page)
		expect_read(t, &v, &a, 2, u64(offset), string(payload[offset:min(offset+fs.CHUNK, len(payload))]))
		testing.expect_value(t, m.reads[first+u64(i)], 1)
	}
	expect_read(t, &v, &a, 2, 8191, string(payload[8191:8192]))
	testing.expect_value(t, m.reads[first+1], 1)
	// Two publications return to the same physical pages with a new
	// revision. Checkpoints and cache hits must follow the new bytes.
	stale := a
	testing.expect_value(t, save(&v, &a, "short", 2), 0)
	for &b in payload { b += 10 }
	testing.expect_value(t, save(&v, &a, string(payload[:]), 3), 0)
	testing.expect_value(t, v.files[by_id(&v.files, a.id)].first, first)
	expect_read(t, &v, &stale, 2, 4096, "", fs.CONFLICT)
	expect_read(t, &v, &stale, 4, 4096, string(payload[4096:4096+fs.CHUNK]))
	expect_read(t, &v, &stale, 4, 8192, string(payload[8192:]))
	// Replacing a full block with another valid block must be detected
	// before returning even the first requested byte of that block.
	m.cache[first+1] = m.cache[first]
	expect_read(t, &v, &stale, 4, 8191, "", fs.CORRUPT)
	testing.expect(t, v.read_only && stale.cached == 0)
}

@(test)
failed_read_never_seeds_a_cache :: proc(t: ^testing.T) {
	v: Volume
	m := new(Medium)
	defer free(m)
	a, _ := fixture(t, &v, m)
	payload: [8192]u8
	payload[8191] = 'z'
	testing.expect_value(t, save(&v, &a, string(payload[:]), 1), 0)
	first := v.files[by_id(&v.files, a.id)].first
	m.unreadable[first+1] = true
	expect_read(t, &v, &a, 2, 8191, "", fs.IO)
	testing.expect(t, !v.read_only && a.cached == 0 && m.reads[first+1] == 1)
	m.unreadable[first+1] = false
	expect_read(t, &v, &a, 2, 8191, "z")
	// A failed diagnostic rescan may not rewrite the trusted prefix.
	m.cache[first][1] ~= 1
	testing.expect(t, !verify(&v, &v.files[by_id(&v.files, a.id)]))
	expect_read(t, &v, &a, 2, 4095, "", fs.CORRUPT)
	d := v.device
	testing.expect_value(t, mount(&v, d), 0)
	testing.expect(t, v.read_only && v.damaged[by_id(&v.files, a.id)])
	d.checkpoints = d.checkpoints[:len(Image)-1]
	testing.expect_value(t, mount(&v, d), abi.INVALID)
	testing.expect_value(t, format(&v, d), abi.INVALID)
}

@(test)
committed_seal_damage_blocks_launch_and_cleanup :: proc(t: ^testing.T) {
	v: Volume
	m := new(Medium)
	defer free(m)
	fixture(t, &v, m)
	data: [5000]u8
	r := install_fixture(t, &v, string(data[:]))
	i := by_id(&v.files, r.active)
	first := v.files[i].first
	m.cache[first+1][700] ~= 1
	root := Session{kind=.Load_Root}
	h := fs.Header{action=.Select_Command}
	selection, rc := select_command(&v, &root, h, "greet")
	testing.expect_value(t, rc, 0)
	expect_read(t, &v, &selection, 1, 4096, "", fs.CORRUPT)
	testing.expect(t, v.registry_bad && v.read_only && v.damaged[i])
	_, rc = select_command(&v, &root, h, "greet")
	testing.expect_value(t, rc, fs.CORRUPT)
	h = {action=.Prune}
	cleanup := Session{kind=.Pruner}
	_, rc = request(&v, &cleanup, &h, "")
	testing.expect_value(t, rc, fs.CORRUPT)
	release(&v, &selection)
	testing.expect(t, v.leases == {} && v.registrations[0] == r)
}

@(test)
unreadable_last_page_during_mount :: proc(t: ^testing.T) {
	v: Volume
	m := new(Medium)
	defer free(m)
	a, b := fixture(t, &v, m)
	payload: [len(Page)+1]u8
	payload[0], payload[len(Page)] = 'a', 'z'
	testing.expect_value(t, save(&v, &a, string(payload[:]), 1), 0)
	testing.expect_value(t, save(&v, &b, "sibling", 1), 0)
	d, root, writes := v.device, v.root, m.step
	last := v.files[by_id(&v.files, a.id)].first+1

	// The first page is readable, but the scan cannot finish. Restore
	// the medium before opening either document to isolate mount state.
	m.checkpoints, m.reads = {}, {}
	m.unreadable[last] = true
	testing.expect_value(t, mount(&v, d), 0)
	m.unreadable[last] = false
	testing.expect(t, m.reads[last-1] > 0 && m.reads[last] > 0)
	testing.expect(t, v.read_only && !v.offline && !v.registry_bad)
	testing.expect(t, v.damaged[by_id(&v.files, a.id)] && !v.damaged[by_id(&v.files, b.id)])
	reader := Session{kind=.Document, id=a.id}
	sibling := Session{kind=.Document, id=b.id, write=true}
	expect_read(t, &v, &reader, 2, 0, "", fs.CORRUPT)
	expect_read(t, &v, &sibling, 2, 0, "sibling")
	testing.expect_value(t, save(&v, &sibling, "blocked", 2), abi.DENIED)
	testing.expect(t, v.root == root && m.step == writes)

	// A fresh scan can verify the original revision without any repair.
	m.checkpoints = {}
	testing.expect_value(t, mount(&v, d), 0)
	testing.expect(t, !v.read_only && !v.offline && v.root == root && m.step == writes)
	reader = Session{kind=.Document, id=a.id}
	expect_read(t, &v, &reader, 2, len(Page), "z")
}
