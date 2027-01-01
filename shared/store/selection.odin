package store

import "os:abi"
import "os:catalog"
import "os:protocol"
import fs "os:storage"

// Read exactly one retained package under installation authority. Unlike
// a command selection, the lease cannot identify a build for launch.
select_previous :: proc "contextless" (v: ^Volume, root: ^Session, h: fs.Header, key: string) -> (Session, ^fs.Registration, int) {
	if root.kind != .Registry_Root || !v.device.durable { return {}, nil, abi.DENIED }
	if v.registry_bad { return {}, nil, fs.CORRUPT }
	if v.read_only { return {}, nil, abi.DENIED }
	if v.newer_app { return {}, nil, fs.NEWER_APP }
	if h != (fs.Header{version=h.version, action=.Select_Previous, id=h.id}) { return {}, nil, abi.INVALID }
	r, rc := resolve_registration(v, h.id, key)
	if rc != 0 { return {}, nil, rc }
	if r.rollback == 0 { return {}, nil, fs.NO_PREVIOUS }
	if !seal_matches(v, r.rollback, r.previous) || !seal_matches(v, r.active, r.build.digest) {
		return {}, nil, fs.CORRUPT
	}
	i := by_id(&v.files, r.rollback)
	v.leases[i] += 1
	return {kind=.Document, id=r.rollback, lease=i+1}, r, 0
}

// Only report observations about this exact pair. Other builds may
// still be in use after more than one revision.
running_pair :: proc "contextless" (r: ^fs.Registration, live: ^fs.Live_Builds) -> (u64, int) {
	if live.volume != r.volume || live.version != fs.VERSION { return 0, fs.OFFLINE }
	mask: u64
	for id, i in live.seals {
		if id == r.active {
			if live.digests[i] != r.build.digest { return 0, fs.CORRUPT }
			mask |= 1
		} else if id == r.rollback {
			if live.digests[i] != r.previous { return 0, fs.CORRUPT }
			mask |= 2
		}
	}
	return mask, 0
}

// One lookup selects and leases the exact active seal. No caller-supplied
// object number, digest or path can select a different build.
select_command :: proc "contextless" (v: ^Volume, root: ^Session, h: fs.Header, key: string) -> (Session, int) {
	if root.kind != .Load_Root || !v.device.durable { return {}, abi.DENIED }
	if v.registry_bad { return {}, fs.CORRUPT }
	if h != (fs.Header{version=h.version, action=.Select_Command}) || !protocol.valid_selector(key) {
		return {}, abi.INVALID
	}
	if catalog.protected(key) { return {}, abi.NOT_FOUND }
	for &r in v.registrations {
		if r.id == 0 || string(r.build.command[:r.build.length]) != key { continue }
		if !protocol.executable_request(r.build.requested) {
			if protocol.window_request(r.build.requested) { return {}, fs.RECORDED_WINDOW }
			return {}, fs.NEWER_APP
		}
		if !seal_matches(v, r.active, r.build.digest) { return {}, fs.CORRUPT }
		i := by_id(&v.files, r.active)
		v.leases[i] += 1
		return {kind=.Document, id=r.active, lease=i+1, boundary=r.id, epoch=r.revision}, 0
	}
	return {}, abi.NOT_FOUND
}

// A final check after mapping rejects a concurrent replacement. A
// standalone stage has no registration binding, even for identical bytes.
selected :: proc "contextless" (v: ^Volume, s: ^Session, h: ^fs.Header, data: string) -> (string, int) {
	if s.boundary == 0 { return "", abi.DENIED }
	if h^ != (fs.Header{version=h.version, action=.Selected}) || data != "" { return "", abi.INVALID }
	if v.registry_bad { return "", fs.CORRUPT }
	for &r in v.registrations {
		if r.id != s.boundary { continue }
		if r.revision != s.epoch || r.active != s.id { return "", fs.CONFLICT }
		if !protocol.executable_request(r.build.requested) { return "", fs.NEWER_APP }
		describe(v, &v.files[s.lease-1], h)
		h.writable = 0
		return fs.registration_bytes(&r), 0
	}
	return "", fs.CONFLICT
}
