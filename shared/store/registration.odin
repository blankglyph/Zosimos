package store

import "os:abi"
import "os:catalog"
import "os:protocol"
import "os:sha256"
import fs "os:storage"

Plan :: struct {
	build: fs.Candidate,
	id, revision, token, page: u64,
	unchanged: bool,
}

registration_key :: proc "contextless" (id: [16]u8) -> [36]u8 {
	key: [36]u8
	alphabet := "0123456789abcdef"
	copy(key[:], transmute([]u8)string("reg."))
	for b, i in id {
		key[4+2*i] = alphabet[b>>4]
		key[5+2*i] = alphabet[b&15]
	}
	return key
}

registration_entry :: proc "contextless" (f: ^Entry) -> bool {
	return f.parent == 0 && f.directory == 0 && f.id > 5 && f.count == 36 &&
	       name(f)[:4] == "reg." && f.size == size_of(fs.Registration)
}

// v8 UUID derived from the persistent volume identity and the never-reused
// registration object. Updating in place preserves it across revisions.
installation_id :: proc "contextless" (volume, id: u64) -> [16]u8 {
	ctx := sha256.start_hash()
	input := transmute([16]u8)([2]u64{volume, id})
	sha256.hash_bytes(&ctx, transmute([]u8)string("Zosimos installation v1"))
	sha256.hash_bytes(&ctx, input[:])
	d := sha256.finish_hash(&ctx)
	out: [16]u8
	copy(out[:], d[:])
	out[6], out[8] = (out[6]&15)|0x80, (out[8]&63)|0x80
	return out
}

seal_matches :: proc "contextless" (v: ^Volume, id: u64, digest: [32]u8) -> bool {
	i := by_id(&v.files, id)
	key := sha256.hex(digest)
	return i >= 0 && !v.damaged[i] && sealed_entry(&v.files[i]) && name(&v.files[i]) == string(key[:])
}

// A personal package names one product. Before sealing we have only the
// proposed digest. At publication and recovery check both object claims.
registration_conflict :: proc "contextless" (v: ^Volume, c: ^fs.Candidate, active: u64 = 0, rollback: u64 = 0) -> bool {
	for &r in v.registrations {
		if r.id == 0 || r.build.app_id == c.app_id { continue }
		if r.build.command == c.command { return true }
		if active == 0 {
			if r.build.digest == c.digest || r.rollback != 0 && r.previous == c.digest { return true }
			continue
		}
		if active == r.active || active == r.rollback ||
		   rollback != 0 && (rollback == r.active || rollback == r.rollback) { return true }
	}
	return false
}

// Interpret records only after choosing the newest committed index.
// A damaged record is never evidence of absence or permission to prune.
recover_registry :: proc "contextless" (v: ^Volume) {
	p: Page
	count := 0
	for &f, i in v.files {
		if !registration_entry(&f) { continue }
		r: fs.Registration
		data := p[:size_of(fs.Registration)]
		ok := read_verified(v, &f, f.first, &p) == 0 &&
		      fs.decode_registration(string(data), &r)
		key := registration_key(r.build.app_id)
		if !ok || count == len(v.registrations) || name(&f) != string(key[:]) || r.volume != v.device.id || r.id != f.id ||
		   r.revision != f.revision || r.token != f.token || r.token >= v.root.next ||
		   r.installation != installation_id(r.volume, r.id) || registration_conflict(v, &r.build, r.active, r.rollback) ||
		   !seal_matches(v, r.active, r.build.digest) ||
		   r.rollback != 0 && !seal_matches(v, r.rollback, r.previous) {
			mark_damaged(v, i)
			continue
		}
		if !protocol.executable_request(r.build.requested) { v.newer_app = true }
		v.registrations[count] = r
		count += 1
	}
}

