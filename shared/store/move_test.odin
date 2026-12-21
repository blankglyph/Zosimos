#+build !freestanding
package store

import "core:testing"
import "os:abi"
import fs "os:storage"

move_pair :: proc(t: ^testing.T, v: ^Volume, src, dst: ^Session, old, fresh: string) -> (Session, Session) {
	source, a := child(v, src, {action=.Move_From, writable=1}, old)
	target, b := child(v, dst, {action=.Move_To, writable=1}, fresh)
	testing.expect(t, a == 0 && b == 0)
	return source, target
}

@(test)
move_preserves_open_document_and_invalidates_both_listings :: proc(t: ^testing.T) {
	v: Volume
	m := new(Medium)
	defer free(m)
	doc, _ := fixture(t, &v, m)
	root := Session{kind=.Collection, write=true, id=1}
	dst, _ := child(&v, &root, {action=.Make, writable=1}, "dst")
	testing.expect_value(t, save(&v, &doc, "old", 1), 0)
	a, _ := child(&v, &root, {action=.List}, "")
	b, _ := child(&v, &dst, {action=.List}, "")
	// An in-flight content save must not restore the old name or parent.
	h := fs.Header{action=.Begin, revision=2, length=3}
	_, rc := request(&v, &doc, &h, "")
	testing.expect_value(t, rc, 0)
	h = {action=.Write}
	_, rc = request(&v, &doc, &h, "new")
	testing.expect_value(t, rc, 0)
	source, target := move_pair(t, &v, &root, &dst, "A", "moved")
	before, old := v.root, v.files[by_id(&v.files, doc.id)]
	testing.expect_value(t, move(&v, &source, &target), 0)
	testing.expect_value(t, move(&v, &source, &target), abi.DENIED)
	testing.expect(t, v.root.generation == before.generation+1 && v.root.next == before.next)
	expect := old
	expect.name = {}
	expect.count = u8(copy(expect.name[:], transmute([]u8)string("moved")))
	expect.parent = dst.id
	testing.expect(t, v.files[by_id(&v.files, doc.id)] == expect && find(&v.files, root.id, "A") < 0)
	for cursor in ([]^Session{&a, &b}) {
		h = {action=.Next}
		_, rc = request(&v, cursor, &h, "")
		testing.expect_value(t, rc, fs.CONFLICT)
	}
	h = {action=.Commit}
	_, rc = request(&v, &doc, &h, "")
	testing.expect(t, rc == 0 && h.id == old.id && h.revision == 3)
	reopen := fs.Header{action=.Reopen, volume=v.device.id, id=old.id}
	_, rc = child(&v, &root, reopen, "")
	testing.expect_value(t, rc, abi.NOT_FOUND)
	reader, status := child(&v, &dst, reopen, "")
	testing.expect_value(t, status, 0)
	h = {action=.Read, revision=3}
	data, result := request(&v, &reader, &h, "")
	testing.expect(t, result == 0 && data == "new")
	epoch := v.files[by_id(&v.files, dst.id)].revision
	source, target = move_pair(t, &v, &dst, &dst, "moved", "final")
	testing.expect_value(t, move(&v, &source, &target), 0)
	testing.expect_value(t, v.files[by_id(&v.files, dst.id)].revision, epoch+1)
}

@(test)
move_rechecks_selection_and_refuses_collisions :: proc(t: ^testing.T) {
	v: Volume
	m := new(Medium)
	defer free(m)
	doc, _ := fixture(t, &v, m)
	root := Session{kind=.Collection, write=true, id=1}
	dst, _ := child(&v, &root, {action=.Make, writable=1}, "dst")
	view, _ := child(&v, &root, {action=.View}, "")
	for action in ([]fs.Action{.Move_From, .Move_To}) {
		_, denied := child(&v, &view, {action=action, writable=1}, "A")
		testing.expect_value(t, denied, abi.DENIED)
	}
	source, target := move_pair(t, &v, &root, &dst, "A", "x")
	stat := fs.Header{action=.Stat}
	for grant in ([]^Session{&source, &target}) {
		_, denied := request(&v, grant, &stat, "")
		testing.expect_value(t, denied, abi.DENIED)
	}
	testing.expect_value(t, move(&v, &source, &doc), abi.DENIED)
	testing.expect_value(t, save(&v, &doc, "new", 1), 0)
	testing.expect_value(t, move(&v, &source, &target), fs.CONFLICT)
	source, target = move_pair(t, &v, &root, &dst, "A", "x")
	winner, _ := empty_document(&v, &dst, "x")
	before := v.root
	testing.expect_value(t, move(&v, &source, &target), fs.EXISTS)
	testing.expect(t, v.root == before && v.files[find(&v.files, dst.id, "x")].id == winner.id)
	source, target = move_pair(t, &v, &root, &dst, "A", "free")
	other, rename := move_pair(t, &v, &root, &root, "A", "renamed")
	testing.expect_value(t, move(&v, &other, &rename), 0)
	testing.expect_value(t, move(&v, &source, &target), fs.CONFLICT)
	replacement, _ := empty_document(&v, &root, "A")
	testing.expect_value(t, save(&v, &replacement, "other", 1), 0)
	testing.expect_value(t, move(&v, &source, &target), fs.CONFLICT)
	testing.expect(t, find(&v.files, dst.id, "free") < 0)
	source, target = move_pair(t, &v, &root, &dst, "dst", "sub")
	testing.expect_value(t, move(&v, &source, &target), fs.WRONG_TYPE)
}

@(test)
interrupted_move_preserves_exactly_one_name :: proc(t: ^testing.T) {
	v: Volume
	m := new(Medium)
	defer free(m)
	doc, sibling := fixture(t, &v, m)
	root := Session{kind=.Collection, write=true, id=1}
	dst, _ := child(&v, &root, {action=.Make, writable=1}, "dst")
	testing.expect_value(t, save(&v, &doc, "payload", 1), 0)
	testing.expect_value(t, save(&v, &sibling, "untouched", 1), 0)
	initial, before, disk := m.stable, v.files, v.device
	source, target := move_pair(t, &v, &root, &dst, "A", "x")
	m.step = 0
	testing.expect_value(t, move(&v, &source, &target), 0)
	testing.expect_value(t, m.step, PAGES+4) // bank, flush, both roots, flush
	after := v.files
	// A mount must recover exactly one of the two complete index images.
	for cut in 1..=PAGES+4 {
		for model in 0..<3 {
			m.stable, m.cache = initial, initial
			m.step, m.cut, m.tear, m.reorder = 0, cut, model == 1, model == 2
			testing.expect_value(t, mount(&v, disk), 0)
			source, target = move_pair(t, &v, &root, &dst, "A", "x")
			testing.expect_value(t, move(&v, &source, &target), fs.UNCERTAIN)
			testing.expect(t, v.offline)
			m.cache = m.stable
			testing.expect_value(t, mount(&v, disk), 0)
			testing.expect(t, v.files == before || v.files == after)
			testing.expect(t, verify(&v, &v.files[by_id(&v.files, doc.id)]) &&
			                  verify(&v, &v.files[by_id(&v.files, sibling.id)]))
		}
	}
}
