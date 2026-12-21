#+build !freestanding
package store

import "core:testing"
import "os:abi"
import fs "os:storage"

candidate :: proc(data: string, command := "greet", id: u8 = 1) -> fs.Candidate {
	c := fs.Candidate{app_id={0=id}, digest=stage_digest(transmute([]u8)data), native_abi=abi.VERSION, requested=1}
	c.length = u8(copy(c.command[:], transmute([]u8)command))
	return c
}

prepare_install :: proc(v: ^Volume, s: ^Session, c: fs.Candidate, replace := false) -> int {
	root := Session{kind=.Install_Root}
	rc: int
	s^, rc = prepare_registry(v, &root, {action=.Prepare_Install}, "")
	if rc != 0 { return rc }
	h := fs.Header{action=.Plan}
	payload := c
	old, status := request(v, s, &h, fs.candidate_bytes(&payload))
	if status != 0 || old == "" { return status }
	if !replace { return fs.CONFLICT }
	h.action = .Approve
	_, rc = request(v, s, &h, fs.candidate_bytes(&payload))
	return rc
}

ready :: proc(v: ^Volume, s: ^Session, data: string) -> int {
	h := fs.Header{action=.Begin, length=u64(len(data))}
	key := stage_digest(transmute([]u8)data)
	_, rc := request(v, s, &h, string(key[:]))
	if rc != 0 { return rc }
	if h.id == 0 {
		h = {action=.Write}
		_, rc = request(v, s, &h, data)
		if rc != 0 { return rc }
	}
	return seal_all(v, s)
}

commit_install :: proc(v: ^Volume, s: ^Session) -> int {
	h := fs.Header{action=.Register, token=s.plan.token}
	r: fs.Registration
	out, rc := request(v, s, &h, "")
	if rc == 0 && (!fs.decode_registration(out, &r) || r.token != h.token) { return abi.INVALID }
	return rc
}

collect :: proc(t: ^testing.T, v: ^Volume, expected: u64) {
	root := Session{kind=.Registry_Root}
	s, status := prepare_registry(v, &root, {action=.Prune_Access}, "")
	testing.expect_value(t, status, 0)
	h := fs.Header{action=.Prune}
	live := fs.Live_Builds{version=fs.VERSION, volume=v.device.id}
	_, rc := request(v, &s, &h, "", &live)
	testing.expect_value(t, rc, 0)
	testing.expect_value(t, h.length, expected)
}

@(test)
registration_authority_and_capacity :: proc(t: ^testing.T) {
	v: Volume
	m := new(Medium)
	defer free(m)
	fixture(t, &v, m)
	s := Session{kind=.Stage_Root}
	_, rc := prepare_registry(&v, &s, {action=.Prepare_Install}, "")
	testing.expect_value(t, rc, abi.DENIED)
	c := candidate("a")
	s = {kind=.Stage}
	h := fs.Header{action=.Plan}
	_, rc = request(&v, &s, &h, fs.candidate_bytes(&c))
	testing.expect_value(t, rc, abi.DENIED)
	testing.expect_value(t, prepare_install(&v, &s, candidate("a", "install")), abi.DENIED)
	c.command[40] = 1
	testing.expect_value(t, prepare_install(&v, &s, c), abi.INVALID)
	testing.expect_value(t, prepare_install(&v, &s, candidate("a")), 0)
	testing.expect_value(t, commit_install(&v, &s), abi.DENIED)
	testing.expect_value(t, ready(&v, &s, "b"), abi.DENIED)
	// The payload alone fits. Refuse before writing it.
	for &pin in v.pinned[DATA+1:] { pin = true }
	step := m.step
	testing.expect_value(t, ready(&v, &s, "a"), abi.NO_SPACE)
	testing.expect(t, m.step == step && !v.pinned[DATA])
	v.pinned = {}
	testing.expect_value(t, ready(&v, &s, "a"), 0)
	collect(t, &v, 0)
	release(&v, &s)
	testing.expect(t, v.pinned == {} && v.leases == {})
	collect(t, &v, 1)
	testing.expect_value(t, prepare_install(&v, &s, candidate("a")), 0)
	testing.expect_value(t, ready(&v, &s, "a"), 0)
	testing.expect_value(t, commit_install(&v, &s), 0)
	gen := v.root.generation
	for &pin in v.pinned { pin = true }
	testing.expect_value(t, prepare_install(&v, &s, candidate("a")), 0)
	testing.expect_value(t, ready(&v, &s, "a"), 0)
	testing.expect_value(t, commit_install(&v, &s), 0)
	testing.expect(t, gen == v.root.generation && v.leases == {})
}

