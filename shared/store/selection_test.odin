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
