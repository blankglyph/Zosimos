#+build !freestanding
package store

import "core:testing"
import "os:abi"
import app "os:application"
import "os:protocol"
import fs "os:storage"

#assert(protocol.QUALIFIED_OUTPUT == 0x4000_0001)

@(test)
personal_builds_have_one_product_owner :: proc(t: ^testing.T) {
	v: Volume
	m := new(Medium)
	defer free(m)
	fixture(t, &v, m)
	install_fixture(t, &v, "old")
	first := install_fixture(t, &v, "current")
	install_fixture(t, &v, "peer-old", "other", 2)
	second := install_fixture(t, &v, "peer-current", "other", 2)
	initial, device := m.stable, v.device
	root := Session{kind=.Registry_Root}
	live := fs.Live_Builds{version=fs.VERSION, volume=device.id}
	for mask in ([]u32{protocol.OUTPUT_REQUEST, protocol.QUALIFIED_OUTPUT, protocol.WINDOW_REQUEST,
	                  protocol.WINDOW_READ, protocol.WINDOW_EDIT}) {
		for label in ([]string{"disjoint", "active-active", "active-rollback", "rollback-active", "rollback-rollback"}) {
			m.stable, m.cache = initial, initial
			testing.expect_value(t, mount(&v, device), 0)
			// Each reference still names an intact seal with its exact digest.
			// The labels give the roles in registration order.
			r := second
			r.build.requested = mask
			switch label {
			case "disjoint":
			case "active-active":     r.active, r.build.digest = first.active, first.build.digest
			case "active-rollback":   r.rollback, r.previous = first.active, first.build.digest
			case "rollback-active":   r.active, r.build.digest = first.rollback, first.previous
			case "rollback-rollback": r.rollback, r.previous = first.rollback, first.previous
			case: testing.fail(t)
			}
			checked: fs.Registration
			testing.expect(t, fs.decode_registration(fs.registration_bytes(&r), &checked) && checked == r &&
			               seal_matches(&v, r.active, r.build.digest) && seal_matches(&v, r.rollback, r.previous), label)
			compatibility_record(t, &v, r, "supported")
			snapshot, step := m.stable, m.step
			m.cache = snapshot
			testing.expect_value(t, mount(&v, device), 0)
			_, rc := prepare_registry(&v, &root, {action=.Inventory}, "")
			if label == "disjoint" {
				testing.expect(t, rc == 0 && !v.registry_bad && !v.read_only &&
				               v.registrations[0] == first && v.registrations[1] == r)
			} else {
				testing.expect(t, v.registry_bad && v.read_only && rc == fs.CORRUPT, label)
				h := fs.Header{action=.Prune}
				testing.expect(t, prune(&v, &h, &live) == fs.CORRUPT && h.length == 0, label)
			}
			testing.expect(t, m.step == step && m.stable == snapshot && m.cache == snapshot, label)
		}
	}

	// While a third product waits to publish, the first product claims
	// the staged seal, then updates again. Its rollback still owns it.
	m.stable, m.cache = initial, initial
	testing.expect_value(t, mount(&v, device), 0)
	s: Session
	proposal := candidate("late", "third", 3)
	testing.expect_value(t, prepare_install(&v, &s, proposal), 0)
	testing.expect_value(t, ready(&v, &s, "late"), 0)
	install_fixture(t, &v, "late")
	restored := install_fixture(t, &v, "current")
	testing.expect(t, restored.active == first.active && restored.rollback == s.id)
	step := m.step
	testing.expect_value(t, commit_install(&v, &s), fs.EXISTS)
	testing.expect_value(t, prepare_install(&v, &s, proposal), fs.EXISTS)
	testing.expect(t, m.step == step && v.leases == {} && v.pinned == {})
}

@(test)
qualified_request_is_exact :: proc(t: ^testing.T) {
	v: Volume
	m := new(Medium)
	defer free(m)
	fixture(t, &v, m)
	c := candidate("active")
	h := app.Header{native_abi=c.native_abi, app_id=c.app_id, command=c.command,
	                length=c.length, executable_size=1}
	copy(h.magic[:], transmute([]u8)string(app.MAGIC))
	before := m.step
	for mask in ([]u32{0x4000_0000, 0x4000_0003, 0xc000_0001, 0x4000_0001, 1}) {
		c.requested, h.requested = mask, mask
		allowed := mask == 1 || mask == 0x4000_0001 && protocol.QUALIFIED_WRITER
		testing.expect_value(t, app.check_manifest(&h, size_of(h)+1) == "", allowed)
		s: Session
		testing.expect_value(t, prepare_install(&v, &s, c), 0 if allowed else abi.INVALID)
		release(&v, &s)
	}
	testing.expect(t, m.step == before && v.registrations == {})
}

