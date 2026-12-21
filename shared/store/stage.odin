package store

import "os:abi"
import "os:sha256"
import fs "os:storage"

// Only the dedicated factory can create a stage. No user collection
// corresponds to parent zero. Sealed objects have no mutable alias.
sealed_entry :: proc "contextless" (f: ^Entry) -> bool {
	if f.parent != 0 || f.directory != 0 || f.id <= 5 || f.revision != 1 ||
	   f.size == 0 || f.token != f.id || f.count != 64 { return false }
	for c in f.name[:f.count] {
		if !(c >= '0' && c <= '9' || c >= 'a' && c <= 'f') { return false }
	}
	return true
}

prepare_stage :: proc "contextless" (v: ^Volume, root: ^Session, h: fs.Header, data: string) -> (Session, int) {
	if root.kind != .Stage_Root || !v.device.durable || v.read_only { return {}, abi.DENIED }
	if h != (fs.Header{action=.Prepare_Stage, version=h.version}) || data != "" { return {}, abi.INVALID }
	return {kind=.Stage}, 0
}

// The service owns one lease per binding, shared by all endpoint copies.
release :: proc "contextless" (v: ^Volume, s: ^Session) {
	discard(v, s)
	if s.plan.page != 0 { v.pinned[s.plan.page] = false }
	if s.lease != 0 { v.leases[s.lease-1] -= 1 }
	s^ = {kind=.Metadata}
}

start_stage :: proc "contextless" (v: ^Volume, s: ^Session, h: ^fs.Header, data: string) -> int {
	if s.staging || s.id != 0 { return abi.BUSY }
	if len(data) != 32 || h.length == 0 ||
	   h^ != (fs.Header{version=h.version, action=.Begin, length=h.length}) { return abi.INVALID }
	digest: [32]u8
	copy(digest[:], transmute([]u8)data)
	if s.plan.token != 0 && digest != s.plan.build.digest { return abi.DENIED }
	key := sha256.hex(digest)
	s.verification = sha256.start_hash()
	// A retry after a missing acknowledgement can verify an existing
	// seal even on a full disk. Never return a writer for that object.
	i := find(&v.files, 0, string(key[:]))
	if i >= 0 {
		f := &v.files[i]
		if !sealed_entry(f) || v.damaged[i] || f.size != h.length { return fs.CORRUPT }
		if rc := reserve_record(v, s, false); rc != 0 { return rc }
		v.leases[i] += 1
		s.lease = i+1
		s.id, s.staged = f.id, f^
		h.id = f.id
		return 0
	}
	if free_entry(&v.files) < 0 || v.root.next == max(u64) || v.root.generation == max(u64) { return abi.NO_SPACE }
	if rc := begin(v, s, 0, h^); rc != 0 { return rc }
	if rc := reserve_record(v, s, true); rc != 0 { discard(v, s); return rc }
	s.staged.count = u8(copy(s.staged.name[:], key[:]))
	return 0
}

publish_stage :: proc "contextless" (v: ^Volume, s: ^Session) -> int {
	if find(&v.files, 0, name(&s.staged)) >= 0 { return fs.EXISTS }
	i := free_entry(&v.files)
	if i < 0 || v.root.next == max(u64) { return abi.NO_SPACE }
	v.work = v.files
	f := &v.work[i]
	f^ = s.staged
	f.id, f.token, f.revision = v.root.next, v.root.next, 1
	if !sealed_entry(f) { return abi.INVALID }
	if rc := publish(v, v.root.next+1); rc != 0 { return rc }
	s.id = f.id
	v.leases[i] += 1
	s.lease = i+1
	return 0
}

// A full stage is frozen. Read back one page per call so a large build
// cannot monopolize the provider. Only the last verified page may publish.
seal_step :: proc "contextless" (v: ^Volume, s: ^Session, h: ^fs.Header) -> int {
	f := &s.staged
	at := s.verification.bytes
	if at >= f.size || h^ != (fs.Header{version=h.version, action=.Seal, offset=at}) ||
	   s.staging && s.filled != f.size || !s.staging && s.id == 0 { return abi.INVALID }
	if at == 0 && s.staging && !transfer(v, .Flush, 0, nil) { return fs.IO }
	if rc := read_verified(v, f, f.first+at/4096, &s.page); rc != 0 { return rc }
	sha256.hash_bytes(&s.verification, s.page[:min(f.size-at, u64(4096))])
	h.offset = s.verification.bytes
	if h.offset != f.size { return 0 }
	key := sha256.hex(sha256.finish_hash(&s.verification))
	if string(key[:]) != name(f) { return fs.CORRUPT }
	if s.staging {
		if rc := publish_stage(v, s); rc != 0 { return rc }
	}
	id := s.id
	discard(v, s)
	s.kind = .Ready_Install if s.plan.token != 0 else .Document
	s.staged = {}
	describe(v, &v.files[by_id(&v.files, id)], h)
	h.writable = 0
	return 0
}

stage_request :: proc "contextless" (v: ^Volume, s: ^Session, h: ^fs.Header, data: string) -> (string, int) {
	if !v.device.durable || v.read_only { return "", abi.DENIED }
	#partial switch h.action {
	case .Begin: return "", start_stage(v, s, h, data)
	case .Write:
		if h^ != (fs.Header{version=h.version, action=.Write, offset=h.offset}) { return "", abi.INVALID }
		return "", write_chunk(v, s, h^, data)
	case .Seal:
		if data != "" { return "", abi.INVALID }
		rc := seal_step(v, s, h)
		// A failed private draft can be discarded. A previously committed
		// seal that no longer verifies is damage to the mounted volume.
		if rc == fs.CORRUPT && s.lease > 0 { mark_damaged(v, s.lease-1) }
		if rc != 0 { release(v, s) }
		return "", rc
	case .Discard:
		release(v, s)
		return "", 0
	}
	return "", abi.DENIED
}
