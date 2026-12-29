#+build !freestanding
package store

import "core:testing"
import "os:abi"
import fs "os:storage"

install_fixture :: proc(t: ^testing.T, v: ^Volume, data: string, command := "greet", id: u8 = 1) -> fs.Registration {
	s: Session
	c := candidate(data, command, id)
	testing.expect_value(t, prepare_install(v, &s, c, true), 0)
	testing.expect_value(t, ready(v, &s, data), 0)
	testing.expect_value(t, commit_install(v, &s), 0)
	return v.registrations[lookup(v, c.app_id)]
}

removal :: proc(t: ^testing.T, v: ^Volume, r: fs.Registration, by_number := false) -> (Session, fs.Header) {
	root := Session{kind=.Uninstall_Root}
	s, status := prepare_registry(v, &root, {action=.Prepare_Uninstall}, "")
	testing.expect_value(t, status, 0)
	h := fs.Header{action=.Plan}
	name := r.build.command
	key := string(name[:r.build.length])
	if by_number { h.id, key = r.id, "" }
	data, rc := request(v, &s, &h, key)
	read: fs.Registration
	testing.expect(t, rc == 0 && fs.decode_registration(data, &read) && read == r)
	testing.expect(t, h.volume == r.volume && h.id == r.id && h.revision == r.revision && h.token != 0)
	h.action = .Uninstall
	return s, h
}

@(test)
uninstall_is_scoped_one_shot_and_bound_to_one_revision :: proc(t: ^testing.T) {
	v: Volume
	m := new(Medium)
	defer free(m)
	fixture(t, &v, m)
	live := fs.Live_Builds{version=fs.VERSION, volume=v.device.id}
	a := install_fixture(t, &v, "a")
	for kind in ([]Kind{.Install_Root, .Registry_Root, .Load_Root, .Stage_Root, .Collection}) {
		root := Session{kind=kind}
		_, rc := prepare_registry(&v, &root, {action=.Prepare_Uninstall}, "")
		testing.expect_value(t, rc, abi.DENIED)
	}
	gen := v.root.generation
	for i in 0..<8 {
		s, h := removal(t, &v, a)
		data := ""
		snapshot := &live
		switch i {
		case 0: h.token += 1
		case 1: h.revision += 1
		case 2: h.id += 1
		case 3: h.volume += 1
		case 4: data = "greet"
		case 5: snapshot = nil
		case 6: live.volume += 1
		case 7: live.volume = v.device.id; live.seals[1] = a.id
		}
		_, rc := request(&v, &s, &h, data, snapshot)
		testing.expect(t, rc < 0 && s.kind == .Metadata && v.root.generation == gen)
	}
	live.seals = {}
	stale, expected := removal(t, &v, a)
	b := install_fixture(t, &v, "b")
	_, rc := request(&v, &stale, &expected, "", &live)
	testing.expect_value(t, rc, fs.CONFLICT)
	stale, expected = removal(t, &v, b)
	s, h := removal(t, &v, b, true)
	testing.expect(t, h.token != expected.token)
	for &pin in v.pinned { pin = true } // no free pages
	_, rc = request(&v, &s, &h, "", &live)
	testing.expect(t, rc == 0 && h.length == 2 && lookup(&v, b.build.app_id) < 0 && v.root.next > h.token)
	v.pinned = {}
	h.length = 0
	_, rc = request(&v, &s, &h, "", &live)
	testing.expect(t, rc != 0)
	again := install_fixture(t, &v, "b")
	testing.expect(t, again.id != b.id && again.installation != b.installation && again.revision == 1)
	_, rc = request(&v, &stale, &expected, "", &live)
	testing.expect_value(t, rc, fs.CONFLICT)
	testing.expect(t, v.registrations[0] == again)
	// Repeat with the same command, digest and revision on both sides.
	stale, expected = removal(t, &v, again)
	s, h = removal(t, &v, again)
	_, rc = request(&v, &s, &h, "", &live)
	testing.expect_value(t, rc, 0)
	last := install_fixture(t, &v, "b")
	testing.expect(t, last.build == again.build && last.id != again.id && last.revision == again.revision)
	_, rc = request(&v, &stale, &expected, "", &live)
	testing.expect(t, rc == fs.CONFLICT && v.registrations[0] == last)
}