prepare_registry :: proc "contextless" (v: ^Volume, root: ^Session, h: fs.Header, data: string) -> (Session, int) {
	if !v.device.durable { return {}, abi.DENIED }
	if v.registry_bad { return {}, fs.CORRUPT }
	if h != (fs.Header{version=h.version, action=h.action}) || data != "" { return {}, abi.INVALID }
	if (root.kind == .Registry_Root || root.kind == .Uninstall_Root) && h.action == .Inventory {
		return {kind=.Inventory, epoch=v.root.generation}, 0
	}
	if v.read_only { return {}, abi.DENIED }
	if v.newer_app { return {}, fs.NEWER_APP }
	if root.kind == .Registry_Root && h.action == .Prune_Access { return {kind=.Pruner}, 0 }
	if root.kind == .Uninstall_Root && h.action == .Prepare_Uninstall { return {kind=.Uninstall}, 0 }
	if root.kind == .Install_Root && h.action == .Prepare_Install { return {kind=.Install}, 0 }
	return {}, abi.DENIED
}

lookup :: proc "contextless" (v: ^Volume, id: [16]u8) -> int {
	for &r, i in v.registrations {
		if r.id != 0 && r.build.app_id == id { return i }
	}
	return -1
}

// A worker can outlive a provider and still be reconciling an
// uncommitted token. Each attempt gets a disjoint sequence. A successful
// root switch advances the durable counter beyond the token.
issue_token :: proc "contextless" (v: ^Volume) -> u64 {
	base := max(v.issued, v.root.next)
	if base > max(u64)-2*fs.PROVIDER_ATTEMPTS || v.root.generation == max(u64) { return 0 }
	v.issued = (base/fs.PROVIDER_ATTEMPTS+1)*fs.PROVIDER_ATTEMPTS + u64(v.attempt)
	return v.issued
}

// Capture the expected revision before copying. An identical build can
// still be checked on a completely full volume without rotating rollback.
plan_install :: proc "contextless" (v: ^Volume, s: ^Session, h: ^fs.Header, data: string) -> int {
	if s.plan.token != 0 || h^ != (fs.Header{version=h.version, action=.Plan}) ||
	   len(data) != size_of(fs.Candidate) { return abi.INVALID }
	p: Plan
	c := &p.build
	copy((cast(^[size_of(fs.Candidate)]u8)c)[:], transmute([]u8)data)
	if !fs.valid_candidate(c) || c.native_abi != abi.VERSION { return abi.INVALID }
	if catalog.protected(string(c.command[:c.length])) { return abi.DENIED }
	if registration_conflict(v, c) { return fs.EXISTS }
	i := lookup(v, c.app_id)
	if i >= 0 {
		old := &v.registrations[i]
		p.id, p.revision = old.id, old.revision
		p.unchanged = old.build == c^
		if p.unchanged { p.token = old.token }
	}
	if !p.unchanged {
		if p.revision == max(u64) { return abi.NO_SPACE }
		p.token = issue_token(v)
		if p.token == 0 { return abi.NO_SPACE }
	}
	s.plan = p
	if p.id == 0 && !protocol.window_request(c.requested) || p.unchanged { s.kind = .Stage }
	h.volume, h.id, h.revision, h.token = v.device.id, p.id, p.revision, p.token
	h.offset = p.revision + u64(!p.unchanged) // target revision
	return 0
}

// A pending update holds no pages or leases. Only the shell owns this
// session until approval. Consume any attempted approval, even on a race.
approve_install :: proc "contextless" (v: ^Volume, s: ^Session, h: fs.Header, data: string) -> int {
	p := &s.plan
	s.kind = .Metadata
	if p.token == 0 || p.id == 0 && !protocol.window_request(p.build.requested) || p.unchanged ||
	   h != (fs.Header{version=h.version, action=.Approve, volume=v.device.id, id=p.id,
	                   revision=p.revision, offset=p.revision+1, token=p.token}) ||
	   data != fs.candidate_bytes(&p.build) { return abi.DENIED }
	i := lookup(v, p.build.app_id)
	if p.id == 0 {
		if i >= 0 { return fs.CONFLICT }
	} else if i < 0 || v.registrations[i].id != p.id || v.registrations[i].revision != p.revision {
		return fs.CONFLICT
	}
	if registration_conflict(v, &p.build) { return fs.EXISTS }
	s.kind = .Stage
	return 0
}

