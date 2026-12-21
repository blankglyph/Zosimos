#+build !freestanding
package store

import "core:testing"
import "os:abi"
import fs "os:storage"

@(test)
navigation_is_relative_to_the_supplied_grant :: proc(t: ^testing.T) {
	v: Volume
	m := new(Medium)
	defer free(m)
	doc, _ := fixture(t, &v, m)
	root := Session{kind=.Collection, id=1, write=true}
	make_dir := fs.Header{action=.Make, writable=1}
	base, _ := child(&v, &root, make_dir, "base")
	sub, _ := child(&v, &base, make_dir, "child")
	view, _ := child(&v, &base, {action=.View}, "")
	up := fs.Header{action=.Ascend, id=sub.id, volume=v.device.id, durable=1, offset=1}
	parent, rc := child(&v, &view, up, "")
	testing.expect(t, rc == 0 && parent.id == base.id && !parent.write)
	up.writable = 1
	_, rc = child(&v, &view, up, "")
	testing.expect_value(t, rc, abi.DENIED)
	up.writable, up.offset = 0, 2
	_, rc = child(&v, &view, up, "")
	testing.expect_value(t, rc, fs.AT_ROOT)
	parent, rc = child(&v, &root, up, "")
	testing.expect(t, rc == 0 && parent.id == root.id)

	locate := fs.Header{action=.Locate, id=sub.id, volume=v.device.id, durable=1}
	for query in ([]fs.Header{locate, up}) {
		wrong := query
		for id in ([]u64{0, root.id, doc.id, 2, max(u64)}) {
			wrong.id = id
			_, rc = child(&v, &view, wrong, "")
			testing.expect_value(t, rc, abi.NOT_FOUND)
		}
		wrong = query
		wrong.volume += 1
		_, rc = child(&v, &root, wrong, "")
		testing.expect_value(t, rc, abi.NOT_FOUND)
		wrong = query
		wrong.durable = 0
		_, rc = child(&v, &root, wrong, "")
		testing.expect_value(t, rc, abi.NOT_FOUND)
	}
	lineage: Session
	lineage, rc = child(&v, &view, locate, "")
	testing.expect_value(t, rc, 0)
	next := fs.Header{action=.Next}
	part: string
	part, rc = request(&v, &lineage, &next, "")
	testing.expect(t, rc == 0 && part == "child")
	_, rc = request(&v, &lineage, &next, "")
	testing.expect_value(t, rc, abi.NOT_FOUND)
	stat := fs.Header{action=.Stat}
	_, rc = request(&v, &lineage, &stat, "")
	testing.expect_value(t, rc, abi.DENIED)
}

@(test)
lineage_never_mixes_names_or_follows_a_replacement :: proc(t: ^testing.T) {
	v: Volume
	m := new(Medium)
	defer free(m)
	fixture(t, &v, m)
	root := Session{kind=.Collection, id=1, write=true}
	make_dir := fs.Header{action=.Make, writable=1}
	base, _ := child(&v, &root, make_dir, "base")
	sub, _ := child(&v, &base, make_dir, "child")
	locate := fs.Header{action=.Locate, id=sub.id, volume=v.device.id, durable=1}
	lineage, _ := child(&v, &root, locate, "")
	next := fs.Header{action=.Next}
	part, rc := request(&v, &lineage, &next, "")
	testing.expect(t, rc == 0 && part == "child")
	manager, _ := child(&v, &root, {action=.Manage}, "")
	change := fs.Header{action=.Rename, id=base.id, revision=2}
	_, rc = request(&v, &manager, &change, "old")
	testing.expect_value(t, rc, 0)
	_, rc = request(&v, &lineage, &next, "")
	testing.expect_value(t, rc, fs.CONFLICT)
	lineage, _ = child(&v, &root, locate, "")
	request(&v, &lineage, &next, "")
	part, rc = request(&v, &lineage, &next, "")
	testing.expect(t, rc == 0 && part == "old")
	manager, _ = child(&v, &base, {action=.Manage}, "")
	change = {action=.Remove, id=sub.id, revision=1}
	_, rc = request(&v, &manager, &change, "")
	testing.expect_value(t, rc, 0)
	fresh, _ := child(&v, &base, make_dir, "child")
	testing.expect(t, fresh.id != sub.id)
	_, rc = child(&v, &root, locate, "")
	testing.expect_value(t, rc, abi.NOT_FOUND)
	_, rc = child(&v, &sub, {action=.List}, "")
	testing.expect_value(t, rc, abi.CLOSED)
}