@(test)
approve_the_first_window_and_its_exact_action :: proc(t: ^testing.T) {
	when protocol.WINDOW_WRITER {
		v: Volume
		m := new(Medium)
		defer free(m)
		fixture(t,&v,m)
		build := candidate("window")
		build.requested = protocol.WINDOW_EDIT
		before := m.step
		for i in 0..<4 {
			s := Session{kind=.Install}
			h := fs.Header{version=fs.VERSION,action=.Plan}
			raw, rc := request(&v,&s,&h,fs.candidate_bytes(&build))
			testing.expect(t,rc == 0 && raw == "" && s.kind == .Install && fs.valid_plan(h))
			if i == 0 {
				testing.expect(t,ready(&v,&s,"window") != 0)
				release(&v,&s)
				continue
			}
			h.action = .Approve
			offer := build
			if i == 1 { offer.requested = protocol.WINDOW_READ }
			if i == 2 { h.token += 1 }
			_,rc = request(&v,&s,&h,fs.candidate_bytes(&offer))
			testing.expect(t,m.step == before && v.leases == {} && v.pinned == {})
			if i < 3 {
				testing.expect(t, rc == abi.DENIED && s.kind == .Metadata)
				release(&v,&s)
				continue
			}
			testing.expect(t,rc == 0 && s.kind == .Stage)
			testing.expect_value(t, ready(&v,&s,"window"), 0)
			testing.expect_value(t, commit_install(&v,&s), 0)
			testing.expect(t,v.registrations[0].build == build)
		}
	}
}

@(test)
qualified_registration_and_maintenance :: proc(t: ^testing.T) {
	for mask in ([]u32{protocol.QUALIFIED_OUTPUT, protocol.WINDOW_REQUEST, protocol.WINDOW_READ, protocol.WINDOW_EDIT}) {
		check_registration_maintenance(t, mask)
	}
}

check_registration_maintenance :: proc(t: ^testing.T, mask: u32) {
	supported := protocol.executable_request(mask)
	v: Volume
	m := new(Medium)
	defer free(m)
	a, _ := fixture(t, &v, m)
	testing.expect_value(t, save(&v, &a, "draft", 1), 0)
	peer := install_fixture(t, &v, "peer", "other", 2)
	expired := install_fixture(t, &v, "expired")
	old := install_fixture(t, &v, "old")
	// Publish the same inert fixture in both modes, even in the reader
	// that cannot create this registration through the install service.
	r := install_fixture(t, &v, "active")
	r.build.requested = mask
	device, initial := v.device, m.stable
	loader := Session{kind=.Load_Root}
	root := Session{kind=.Registry_Root}
	s: Session
	for label in ([]string{"identity", "rollback", "checksum", "feature", "ambiguous", "supported"}) {
		m.stable, m.cache = initial, initial
		testing.expect_value(t, mount(&v, device), 0)
		record, change := r, label
		if label == "ambiguous" {
			record.build.command, record.build.length = peer.build.command, peer.build.length
			change = "supported"
		}
		compatibility_record(t, &v, record, change)
		before, snapshot := m.step, m.stable
		m.cache = snapshot
		testing.expect_value(t, mount(&v, device), 0)
		doc := compatibility_read(t, &v, "A", "draft", 2)
		inventory, status := prepare_registry(&v, &root, {action=.Inventory}, "")
		if label != "supported" {
			testing.expect(t, v.registry_bad && v.read_only && status == fs.CORRUPT, label)
			_, rc := select_command(&v, &loader, {action=.Select_Command}, "other")
			testing.expect_value(t, rc, fs.CORRUPT)
			testing.expect_value(t, save(&v, &doc, "edit", 2), abi.DENIED)
			testing.expect_value(t, prepare_install(&v, &s, candidate("replacement"), true), fs.CORRUPT)
			testing.expect(t, m.step == before && m.cache == snapshot && m.stable == snapshot)
			continue
		}
		testing.expect(t, status == 0 && !v.registry_bad && !v.read_only &&
		               v.newer_app == !supported)
		h := fs.Header{action=.Lookup, volume=device.id}
		raw, rc := request(&v, &inventory, &h, string(r.build.app_id[:]))
		testing.expect(t, rc == 0 && raw == fs.registration_bytes(&r))
		for item in ([2]fs.Registration{peer, r}) {
			reg := item
			key := string(reg.build.command[:reg.build.length])
			selected_doc, result := select_command(&v, &loader, {action=.Select_Command}, key)
			if reg.id == r.id && !supported {
				reason := fs.RECORDED_WINDOW if protocol.window_request(mask) else fs.NEWER_APP
				testing.expect(t, result == reason && selected_doc == {} && v.leases == {})
				continue
			}
			testing.expect(t, result == 0 && !selected_doc.write && selected_doc.id == reg.active)
			h = {action=.Selected}
			raw, rc = request(&v, &selected_doc, &h, "")
			testing.expect(t, rc == 0 && raw == fs.registration_bytes(&reg))
			release(&v, &selected_doc)
		}
		reserved := fs.EXISTS if supported else fs.NEWER_APP
		testing.expect_value(t, prepare_install(&v, &s, candidate("third", "greet", 3)), reserved)
		if !supported {
			testing.expect_value(t, prepare_install(&v, &s, candidate("replacement"), true), fs.NEWER_APP)
			uninstaller := Session{kind=.Uninstall_Root}
			_, rc = prepare_registry(&v, &uninstaller, {action=.Prepare_Uninstall}, "")
			testing.expect_value(t, rc, fs.NEWER_APP)
			_, rc = prepare_registry(&v, &root, {action=.Prune_Access}, "")
			testing.expect_value(t, rc, fs.NEWER_APP)
			h = {action=.Prune}
			live := fs.Live_Builds{version=fs.VERSION, volume=device.id}
			testing.expect_value(t, prune(&v, &h, &live), fs.NEWER_APP)
			testing.expect(t, m.step == before && m.cache == snapshot && m.stable == snapshot)
		} else {
			collect(t, &v, 1)
		}
		testing.expect_value(t, save(&v, &doc, "edit", 2), 0)
	}
	m.cache = m.stable
	testing.expect_value(t, mount(&v, device), 0)
	compatibility_read(t, &v, "A", "edit", 3)
	testing.expect(t, v.registrations[0] == peer && v.registrations[1] == r &&
	               r.installation == old.installation && r.rollback == old.active &&
	               r.previous == old.build.digest && seal_matches(&v, r.rollback, r.previous) &&
	               seal_matches(&v, r.active, r.build.digest))
	testing.expect_value(t, by_id(&v.files, expired.active) < 0, supported)
	if supported {
		restored := install_fixture(t, &v, "old")
		testing.expect(t, restored.installation == r.installation && restored.active == old.active &&
		               restored.rollback == r.active && restored.previous == r.build.digest)
		live := fs.Live_Builds{version=fs.VERSION, volume=device.id, seals={0=r.active}, digests={0=r.build.digest}}
		u, remove := removal(t, &v, restored)
		_, rc := request(&v, &u, &remove, "", &live)
		testing.expect(t, rc == 0 && remove.length == 1 && by_id(&v.files, old.active) < 0 &&
		               seal_matches(&v, r.active, r.build.digest) && v.registrations[0] == peer)
		collect(t, &v, 1)
	}
}