// Reserve after first-fit payload selection, before the first byte is
// written. A concurrent creator can still consume an index slot.
reserve_record :: proc "contextless" (v: ^Volume, s: ^Session, fresh: bool) -> int {
	if s.plan.token == 0 || s.plan.unchanged || s.plan.page != 0 { return 0 }
	free := 0
	for &f in v.files { if f.id == 0 { free += 1 } }
	if free < int(fresh)+int(s.plan.id == 0) ||
	   v.root.generation >= max(u64)-u64(fresh) || v.root.next >= max(u64)-u64(fresh) { return abi.NO_SPACE }
	used: [MAX_BLOCKS]bool
	occupied(v, &used)
	for i := v.device.blocks; i > DATA; i -= 1 {
		if !used[i-1] {
			v.pinned[i-1] = true
			s.plan.page = i-1
			return 0
		}
	}
	return abi.NO_SPACE
}

register :: proc "contextless" (v: ^Volume, s: ^Session) -> (string, int) {
	p := &s.plan
	if s.lease == 0 || !seal_matches(v, s.id, p.build.digest) { return "", fs.CORRUPT }
	slot := lookup(v, p.build.app_id)
	i := -1
	next := v.root.next
	r := fs.Registration{volume=v.device.id, active=s.id, build=p.build, token=p.token,
	                     owner=fs.LOCAL_OWNER, scope=fs.PERSONAL, policy=fs.MANUAL}
	copy(r.magic[:], transmute([]u8)string(fs.REG_MAGIC))
	if slot < 0 {
		if p.id != 0 { return "", fs.CONFLICT }
		for &record, j in v.registrations {
			if record.id == 0 { slot = j; break }
		}
		if slot < 0 { return "", abi.NO_SPACE }
		i = free_entry(&v.files)
		if i < 0 || next == max(u64) { return "", abi.NO_SPACE }
		r.id, r.revision, r.installation = next, 1, installation_id(v.device.id, next)
		next += 1
	} else {
		old := &v.registrations[slot]
		i = by_id(&v.files, old.id)
		if i < 0 { return "", fs.CORRUPT }
		if p.id != old.id || p.revision != old.revision { return "", fs.CONFLICT }
		if p.unchanged { return fs.registration_bytes(old), 0 }
		if old.active == s.id { return "", fs.CORRUPT }
		r.id, r.installation, r.revision = old.id, old.installation, old.revision+1
		r.rollback, r.previous = old.active, old.build.digest
	}
	if registration_conflict(v, &r.build, r.active, r.rollback) { return "", fs.EXISTS }
	if p.page == 0 || !v.pinned[p.page] { return "", abi.INVALID }
	page: Page
	n := copy(page[:], transmute([]u8)fs.registration_bytes(&r))
	if !transfer(v, .Write, p.page, &page) { return "", fs.IO }
	v.work = v.files
	f := &v.work[i]
	f^ = {id=r.id, revision=r.revision, token=r.token, size=u64(n), checksum=hash(page[:n]), first=p.page}
	key := registration_key(r.build.app_id)
	f.count = u8(copy(f.name[:], key[:]))
	// publish flushes the new data and bank before publishing the root.
	if rc := publish(v, max(next, r.token+1)); rc != 0 { return "", rc }
	v.registrations[slot] = r
	return fs.registration_bytes(&v.registrations[slot]), 0
}