@(test)
uninstall_preserves_live_builds_and_unrelated_stages :: proc(t: ^testing.T) {
	v: Volume
	m := new(Medium)
	defer free(m)
	fixture(t, &v, m)
	first := install_fixture(t, &v, "first")
	second := install_fixture(t, &v, "second")
	other := install_fixture(t, &v, "another app", "other", 2)
	stage: Session
	testing.expect_value(t, stage_data(&v, &stage, transmute([]u8)string("loose")), 0)
	testing.expect_value(t, seal_all(&v, &stage), 0)
	loose := stage.id
	release(&v, &stage)
	root := Session{kind=.Load_Root}
	doc, status := select_command(&v, &root, {action=.Select_Command}, "greet")
	testing.expect_value(t, status, 0)
	updating: Session
	testing.expect_value(t, prepare_install(&v, &updating, candidate("new"), true), 0)
	testing.expect_value(t, ready(&v, &updating, "new"), 0)
	s, h := removal(t, &v, second)
	live := fs.Live_Builds{version=fs.VERSION, volume=v.device.id, seals={0=first.active}, digests={0=first.build.digest}}
	_, rc := request(&v, &s, &h, "", &live)
	testing.expect(t, rc == 0 && h.length == 0 && v.registrations[1] == other)
	for id in ([]u64{first.active, second.active, other.active, loose}) {
		testing.expect(t, by_id(&v.files, id) >= 0)
	}
	testing.expect_value(t, commit_install(&v, &updating), fs.CONFLICT)
	_, status = select_command(&v, &root, {action=.Select_Command}, "greet")
	testing.expect_value(t, status, abi.NOT_FOUND)
	h = {action=.Selected}
	_, rc = request(&v, &doc, &h, "")
	testing.expect_value(t, rc, fs.CONFLICT)
	release(&v, &doc)
	collect(t, &v, 4)
	testing.expect(t, v.registrations[1] == other && by_id(&v.files, other.active) >= 0)
}

@(test)
interrupted_uninstall_recovers_registration_and_builds_together :: proc(t: ^testing.T) {
	v: Volume
	m := new(Medium)
	defer free(m)
	doc, _ := fixture(t, &v, m)
	testing.expect_value(t, save(&v, &doc, "keep me", 1), 0)
	entry := v.files[by_id(&v.files, doc.id)]
	install_fixture(t, &v, "earlier")
	app := install_fixture(t, &v, "active")
	other := install_fixture(t, &v, "other", "other", 2)
	initial, d := m.stable, v.device
	live := fs.Live_Builds{version=fs.VERSION, volume=d.id}
	for cut in 1..=25 {
		for fault in 0..<3 {
			m.stable, m.cache = initial, initial
			m.step, m.cut, m.tear, m.reorder = 0, cut, fault == 1, fault == 2
			testing.expect_value(t, mount(&v, d), 0)
			s, h := removal(t, &v, app)
			_, rc := request(&v, &s, &h, "", &live)
			testing.expect(t, (rc == 0) == (cut == 25) && (rc == fs.UNCERTAIN) == v.offline)
			m.cache = m.stable
			testing.expect_value(t, mount(&v, d), 0)
			gone := rc == 0 || cut >= 23 && m.reorder
			testing.expect(t, !v.registry_bad && (lookup(&v, app.build.app_id) < 0) == gone)
			for id in ([]u64{app.id, app.active, app.rollback}) {
				testing.expect(t, (by_id(&v.files, id) < 0) == gone)
			}
			if !gone { testing.expect(t, v.registrations[0] == app) }
			testing.expect(t, v.registrations[lookup(&v, other.build.app_id)] == other)
			testing.expect(t, v.files[by_id(&v.files, doc.id)] == entry && verify(&v, &entry))
		}
	}
}