@(test)
registration_serializes_updates_and_pins_live_builds :: proc(t: ^testing.T) {
	v: Volume
	m := new(Medium)
	defer free(m)
	fixture(t, &v, m)
	s, rival, reader: Session
	testing.expect_value(t, prepare_install(&v, &s, candidate("a")), 0)
	testing.expect_value(t, prepare_install(&v, &rival, candidate("b", "greet", 2)), 0)
	testing.expect_value(t, ready(&v, &s, "a"), 0)
	testing.expect_value(t, ready(&v, &rival, "b"), 0)
	testing.expect_value(t, commit_install(&v, &s), 0)
	testing.expect_value(t, commit_install(&v, &rival), fs.EXISTS)
	first := v.registrations[0]
	testing.expect_value(t, prepare_install(&v, &rival, candidate("b", "greet", 2), true), fs.EXISTS)
	testing.expect_value(t, prepare_install(&v, &rival, candidate("b")), fs.CONFLICT)
	testing.expect_value(t, prepare_install(&v, &rival, candidate("b"), true), 0)
	testing.expect_value(t, prepare_install(&v, &s, candidate("c", "new"), true), 0)
	testing.expect_value(t, ready(&v, &rival, "b"), 0)
	testing.expect_value(t, ready(&v, &s, "c"), 0)
	testing.expect_value(t, commit_install(&v, &s), 0)
	testing.expect_value(t, commit_install(&v, &rival), fs.CONFLICT)
	second := v.registrations[0]
	testing.expect(t, first.installation == second.installation && first.id == second.id &&
	              first.active == second.rollback && first.build.digest == second.previous &&
	              second.revision == 2 && second.token != first.token)
	collect(t, &v, 1)
	// A duplicate check pins the first build even before its readback.
	testing.expect_value(t, stage_data(&v, &reader, transmute([]u8)string("a")), 0)
	testing.expect_value(t, prepare_install(&v, &s, candidate("d"), true), 0)
	testing.expect_value(t, ready(&v, &s, "d"), 0)
	testing.expect_value(t, commit_install(&v, &s), 0)
	collect(t, &v, 0)
	testing.expect_value(t, seal_all(&v, &reader), 0)
	collect(t, &v, 0)
	release(&v, &reader)
	collect(t, &v, 1)
	d := v.device
	testing.expect_value(t, mount(&v, d), 0)
	last := v.registrations[0]
	testing.expect(t, !v.registry_bad && last.revision == 3 && last.rollback == second.active &&
	               by_id(&v.files, first.active) == -1 && last.installation == first.installation)
	collect(t, &v, 0)
}

@(test)
registry_damage_blocks_cleanup :: proc(t: ^testing.T) {
	v: Volume
	m := new(Medium)
	defer free(m)
	fixture(t, &v, m)
	s: Session
	testing.expect_value(t, prepare_install(&v, &s, candidate("a")), 0)
	testing.expect_value(t, ready(&v, &s, "a"), 0)
	testing.expect_value(t, commit_install(&v, &s), 0)
	r, d := v.registrations[0], v.device
	f := &v.files[by_id(&v.files, r.id)]
	m.cache[f.first][16] += 1
	testing.expect_value(t, mount(&v, d), 0)
	testing.expect(t, v.read_only && v.registry_bad && by_id(&v.files, r.active) >= 0)
	root := Session{kind=.Registry_Root}
	_, rc := prepare_registry(&v, &root, {action=.Prune_Access}, "")
	testing.expect_value(t, rc, fs.CORRUPT)
	// Even a correctly checksummed record cannot point to a missing seal.
	m.cache = m.stable
	testing.expect_value(t, mount(&v, d), 0)
	v.work = v.files
	v.work[by_id(&v.files, r.active)] = {}
	testing.expect_value(t, publish(&v, v.root.next), 0)
	testing.expect_value(t, mount(&v, d), 0)
	testing.expect(t, v.read_only && v.registry_bad)
}

