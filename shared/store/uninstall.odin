package store

import "os:abi"
import "os:protocol"
import fs "os:storage"

// Resolve a personal command or a volume-local registration number once.
// Even a later installation of identical bytes gets a different object ID.
resolve_registration :: proc "contextless" (v: ^Volume, id: u64, key: string) -> (^fs.Registration, int) {
	if id == 0 {
		if !protocol.valid_selector(key) { return nil, abi.INVALID }
	} else if key != "" { return nil, abi.INVALID }
	for &r in v.registrations {
		if r.id == 0 { continue }
		if id != 0 {
			if id != r.id { continue }
		} else if string(r.build.command[:r.build.length]) != key { continue }
		return &r, 0
	}
	return nil, abi.NOT_FOUND
}

plan_uninstall :: proc "contextless" (v: ^Volume, s: ^Session, h: ^fs.Header, key: string) -> (string, int) {
	if h^ != (fs.Header{version=h.version, action=.Plan, id=h.id}) { return "", abi.INVALID }
	r, rc := resolve_registration(v, h.id, key)
	if rc != 0 { return "", rc }
	token := issue_token(v)
	if token == 0 { return "", abi.NO_SPACE }
	s.plan = {build=r.build, id=r.id, revision=r.revision, token=token}
	s.kind = .Ready_Uninstall
	h.volume, h.id, h.revision, h.token = r.volume, r.id, r.revision, token
	return fs.registration_bytes(r), 0
}

// Commit the index and eligible seals together. No new record page or
// free entry is needed, even when the volume is full.
uninstall :: proc "contextless" (v: ^Volume, s: ^Session, h: ^fs.Header, data: string, live: ^fs.Live_Builds) -> int {
	p := &s.plan
	if data != "" || p.token == 0 || h^ != (fs.Header{version=h.version, action=.Uninstall,
	   volume=v.device.id, id=p.id, revision=p.revision, token=p.token}) { return abi.DENIED }
	slot := lookup(v, p.build.app_id)
	if slot < 0 { return fs.CONFLICT }
	r := &v.registrations[slot]
	if r.id != p.id || r.revision != p.revision || r.build != p.build { return fs.CONFLICT }
	i := by_id(&v.files, r.id)
	if i < 0 || !registration_entry(&v.files[i]) || v.files[i].revision != r.revision ||
	   v.files[i].token != r.token || !seal_matches(v, r.active, r.build.digest) ||
	   r.rollback != 0 && !seal_matches(v, r.rollback, r.previous) { return fs.CORRUPT }
	if rc := prepare_cleanup(v, h, live, r); rc != 0 { return rc }
	v.work[i] = {}
	if rc := publish(v, max(v.root.next, p.token+1)); rc != 0 { return rc }
	r^ = {}
	return 0
}