// One serialized snapshot covers durable references and every live
// reader, including duplicate checks and sealed but uncommitted installs.
// Uninstall targets only this registration's two builds. Global prune
// can also reclaim unrelated, abandoned stages.
prepare_cleanup :: proc "contextless" (v: ^Volume, h: ^fs.Header, live: ^fs.Live_Builds, removing: ^fs.Registration) -> int {
	if v.registry_bad || v.read_only { return fs.CORRUPT }
	if v.newer_app { return fs.NEWER_APP }
	if live == nil || live.volume != v.device.id || live.version != fs.VERSION { return fs.OFFLINE }
	keep := v.leases
	for id,slot in live.seals {
		if id == 0 {
			if live.digests[slot] != {} { return fs.CORRUPT }
			continue
		}
		if !seal_matches(v,id,live.digests[slot]) { return fs.CORRUPT }
		keep[by_id(&v.files,id)] = 1
	}
	for &r in v.registrations {
		if r.id == 0 || &r == removing { continue }
		for id in ([2]u64{r.active, r.rollback}) {
			if id == 0 { continue }
			i := by_id(&v.files, id)
			if i < 0 || !sealed_entry(&v.files[i]) { return fs.CORRUPT }
			keep[i] = 1
		}
	}
	v.work = v.files
	for &f, i in v.work {
		if removing != nil && f.id != removing.active && f.id != removing.rollback { continue }
		if keep[i] == 0 && sealed_entry(&f) {
			f = {}
			h.length += 1
		}
	}
	return 0
}

prune :: proc "contextless" (v: ^Volume, h: ^fs.Header, live: ^fs.Live_Builds) -> int {
	if rc := prepare_cleanup(v, h, live, nil); rc != 0 { return rc }
	if h.length == 0 { return 0 }
	return publish(v, v.root.next)
}

registry_request :: proc "contextless" (v: ^Volume, s: ^Session, h: ^fs.Header, data: string, live: ^fs.Live_Builds) -> (string, int) {
	if v.registry_bad { return "", fs.CORRUPT }
	if !v.device.durable { return "", abi.DENIED }
	if s.kind == .Inventory {
		if s.epoch != v.root.generation { return "", fs.CONFLICT }
		if h^ != (fs.Header{version=h.version, action=h.action, volume=h.volume}) { return "", abi.INVALID }
		if h.volume != 0 && h.volume != v.device.id { return "", fs.OFFLINE }
		i := -1
		if (h.action == .Lookup || h.action == .Confirm_Registration) && len(data) == 16 {
			// A remount can see a new root through a volatile device cache.
			// Reconciliation needs a successful barrier. Browsing does not.
			if h.action == .Confirm_Registration {
				if h.volume == 0 { return "", abi.INVALID }
				if !transfer(v, .Flush, 0, nil) { return "", fs.IO }
			}
			id: [16]u8
			copy(id[:], transmute([]u8)data)
			i = lookup(v, id)
		} else if h.action == .Next && data == "" {
			for s.pos < len(v.registrations) {
				s.pos += 1
				if v.registrations[s.pos-1].id != 0 { i = s.pos-1; break }
			}
		} else { return "", abi.DENIED }
		h.volume = v.device.id
		if i < 0 { return "", abi.NOT_FOUND }
		return fs.registration_bytes(&v.registrations[i]), 0
	}
	if v.read_only { return "", abi.DENIED }
	if v.newer_app { return "", fs.NEWER_APP }
	if s.kind == .Uninstall && h.action == .Plan { return plan_uninstall(v, s, h, data) }
	if s.kind == .Ready_Uninstall && h.action == .Uninstall {
		defer release(v, s)
		return "", uninstall(v, s, h, data, live)
	}
	if s.kind == .Install && h.action == .Plan {
		if rc := plan_install(v, s, h, data); rc != 0 { return "", rc }
		if s.kind == .Stage || s.plan.id == 0 { return "", 0 }
		return fs.registration_bytes(&v.registrations[lookup(v, s.plan.build.app_id)]), 0
	}
	if s.kind == .Install && h.action == .Approve { return "", approve_install(v, s, h^, data) }
	if s.kind == .Ready_Install && h^ == (fs.Header{version=h.version, action=.Register, token=s.plan.token}) && data == "" {
		defer release(v, s)
		return register(v, s)
	}
	if s.kind == .Pruner && h^ == (fs.Header{version=h.version, action=.Prune}) && data == "" {
		s.kind = .Metadata
		return "", prune(v, h, live)
	}
	return "", abi.DENIED
}
