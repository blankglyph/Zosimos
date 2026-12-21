#+build !freestanding
package store

import "core:testing"
import "os:abi"
import fs "os:storage"

@(test)
save_receipts_bind_fresh_authority_and_exact_result :: proc(t: ^testing.T) {
	m := new(Medium)
	defer free(m)
	v: Volume
	doc, other := fixture(t, &v, m)
	root := Session{kind=.Collection, id=1, write=true}
	h := fs.Header{action=.Begin_Save, length=4, revision=1}
	key, rc := request(&v, &doc, &h, "")
	testing.expect(t, rc == 0 && key == "" && h.token & fs.SAVE_TOKEN != 0 && h.id == doc.id)
	forged := fs.Header{action=.Begin, revision=1, token=h.token}
	_, rc = request(&v, &other, &forged, "")
	testing.expect_value(t, rc, abi.INVALID)
	_, rc = request(&v, &doc, &fs.Header{action=.Write}, "mine")
	testing.expect_value(t, rc, 0)
	_, rc = request(&v, &doc, &fs.Header{action=.Commit}, "")
	testing.expect_value(t, rc, 0)
	device := v.device
	testing.expect_value(t, mount(&v, device), 0)
	h.action = .Recover_Save
	for invalid in ([]Session{{kind=.Collection, id=1}, {kind=.Collection, id=2, write=true}}) {
		s := invalid
		_, err := child(&v, &s, h, "")
		testing.expect(t, err != 0)
	}
	testing.expect_value(t, save(&v, &other, "mine", 1), 0)
	for field in 0..<4 {
		bad := h
		switch field {
		case 0: bad.volume += 1
		case 1: bad.id = other.id
		case 2: bad.token += 1
		case 3: bad.length += 1
		}
		_, err := child(&v, &root, bad, "")
		testing.expect(t, err != 0)
	}
	m.cut = m.step+1
	_, rc = child(&v, &root, h, "")
	testing.expect_value(t, rc, fs.IO)
	recovered, status := child(&v, &root, h, "")
	testing.expect(t, status == 0 && recovered.id == doc.id && recovered.write)
	testing.expect_value(t, save(&v, &recovered, "next", 2), 0)
	_, rc = child(&v, &root, h, "")
	testing.expect_value(t, rc, fs.CONFLICT)
}

@(test)
save_receipt_distinguishes_absence_from_removal :: proc(t: ^testing.T) {
	m := new(Medium)
	defer free(m)
	v: Volume
	fixture(t, &v, m)
	root := Session{kind=.Collection, id=1, write=true}
	doc, rc := child(&v, &root, {action=.Prepare_Create, writable=1}, "new")
	testing.expect_value(t, rc, 0)
	h := fs.Header{action=.Begin_Save}
	key, status := request(&v, &doc, &h, "")
	testing.expect(t, status == 0 && key == "new" && h.id == root.id && h.offset == root.id)
	h.action = .Recover_Save
	device := v.device
	testing.expect_value(t, mount(&v, device), 0)
	v.attempt = 1
	retry, result := child(&v, &root, h, key)
	testing.expect_value(t, result, 0)
	testing.expect(t, retry.kind == .Pending_Create && name(&retry.staged) == "new")
	second := fs.Header{action=.Begin_Save}
	_, rc = request(&v, &retry, &second, "")
	testing.expect(t, rc == 0 && second.token != h.token)
	_, rc = request(&v, &retry, &fs.Header{action=.Commit}, "")
	testing.expect_value(t, rc, 0)
	_, rc = child(&v, &root, h, key)
	testing.expect_value(t, rc, fs.CONFLICT)
	second.action = .Recover_Save
	created, confirmation := child(&v, &root, second, key)
	testing.expect(t, confirmation == 0 && created.kind == .Document && created.id == retry.id)
	manager := Session{kind=.Manager, id=1, write=true}
	_, rc = request(&v, &manager, &fs.Header{action=.Remove, id=retry.id, revision=1}, "")
	testing.expect_value(t, rc, 0)
	_, rc = child(&v, &root, second, key)
	testing.expect_value(t, rc, fs.CONFLICT)
}
