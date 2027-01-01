#+build !freestanding
package store

import "core:testing"
import "os:abi"
import fs "os:storage"

@(test)
selection_binds_revision_then_live_task_preserves_the_seal :: proc(t: ^testing.T) {
	v: Volume
	m := new(Medium)
	defer free(m)
	fixture(t, &v, m)
	s: Session
	root := Session{kind=.Load_Root}
	h := fs.Header{action=.Select_Command}
	_, rc := select_command(&v, &root, h, "greet")
	testing.expect_value(t, rc, abi.NOT_FOUND)
	testing.expect_value(t, prepare_install(&v, &s, candidate("first")), 0)
	testing.expect_value(t, ready(&v, &s, "first"), 0)
	testing.expect_value(t, commit_install(&v, &s), 0)
	_, rc = select_command(&v, &s, h, "greet")
	testing.expect_value(t, rc, abi.DENIED)
	doc, status := select_command(&v, &root, h, "greet")
	testing.expect(t, status == 0 && doc.lease != 0 && !doc.write)
	id := doc.id
	h = {action=.Selected}
	data: string
	data, rc = request(&v, &doc, &h, "")
	r: fs.Registration
	testing.expect(t, rc == 0 && fs.decode_registration(data, &r) && r.active == id && h.id == id)
	testing.expect_value(t, save(&v, &doc, "bad", 1), abi.DENIED)
	for item in ([]string{"second", "third"}) {
		testing.expect_value(t, prepare_install(&v, &s, candidate(item), true), 0)
		testing.expect_value(t, ready(&v, &s, item), 0)
		testing.expect_value(t, commit_install(&v, &s), 0)
	}
	h = {action=.Selected}
	_, rc = request(&v, &doc, &h, "")
	testing.expect_value(t, rc, fs.CONFLICT)
	collect(t, &v, 0)
	h = {action=.Read, revision=1}
	data, rc = request(&v, &doc, &h, "")
	testing.expect(t, rc == 0 && data == "first")
	release(&v, &doc)
	d := v.device
	testing.expect_value(t, mount(&v, d), 0)
	gen := v.root.generation
	h = {action=.Prune}
	testing.expect_value(t, prune(&v, &h, nil), fs.OFFLINE)
	live := fs.Live_Builds{version=fs.VERSION, volume=d.id+1}
	testing.expect_value(t, prune(&v, &h, &live), fs.OFFLINE)
	live.volume, live.seals[0] = d.id, max(u64)
	testing.expect_value(t, prune(&v, &h, &live), fs.CORRUPT)
	live.seals = {0=id, 1=id}
	testing.expect_value(t, prune(&v, &h, &live), fs.CORRUPT)
	live.digests = {0=r.build.digest, 1=r.build.digest}
	testing.expect_value(t, prune(&v, &h, &live), 0)
	live.seals[0] = 0
	testing.expect_value(t, prune(&v, &h, &live), fs.CORRUPT)
	live.digests[0] = {}
	testing.expect_value(t, prune(&v, &h, &live), 0)
	testing.expect(t, h.length == 0 && v.root.generation == gen && by_id(&v.files, id) >= 0)
	collect(t, &v, 1)
	testing.expect(t, by_id(&v.files, id) < 0)
}

@(test)
previous_is_read_only_leased_and_never_a_launch_selection :: proc(t: ^testing.T) {
	v: Volume
	m := new(Medium)
	defer free(m)
	fixture(t, &v, m)
	s: Session
	root := Session{kind=.Registry_Root}
	h := fs.Header{action=.Select_Previous}
	for item in ([]string{"first", "second"}) {
		testing.expect_value(t, prepare_install(&v, &s, candidate(item), true), 0)
		testing.expect_value(t, ready(&v, &s, item), 0)
		testing.expect_value(t, commit_install(&v, &s), 0)
		if item == "first" {
			_, _, rc := select_previous(&v, &root, h, "greet")
			testing.expect_value(t, rc, fs.NO_PREVIOUS)
		}
	}
	for kind in ([]Kind{.Load_Root, .Install_Root, .Uninstall_Root, .Inventory, .Document, .Collection}) {
		_, _, rc := select_previous(&v, &Session{kind=kind}, h, "greet")
		testing.expect_value(t, rc, abi.DENIED)
	}
	doc, old, status := select_previous(&v, &root, h, "greet")
	testing.expect(t, status == 0 && old != nil && doc.lease != 0 && !doc.write)
	if old == nil { return }
	testing.expect(t, doc.boundary == 0 && doc.id == old.rollback && doc.id != old.active)
	h.id = old.id
	_, _, rc := select_previous(&v, &root, h, "greet")
	testing.expect_value(t, rc, abi.INVALID)
	other, same, code := select_previous(&v, &root, h, "")
	testing.expect(t, code == 0 && same == old && other == doc)
	release(&v, &other)
	h.id = doc.id
	_, _, rc = select_previous(&v, &root, h, "")
	testing.expect_value(t, rc, abi.NOT_FOUND)
	h = {action=.Selected}
	_, rc = request(&v, &doc, &h, "")
	testing.expect_value(t, rc, abi.DENIED)
	testing.expect_value(t, save(&v, &doc, "bad", 1), abi.DENIED)
	live := fs.Live_Builds{volume=v.device.id, version=fs.VERSION}
	for mask: u64 = 0; mask < 4; mask += 1 {
		live.seals, live.digests = {}, {}
		if mask&1 != 0 { live.seals[0], live.digests[0] = old.active, old.build.digest }
		if mask&2 != 0 { live.seals[1], live.digests[1] = old.rollback, old.previous }
		got, result := running_pair(old, &live)
		testing.expect(t, result == 0 && got == mask)
	}
	live.digests[1] = {}
	_, rc = running_pair(old, &live)
	testing.expect_value(t, rc, fs.CORRUPT)
	live.volume += 1
	_, rc = running_pair(old, &live)
	testing.expect_value(t, rc, fs.OFFLINE)
	testing.expect_value(t, prepare_install(&v, &s, candidate("third"), true), 0)
	testing.expect_value(t, ready(&v, &s, "third"), 0)
	testing.expect_value(t, commit_install(&v, &s), 0)
	collect(t, &v, 0)
	h = {action=.Read, revision=1}
	data, result := request(&v, &doc, &h, "")
	testing.expect(t, result == 0 && data == "first")
	release(&v, &doc)
	collect(t, &v, 1)
}

@(test)
reconciliation_needs_a_barrier_browsing_does_not :: proc(t: ^testing.T) {
	v: Volume
	m := new(Medium)
	defer free(m)
	fixture(t, &v, m)
	s: Session
	c := candidate("first")
	testing.expect_value(t, prepare_install(&v, &s, c), 0)
	testing.expect_value(t, ready(&v, &s, "first"), 0)
	testing.expect_value(t, commit_install(&v, &s), 0)
	cursor, status := prepare_registry(&v, &Session{kind=.Registry_Root}, {action=.Inventory}, "")
	testing.expect_value(t, status, 0)
	m.cut = m.step + 1
	h := fs.Header{action=.Lookup, volume=v.device.id}
	raw, rc := request(&v, &cursor, &h, string(c.app_id[:]))
	testing.expect(t, rc == 0 && raw != "" && m.step+1 == m.cut)
	h.action = .Confirm_Registration
	_, rc = request(&v, &cursor, &h, string(c.app_id[:]))
	testing.expect(t, rc == fs.IO && m.step == m.cut)
	confirmed, result := request(&v, &cursor, &h, string(c.app_id[:]))
	testing.expect(t, result == 0 && confirmed == raw && m.step == m.cut+1)
}
