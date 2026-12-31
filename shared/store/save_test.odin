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

@(test)
selected_reconciliation_uses_only_the_live_grant_and_flushes :: proc(t: ^testing.T) {
	m := new(Medium)
	defer free(m)
	v: Volume
	doc, other := fixture(t,&v,m)
	receipt := fs.Header{action=.Begin_Save,revision=1,length=4}
	_,rc := request(&v,&doc,&receipt,"")
	testing.expect_value(t,rc,0)
	receipt.action = .Recover_Save
	testing.expect(t,check_selected_save(&v,&doc,&receipt) != 0)
	_,rc = request(&v,&doc,&fs.Header{action=.Write},"mine")
	testing.expect_value(t,rc,0)
	_,rc = request(&v,&doc,&fs.Header{action=.Commit},"")
	testing.expect_value(t,rc,0)
	doc.epoch = 2
	generation := v.root.generation
	for i in 0..<10 {
		copy := receipt
		grant := doc
		switch i {
		case 0: copy.volume += 1
		case 1: copy.id = other.id
		case 2: copy.token += 1
		case 3: copy.length += 1
		case 4: copy.offset += 1
		case 5: copy.revision += 1
		case 6: grant.write = false
		case 7: grant.epoch -= 1
		case 8: copy.durable = 0
		case 9: grant = other
		}
		testing.expect(t,check_selected_save(&v,&grant,&copy) != 0)
	}
	m.cut = m.step+1
	testing.expect_value(t,check_selected_save(&v,&doc,&receipt),fs.IO)
	testing.expect_value(t,check_selected_save(&v,&doc,&receipt),0)
	testing.expect(t,receipt.revision == 2 && receipt.durable == 1 && v.root.generation == generation)
}

@(test)
selected_receipt_ends_with_the_publishing_session :: proc(t: ^testing.T) {
	for checked in ([2]bool{false,true}) { check_receipt_lifetime(t,checked) }
}

check_receipt_lifetime :: proc(t: ^testing.T, checked: bool) {
	m := new(Medium)
	defer free(m)
	v: Volume
	fixture(t,&v,m)
	root := Session{kind=.Collection,id=fs.PROJECTS+1,write=true}
	doc,rc := empty_document(&v,&root,"tide")
	testing.expect_value(t,rc,0)
	release(&v,&doc)
	doc,rc = child(&v,&root,{action=.Open,writable=1},"tide")
	testing.expect_value(t,rc,0)
	doc.epoch = 1
	receipt := fs.Header{action=.Begin_Save,length=4,revision=1}
	_,rc = request(&v,&doc,&receipt,"")
	testing.expect_value(t,rc,0)
	_,rc = request(&v,&doc,&fs.Header{action=.Write},"mine")
	testing.expect_value(t,rc,0)
	ack := fs.Header{action=.Commit}
	_,rc = request(&v,&doc,&ack,"")
	testing.expect_value(t,rc,0)
	doc.epoch = ack.revision
	testing.expect(t,doc.epoch == 2 && receipt.token == ack.token && receipt.id == doc.id)
	receipt.action = .Recover_Save
	generation := v.root.generation

	// With no acknowledgement collected, a second selection sees the
	// same file revision. It cannot confirm the first writer's save.
	other,status := child(&v,&root,{action=.Open,writable=1},"tide")
	testing.expect_value(t,status,0)
	other.epoch = doc.epoch
	before := m.step
	query := receipt
	testing.expect_value(t,check_selected_save(&v,&other,&query),abi.DENIED)
	testing.expect(t,m.step == before && query == receipt)
	release(&v,&other)

	// Handles to the original binding still resolve to this same session.
	// Also cover release before the original ever gets to check.
	if checked {
		before = m.step
		query = receipt
		testing.expect_value(t,check_selected_save(&v,&doc,&query),0)
		testing.expect(t,query.revision == 2 && m.step == before+1)
	}
	release(&v,&doc)
	before = m.step
	query = receipt
	testing.expect_value(t,check_selected_save(&v,&doc,&query),abi.DENIED)
	doc,rc = child(&v,&root,{action=.Open,writable=1},"tide")
	testing.expect_value(t,rc,0)
	doc.epoch = v.files[by_id(&v.files,doc.id)].revision
	testing.expect(t,doc.id == receipt.id && doc.write && doc.epoch == 2)
	query = receipt
	testing.expect_value(t,check_selected_save(&v,&doc,&query),abi.DENIED)
	testing.expect(t,m.step == before && query == receipt && v.root.generation == generation)
}

@(test)
creation_check_requires_the_original_receipt_and_live_publication :: proc(t: ^testing.T) {
	m := new(Medium)
	defer free(m)
	v: Volume
	fixture(t,&v,m)
	root := Session{kind=.Collection,id=fs.PROJECTS+1,write=true}
	doc,rc := child(&v,&root,{action=.Prepare_Create,writable=1},"copy")
	testing.expect_value(t,rc,0)
	receipt := fs.Header{action=.Begin_Save,length=4}
	_,rc = request(&v,&doc,&receipt,"")
	testing.expect_value(t,rc,0)
	receipt.action = .Recover_Save
	testing.expect_value(t,check_created_save(&v,&doc,&receipt),abi.DENIED)
	_,rc = request(&v,&doc,&fs.Header{action=.Write},"copy")
	testing.expect_value(t,rc,0)
	ack := fs.Header{action=.Commit}
	_,rc = request(&v,&doc,&ack,"")
	testing.expect_value(t,rc,0)
	doc.epoch = ack.revision
	other,err := child(&v,&root,{action=.Open,writable=1},"copy")
	testing.expect_value(t,err,0)
	other.epoch = ack.revision
	before := m.step
	testing.expect_value(t,check_created_save(&v,&other,&receipt),abi.DENIED)
	for i in 0..<9 {
		bad := receipt
		switch i {
		case 0: bad.id += 1
		case 1: bad.offset += 1
		case 2: bad.volume += 1
		case 3: bad.revision += 1
		case 4: bad.length += 1
		case 5: bad.token += 1
		case 6: bad.directory = 1
		case 7: bad.action = .Begin_Save
		case 8: bad.durable = 0
		}
		testing.expect(t,check_created_save(&v,&doc,&bad) != 0)
	}
	testing.expect_value(t,m.step,before)
	q := receipt
	testing.expect_value(t,check_created_save(&v,&doc,&q),0)
	testing.expect(t,q.token == receipt.token && q.id == doc.id && q.revision == 1)
	testing.expect_value(t,save(&v,&other,"next",1),0)
	testing.expect_value(t,check_created_save(&v,&doc,&receipt),fs.CONFLICT)
}
