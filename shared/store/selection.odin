package store

import "os:abi"
import "os:catalog"
import "os:protocol"
import fs "os:storage"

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