@(test)
interrupted_registration_keeps_one_complete_revision :: proc(t: ^testing.T) {
	v: Volume
	m := new(Medium)
	defer free(m)
	for replace in ([]bool{false, true}) {
		m^ = {}
		a, _ := fixture(t, &v, m)
		testing.expect_value(t, save(&v, &a, "sibling", 1), 0)
		s: Session
		if replace {
			testing.expect_value(t, prepare_install(&v, &s, candidate("old")), 0)
			testing.expect_value(t, ready(&v, &s, "old"), 0)
			testing.expect_value(t, commit_install(&v, &s), 0)
		}
		old := v.registrations[0]
		testing.expect_value(t, stage_data(&v, &s, transmute([]u8)string("new")), 0)
		testing.expect_value(t, seal_all(&v, &s), 0)
		initial, d, id := m.stable, v.device, s.id
		build := candidate("new", "renamed")
		// One record page, twenty bank pages, flush, both roots, flush and a clean case.
		for cut in 1..=26 {
			for fault in 0..<3 {
				m.stable, m.cache = initial, initial
				m.step, m.cut, m.tear, m.reorder = 0, cut, fault == 1, fault == 2
				testing.expect_value(t, mount(&v, d), 0)
				testing.expect_value(t, prepare_install(&v, &s, build, replace), 0)
				testing.expect_value(t, ready(&v, &s, "new"), 0)
				token := s.plan.token
				rc := commit_install(&v, &s)
				testing.expect(t, (rc == 0) == (cut == 26) && v.pinned == {} && v.leases == {})
				testing.expect(t, (rc == fs.UNCERTAIN) == v.offline)
				m.cache = m.stable
				testing.expect_value(t, mount(&v, d), 0)
				got := v.registrations[0]
				testing.expect(t, !v.registry_bad && verify(&v, &v.files[by_id(&v.files, a.id)]))
				if rc == 0 || cut >= 24 && m.reorder {
					testing.expect(t, got.build == build && got.revision == old.revision+1 &&
					              got.active == id && got.rollback == old.active && got.token == token &&
					              (!replace || got.installation == old.installation))
				} else { testing.expect(t, got == old) }
			}
		}
	}
}

@(test)
recovery_distinguishes_pending_attempts :: proc(t: ^testing.T) {
	v: Volume
	m := new(Medium)
	defer free(m)
	fixture(t, &v, m)
	d := v.device
	s: Session
	build := candidate("payload")
	tokens: [fs.PROVIDER_ATTEMPTS]u64
	for &token, i in tokens {
		testing.expect_value(t, mount(&v, d), 0)
		v.attempt = u8(i)
		testing.expect_value(t, prepare_install(&v, &s, build), 0)
		token = s.plan.token
		for prior in tokens[:i] { testing.expect(t, prior != token) }
		if i < len(tokens)-1 { release(&v, &s) }
	}
	testing.expect_value(t, ready(&v, &s, "payload"), 0)
	h := fs.Header{action=.Register, token=tokens[0]}
	_, rc := request(&v, &s, &h, "")
	testing.expect_value(t, rc, abi.DENIED)
	testing.expect_value(t, commit_install(&v, &s), 0)
	testing.expect_value(t, mount(&v, d), 0)
	root := Session{kind=.Registry_Root}
	reader, status := prepare_registry(&v, &root, {action=.Inventory}, "")
	testing.expect_value(t, status, 0)
	h = {action=.Lookup, volume=d.id+1}
	_, rc = request(&v, &reader, &h, string(build.app_id[:]))
	testing.expect_value(t, rc, fs.OFFLINE)
	h.volume = d.id
	raw, found := request(&v, &reader, &h, string(build.app_id[:]))
	r: fs.Registration
	testing.expect(t, found == 0 && fs.decode_registration(raw, &r) && r.token == tokens[len(tokens)-1])
	testing.expect_value(t, prepare_install(&v, &s, candidate("change"), true), 0)
	testing.expect(t, s.plan.token > r.token)
}

