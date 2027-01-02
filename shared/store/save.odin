package store

import "os:abi"
import fs "os:storage"

// Publish the allocation watermark in the same root as the save. The
// low bits distinguish provider attempts while the editor can still run.
after_save :: proc "contextless" (next, token: u64) -> u64 {
	if token & fs.SAVE_TOKEN == 0 { return next }
	return max(next, (token & ~fs.SAVE_TOKEN)+1)
}

save_root :: proc "contextless" (v: ^Volume, id: u64) -> u64 {
	at := id
	for _ in 0..<ENTRY_COUNT {
		i := by_id(&v.files, at)
		if i < 0 { break }
		if v.files[i].parent == 0 { return at if at <= 5 else 0 }
		at = v.files[i].parent
	}
	return 0
}

// The shell records this description from the selected grant itself.
// Revision zero denotes the parent and a still-unpublished leaf.
begin_document :: proc "contextless" (v: ^Volume, s: ^Session, revision: u64, h: ^fs.Header) -> (string, int) {
	if h.action == .Begin {
		if h.token & fs.SAVE_TOKEN != 0 { return "", abi.INVALID }
		return "", begin(v, s, revision, h^)
	}
	if h^ != (fs.Header{version=h.version, action=.Begin_Save, revision=h.revision, length=h.length}) {
		return "", abi.INVALID
	}
	if v.device.durable {
		token := issue_token(v)
		if token == 0 || token >= fs.SAVE_TOKEN { return "", abi.NO_SPACE }
		h.token = token | fs.SAVE_TOKEN
	}
	if rc := begin(v, s, revision, h^); rc != 0 { return "", rc }
	h.volume, h.durable = v.device.id, u8(v.device.durable)
	h.id, h.offset = s.id, save_root(v, s.id)
	if revision == 0 { return name(&s.staged), 0 }
	return "", 0
}

// A receipt is evidence only. Authority comes from a fresh writable
// collection. Never rebind a replacement by spelling or adopt a rival.
recover_save :: proc "contextless" (v: ^Volume, root: ^Session, h: fs.Header, key: string) -> (Session, int) {
	if !root.write || v.read_only || !v.device.durable || h.durable != 1 || h.volume != v.device.id ||
	   h.offset != root.id || h.token & fs.SAVE_TOKEN == 0 || h.revision == max(u64) ||
	   h.directory != 0 || h.writable != 0 || save_root(v, h.id) != root.id { return {}, abi.DENIED }
	i := by_id(&v.files, h.id)
	if i < 0 { return {}, fs.CONFLICT }
	if h.revision == 0 {
		if !fs.valid_name(key) || v.files[i].directory != 1 { return {}, abi.INVALID }
		i = find(&v.files, h.id, key)
		if i < 0 {
			// Absence alone could mean a successful create followed by
			// removal or rename. Publication would have advanced next.
			if v.root.next > (h.token & ~fs.SAVE_TOKEN) { return {}, fs.CONFLICT }
			pending := Session{kind=.Pending_Create, id=h.id}
			pending.staged.count = u8(copy(pending.staged.name[:], transmute([]u8)key))
			return pending, 0
		}
	} else if key != "" { return {}, abi.INVALID }
	f := &v.files[i]
	if f.directory != 0 || v.damaged[i] { return {}, fs.CONFLICT }
	if f.revision != h.revision {
		if f.revision != h.revision+1 || f.token != h.token || f.size != h.length { return {}, fs.CONFLICT }
		// A recovered root may be visible before the device has persisted
		// it. A lost final flush must never become a false durable result.
		if !transfer(v, .Flush, 0, nil) { return {}, fs.IO }
	}
	return {kind=.Document, id=f.id, write=true}, 0
}

// Check only the still-selected document. No lookup by spelling, new
// session or transferred root. A different revision or token proves
// nothing about the requested save. Reconfirm durability before replying.
check_selected_save :: proc "contextless" (v: ^Volume, s: ^Session, h: ^fs.Header) -> int {
	if s.kind != .Document || !s.write || s.staging || v.read_only || !v.device.durable ||
	   h.action != .Recover_Save || h.durable != 1 || h.writable != 0 || h.directory != 0 ||
	   h.id != s.id || h.volume != v.device.id || h.revision == 0 || h.revision == max(u64) ||
	   h.token & fs.SAVE_TOKEN == 0 || h.token != s.published_token ||
	       h.offset == 0 || save_root(v,h.id) != h.offset { return abi.DENIED }
	i := by_id(&v.files,h.id)
	if i < 0 || v.damaged[i] { return fs.CONFLICT }
	f := &v.files[i]
	if f.directory != 0 || f.revision != s.epoch || f.revision != h.revision+1 ||
	   f.token != h.token || f.size != h.length { return fs.CONFLICT }
	if !transfer(v,.Flush,0,nil) { return fs.IO }
	describe(v,f,h)
	return 0
}

// A creation receipt identifies a parent and an unpublished leaf. Only
// this exact selected session can attest to the resulting object.
check_created_save :: proc "contextless" (v: ^Volume,s: ^Session,h: ^fs.Header) -> int {
	if h.id != fs.PROJECTS+1 || h.offset != h.id || h.revision != 0 || h.action != .Recover_Save ||
	   s.kind != .Document || !s.write || s.staging || v.read_only || !v.device.durable ||
	   h.durable != 1 || h.writable != 0 || h.directory != 0 || h.volume != v.device.id ||
	   h.token & fs.SAVE_TOKEN == 0 || h.token != s.published_token { return abi.DENIED }
	i := by_id(&v.files,s.id)
	if i < 0 || v.damaged[i] { return fs.CONFLICT }
	f := &v.files[i]
	if f.directory != 0 || f.parent != h.id || f.revision != 1 || s.epoch != 1 ||
	   f.token != h.token || f.size != h.length { return fs.CONFLICT }
	if !transfer(v,.Flush,0,nil) { return fs.IO }
	describe(v,f,h)
	return 0
}