when protocol.QUALIFIED_WRITER {
	@(test)
	interrupted_qualified_upgrade :: proc(t: ^testing.T) {
		v: Volume
		m := new(Medium)
		defer free(m)
		a, _ := fixture(t, &v, m)
		testing.expect_value(t, save(&v, &a, "sibling", 1), 0)
		old := install_fixture(t, &v, "old")
		build := candidate("qualified")
		build.requested = protocol.QUALIFIED_OUTPUT
		s: Session
		testing.expect_value(t, prepare_install(&v, &s, build, true), 0)
		testing.expect_value(t, ready(&v, &s, "qualified"), 0)
		initial, device, id := m.stable, v.device, s.id
		// Interrupt the record, bank flush or root publication. The last
		// barrier can fail after both roots reached stable storage.
		for cut in ([]int{1, 22, 23, 25, 26}) {
			m.stable, m.cache = initial, initial
			m.cut, m.step, m.reorder = cut, 0, cut == 25
			testing.expect_value(t, mount(&v, device), 0)
			testing.expect_value(t, prepare_install(&v, &s, build, true), 0)
			testing.expect_value(t, ready(&v, &s, "qualified"), 0)
			token := s.plan.token
			rc := commit_install(&v, &s)
			testing.expect_value(t, rc, fs.IO if cut == 1 else (0 if cut == 26 else fs.UNCERTAIN))
			testing.expect(t, v.leases == {} && v.pinned == {})
			m.cache = m.stable
			testing.expect_value(t, mount(&v, device), 0)
			got := v.registrations[0]
			testing.expect(t, !v.registry_bad && !v.read_only && seal_matches(&v, old.active, old.build.digest))
			if cut < 25 { testing.expect(t, got == old) }
			else {
				testing.expect(t, got.installation == old.installation && got.id == old.id &&
				               got.revision == old.revision+1 && got.token == token && got.build == build &&
				               got.rollback == old.active && got.previous == old.build.digest &&
				               got.active == id && seal_matches(&v, id, build.digest))
			}
			compatibility_read(t, &v, "A", "sibling", 2)
		}
	}
}