@(test)
interrupted_cleanup_keeps_all_registrations :: proc(t: ^testing.T) {
	v: Volume
	m := new(Medium)
	defer free(m)
	fixture(t, &v, m)
	s: Session
	for data, i in ([]string{"first", "second", "third", "fourth", "fifth"}) {
		c := candidate(data)
		if i == 4 { c = candidate(data, "other", 2) }
		testing.expect_value(t, prepare_install(&v, &s, c, true), 0)
		testing.expect_value(t, ready(&v, &s, data), 0)
		testing.expect_value(t, commit_install(&v, &s), 0)
	}
	initial, d := m.stable, v.device
	a, b := v.registrations[0], v.registrations[1]
	testing.expect(t, a.installation != b.installation)
	for cut in 1..=25 {
		for fault in 0..<3 {
			m.stable, m.cache = initial, initial
			m.step, m.cut, m.tear, m.reorder = 0, cut, fault == 1, fault == 2
			testing.expect_value(t, mount(&v, d), 0)
			s = {kind=.Pruner}
			h := fs.Header{action=.Prune}
			live := fs.Live_Builds{version=fs.VERSION, volume=v.device.id}
			_, rc := request(&v, &s, &h, "", &live)
			testing.expect(t, (rc == 0) == (cut == 25) && h.length == 2)
			m.cache = m.stable
			testing.expect_value(t, mount(&v, d), 0)
			testing.expect(t, !v.registry_bad && v.registrations[0] == a && v.registrations[1] == b)
			n := 0
			for &f in v.files {
				if sealed_entry(&f) { n += 1; testing.expect(t, verify(&v, &f)) }
			}
			testing.expect_value(t, n, 3 if rc == 0 || cut >= 23 && m.reorder else 5)
		}
	}
}

@(test)
review_before_staging :: proc(t: ^testing.T) {
	v: Volume
	m := new(Medium)
	defer free(m)
	fixture(t, &v, m)
	old := install_fixture(t, &v, "one")
	c := candidate("two", "hello")
	s := Session{kind=.Install}
	h := fs.Header{action=.Plan, writable=1}
	_, rc := request(&v, &s, &h, fs.candidate_bytes(&c))
	testing.expect_value(t, rc, abi.INVALID)
	before := m.step
	for fault in 0..<9 {
		s = {kind=.Install}
		h = {action=.Plan, version=fs.VERSION}
		out, status := request(&v, &s, &h, fs.candidate_bytes(&c))
		testing.expect(t, status == 0 && fs.valid_plan(h) && out == fs.registration_bytes(&old))
		testing.expect(t, s.kind == .Install && v.pinned == {} && v.leases == {})
		testing.expect_value(t, ready(&v, &s, "two"), abi.DENIED)
		h.action = .Approve
		attempt, payload := h, c
		switch fault {
		case 0: attempt.volume += 1
		case 1: attempt.id += 1
		case 2: attempt.revision += 1
		case 3: attempt.token += 1
		case 4: attempt.offset += 1
		case 5: payload.digest[0] ~= 1
		case 6: payload.command[0] ~= 1
		case 7: payload.app_id[0] ~= 1
		case 8: payload.requested += 1
		}
		_, rc = request(&v, &s, &attempt, fs.candidate_bytes(&payload))
		testing.expect(t, rc == abi.DENIED && s.kind == .Metadata)
		_, rc = request(&v, &s, &h, fs.candidate_bytes(&c))
		testing.expect(t, rc < 0 && m.step == before && v.registrations[0] == old)
	}
}

@(test)
review_cannot_replace_a_newer_installation :: proc(t: ^testing.T) {
	for reinstall in 0..<2 {
		v: Volume
		m := new(Medium)
		defer free(m)
		fixture(t, &v, m)
		old := install_fixture(t, &v, "one")
		s := Session{kind=.Install}
		h := fs.Header{action=.Plan}
		c := candidate("two")
		out, rc := request(&v, &s, &h, fs.candidate_bytes(&c))
		testing.expect(t, rc == 0 && out == fs.registration_bytes(&old))
		if reinstall == 1 {
			u, remove := removal(t, &v, old)
			live := fs.Live_Builds{version=fs.VERSION, volume=v.device.id}
			_, rc = request(&v, &u, &remove, "", &live)
			testing.expect_value(t, rc, 0)
		}
		winner := install_fixture(t, &v, "third")
		before := m.step
		h.action = .Approve
		_, rc = request(&v, &s, &h, fs.candidate_bytes(&c))
		testing.expect(t, rc == fs.CONFLICT && s.kind == .Metadata && m.step == before &&
		                  v.registrations[0] == winner && v.pinned == {} && v.leases == {})
	}
}
