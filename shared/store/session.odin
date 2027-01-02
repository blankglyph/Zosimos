package store

import "os:abi"
import "os:sha256"
import fs "os:storage"

Kind :: enum { Collection, Document, Cursor, Manager, Metadata, Pending_Create, Lineage, Move_Source, Move_Target, Stage_Root, Stage, Install_Root, Registry_Root, Install, Ready_Install, Inventory, Pruner, Load_Root, Uninstall_Root, Uninstall, Ready_Uninstall }
Session :: struct {
	kind: Kind,
	id: u64,
	write, staging: bool,
	directories: bool,
	prefix, filter_size: u8,
	listed: u16,
	pos: int,
	epoch, boundary: u64,
	// Local to this writer. Opening the same revision starts a new session.
	published_token: u64,
	staged: Entry,
	filled, cached, cached_rev: u64,
	page: Page,
	verification: sha256.SHA256,
	plan: Plan,
	lease: int, // seal slot + 1 until final release
}

// Stage data without reserving a name, entry slot or object ID. Only
// publication can claim them. Recheck the parent by identity, not path.
insert :: proc "contextless" (v: ^Volume, parent: u64, entry: ^Entry) -> (^Entry, int) {
	if v.read_only { return nil, abi.DENIED }
	j := by_id(&v.files, parent)
	if j < 0 || v.files[j].directory != 1 { return nil, abi.CLOSED }
	if find(&v.files, parent, name(entry)) >= 0 { return nil, fs.EXISTS }
	i := free_entry(&v.files)
	if i < 0 || v.root.next == max(u64) || v.files[j].revision == max(u64) { return nil, abi.NO_SPACE }
	v.work = v.files
	v.work[j].revision += 1
	v.work[i] = entry^
	v.work[i].id, v.work[i].parent, v.work[i].revision = v.root.next, parent, 1
	if rc := publish(v, after_save(v.root.next+1, entry.token)); rc != 0 { return nil, rc }
	return &v.files[i], 0
}

// Prove containment before returning even one name or granting a parent.
// A directory ID alone never gives access. Only the supplied root sets
// the boundary, rights and withdrawal group of the result.
navigate :: proc "contextless" (v: ^Volume, root: ^Session, h: fs.Header) -> (Session, int) {
	if h.volume != v.device.id || h.durable != u8(v.device.durable) || h.id == 0 { return {}, abi.NOT_FOUND }
	id, ancestor := h.id, u64(0)
	for depth in 0..<ENTRY_COUNT {
		i := by_id(&v.files, id)
		if i < 0 || v.files[i].directory != 1 { break }
		if u64(depth) == h.offset { ancestor = id }
		if id == root.id {
			if h.action == .Locate {
				return {kind=.Lineage, id=h.id, boundary=root.id, epoch=v.root.generation}, 0
			}
			if ancestor == 0 { return {}, fs.AT_ROOT }
			return {kind=.Collection, id=ancestor, write=h.writable == 1}, 0
		}
		id = v.files[i].parent
		if id == 0 { break }
	}
	return {}, abi.NOT_FOUND
}

child :: proc "contextless" (v: ^Volume, s: ^Session, h: fs.Header, key: string) -> (Session, int) {
	if v.offline { return {}, fs.OFFLINE }
	parent := by_id(&v.files, s.id)
	if s.kind != .Collection || parent < 0 || v.files[parent].directory != 1 { return {}, abi.CLOSED }
	w := h.writable == 1
	if w && !s.write { return {}, abi.DENIED }
	#partial switch h.action {
	case .Recover_Save: return recover_save(v, s, h, key)
	case .Locate, .Ascend:
		if key != "" || h.action == .Locate && (w || h.offset != 0) ||
		   h.action == .Ascend && h.offset == 0 { return {}, abi.INVALID }
		return navigate(v, s, h)
	case .View:
		// A fresh session can attenuate the containing directory itself.
		if key != "" { return {}, abi.INVALID }
		return {kind = .Collection, id = s.id, write = w}, 0
	case .Reopen:
		if !v.device.durable || h.volume != v.device.id || h.id == 0 { return {}, abi.NOT_FOUND }
		index := by_id(&v.files, h.id)
		if index < 0 || v.files[index].parent != s.id { return {}, abi.NOT_FOUND }
		if v.files[index].directory != 0 { return {}, fs.WRONG_TYPE }
		if v.damaged[index] { return {}, fs.CORRUPT }
		return {kind = .Document, id = h.id, write = w}, 0
	case .List:
		// Report the source grant's effective access in Stat. A listing
		// cursor itself accepts only Stat, Next and Capabilities.
		return listing(s, v.files[parent].revision, h, key)
	case .Manage:
		if !s.write { return {}, abi.DENIED }
		return {kind = .Manager, id = s.id, write = true}, 0
	case .Move_From, .Move_To:
		if !w || v.read_only { return {}, abi.DENIED }
		if !fs.valid_name(key) { return {}, abi.INVALID }
		i := find(&v.files, s.id, key)
		if h.action == .Move_From {
			if i < 0 { return {}, abi.NOT_FOUND }
			if v.damaged[i] { return {}, fs.CORRUPT }
			return {kind=.Move_Source, id=s.id, staged=v.files[i]}, 0
		}
		if i >= 0 { return {}, fs.EXISTS }
		target := Session{kind=.Move_Target, id=s.id}
		target.staged.count = u8(copy(target.staged.name[:], transmute([]u8)key))
		return target, 0
	case .Open, .Make, .Directory, .Inspect, .Prepare_Create:
	case: return {}, abi.INVALID
	}
	if !fs.valid_name(key) { return {}, abi.INVALID }
	if h.action == .Make || h.action == .Prepare_Create {
		if !s.write || v.read_only || h.action == .Prepare_Create && !w { return {}, abi.DENIED }
		entry := Entry{directory=h.directory}
		entry.count = u8(copy(entry.name[:], transmute([]u8)key))
		if h.action == .Prepare_Create {
			if find(&v.files, s.id, key) >= 0 { return {}, fs.EXISTS }
			return {kind=.Pending_Create, id=s.id, staged=entry}, 0
		}
		entry.directory = 1
		dir, rc := insert(v, s.id, &entry)
		if rc != 0 { return {}, rc }
		return {kind=.Collection, id=dir.id, write=w}, 0
	}
	i := find(&v.files, s.id, key)
	if i < 0 { return {}, abi.NOT_FOUND }
	dir := h.action == .Directory
	f := &v.files[i]
	if v.damaged[i] && h.action != .Inspect { return {}, fs.CORRUPT }
	if h.action == .Inspect { return {kind = .Metadata, id = f.id}, 0 }
	if dir != (f.directory == 1) { return {}, fs.WRONG_TYPE }
	return {kind = .Collection if dir else .Document, id = f.id, write = w}, 0
}

// The service supplies two authenticated, live sessions on this volume.
// Revalidate the original selection and both parents in one serialized
// operation. A content edit may be in progress on a separate grant.
move :: proc "contextless" (v: ^Volume, source, target: ^Session) -> int {
	if v.offline { return fs.OFFLINE }
	if v.read_only || source.kind != .Move_Source || target.kind != .Move_Target { return abi.DENIED }
	from, to := by_id(&v.files, source.id), by_id(&v.files, target.id)
	if from < 0 || to < 0 { return fs.CONFLICT }
	selected := &source.staged
	i := find(&v.files, source.id, name(selected))
	if i < 0 || v.files[i].id != selected.id || v.files[i].revision != selected.revision { return fs.CONFLICT }
	if from != to && v.files[i].directory == 1 { return fs.WRONG_TYPE }
	if find(&v.files, target.id, name(&target.staged)) >= 0 { return fs.EXISTS }
	if v.files[from].revision == max(u64) || v.files[to].revision == max(u64) { return abi.NO_SPACE }
	v.work = v.files
	v.work[from].revision += 1
	if from != to { v.work[to].revision += 1 }
	entry := &v.work[i]
	entry.parent = target.id
	entry.name, entry.count = target.staged.name, target.staged.count
	if rc := publish(v, v.root.next); rc != 0 { return rc }
	// Consume both grants across all copies, without granting access
	// to the moved entry or either of its parents.
	source^, target^ = {kind=.Metadata}, {kind=.Metadata}
	return 0
}

discard :: proc "contextless" (v: ^Volume, s: ^Session) {
	f := s.staged
	if s.staging {
		for &pin in v.pinned[f.first:f.first+pages(f.size)] { pin = false }
		s.staging = false
		// A definite refusal permits a retry on the same name only.
		s.staged = Entry{name=f.name, count=f.count, directory=f.directory}
	}
	s.filled, s.cached = 0, 0
}

occupied :: proc "contextless" (v: ^Volume, used: ^[MAX_BLOCKS]bool) {
	used^ = v.pinned
	for &e in v.files {
		if e.size > 0 { for &p in used[e.first:e.first+pages(e.size)] { p = true } }
	}
}

begin :: proc "contextless" (v: ^Volume, s: ^Session, revision: u64, h: fs.Header) -> int {
	if v.read_only { return abi.DENIED }
	if s.staging { return abi.BUSY }
	if revision != h.revision { return fs.CONFLICT }
	if h.length > v.device.blocks*4096 || revision == max(u64) { return abi.NO_SPACE }
	used: [MAX_BLOCKS]bool
	occupied(v, &used)
	need, first, run := pages(h.length), u64(0), u64(0)
	for i: u64 = DATA; need != 0 && i < v.device.blocks; i += 1 {
		if used[i] {
			run = 0
			continue
		}
		run += 1
		if run == need {
			first = i+1-need
			break
		}
	}
	if need != 0 && first == 0 { return abi.NO_SPACE }
	for &pin in v.pinned[first:first+need] { pin = true }
	s.staging = true
	s.staged.revision, s.staged.size, s.staged.first = revision, h.length, first
	s.staged.checksum, s.staged.token = SEED, h.token
	s.cached = 0
	s.page = {}
	return 0
}

write_chunk :: proc "contextless" (v: ^Volume, s: ^Session, h: fs.Header, data: string) -> int {
	f := &s.staged
	if v.read_only { discard(v, s); return abi.DENIED }
	if !s.staging || h.offset != s.filled || len(data) == 0 || u64(len(data)) > f.size-s.filled { return abi.INVALID }
	src := transmute([]u8)data
	for len(src) > 0 {
		block := f.first+s.filled/4096
		n := copy(s.page[s.filled%4096:], src)
		f.checksum = hash(src[:n], f.checksum)
		s.filled += u64(n)
		src = src[n:]
		if s.filled%4096 == 0 || s.filled == f.size {
			if !transfer(v, .Write, block, &s.page) {
				discard(v, s)
				return fs.IO
			}
			// Only this writer owns the pinned extent. Every non-final
			// boundary is replaced before publication, even on block reuse.
			if s.filled < f.size { v.device.checkpoints[block] = f.checksum }
			s.page = {}
		}
	}
	return 0
}

describe :: proc "contextless" (v: ^Volume, f: ^Entry, h: ^fs.Header) {
	h.id, h.revision, h.length, h.directory, h.token = f.id, f.revision, f.size, f.directory, f.token
	h.volume, h.durable = v.device.id, u8(v.device.durable)
	h.writable = u8(!v.read_only)
}

request :: proc "contextless" (v: ^Volume, s: ^Session, h: ^fs.Header, data: string, live: ^fs.Live_Builds = nil) -> (string, int) {
	if v.offline { return "", fs.OFFLINE }
	if s.kind == .Stage { return stage_request(v, s, h, data) }
	if s.kind == .Install || s.kind == .Ready_Install || s.kind == .Inventory || s.kind == .Pruner ||
	   s.kind == .Uninstall || s.kind == .Ready_Uninstall {
		return registry_request(v, s, h, data, live)
	}
	// These grants are usable only together, never for Stat on the parent.
	if s.kind == .Move_Source || s.kind == .Move_Target { return "", abi.DENIED }
	if s.kind == .Lineage {
		if h.action != .Next || data != "" { return "", abi.DENIED }
		if s.epoch != v.root.generation { return "", fs.CONFLICT }
		if s.id == s.boundary { return "", abi.NOT_FOUND }
		i := by_id(&v.files, s.id)
		if i < 0 { return "", abi.CLOSED }
		s.id = v.files[i].parent
		return name(&v.files[i]), 0
	}
	if s.kind == .Pending_Create {
		// Never expose the parent, accept another name or open a competing file.
		if s.staged.directory == 1 {
			if h^ != (fs.Header{version=h.version, action=.Apply_Create}) || data != "" { return "", abi.DENIED }
			_, rc := insert(v, s.id, &s.staged)
			s^ = {kind=.Metadata}
			return "", rc
		}
		if h.action != .Write && data != "" { return "", abi.INVALID }
		#partial switch h.action {
		case .Begin, .Begin_Save:
			if by_id(&v.files, s.id) < 0 { return "", abi.CLOSED }
			if find(&v.files, s.id, name(&s.staged)) >= 0 { return "", fs.EXISTS }
			return begin_document(v, s, 0, h)
		case .Write: return "", write_chunk(v, s, h^, data)
		case .Discard: discard(v, s); return "", 0
		case .Commit:
			if !s.staging || s.filled != s.staged.size { return "", abi.INVALID }
			f, rc := insert(v, s.id, &s.staged)
			discard(v, s)
			if rc != 0 { return "", rc }
			s^ = {kind=.Document, id=f.id, write=true, published_token=f.token}
			describe(v, f, h)
			return "", 0
		}
		return "", abi.DENIED
	}
	i := by_id(&v.files, s.id)
	if i < 0 { return "", abi.CLOSED }
	f := &v.files[i]
	// Other sessions may still hold a cache hit or a pending save.
	if s.kind == .Document && v.damaged[i] && h.action != .Discard {
		discard(v, s)
		return "", fs.CORRUPT
	}
	if f.parent == 0 && f.directory == 0 {
		if s.kind != .Document || s.write || s.lease != i+1 || !sealed_entry(f) { return "", abi.DENIED }
		if h.action == .Selected { return selected(v, s, h, data) }
	}
	if h.action == .Stat {
		describe(v, f, h)
		h.writable &= u8(s.write)
		return name(f), 0
	}
	if s.kind == .Cursor && h.action == .Capabilities {
		free := v.device.blocks - DATA
		for e in v.files { free -= pages(e.size) }
		for pin in v.pinned { if pin { free -= 1 } }
		h^ = fs.Header{action = .Capabilities, id = v.transport, volume = v.device.id,
		              durable = u8(v.device.durable), writable = u8(!v.read_only),
		              length = v.device.blocks, offset = free, token = fs.FEATURE_STAGED}
		if v.device.durable { h.token |= fs.FEATURE_REOPEN | fs.FEATURE_FLUSH }
		return "", 0
	}
	if s.kind == .Cursor && h.action == .Next {
		if s.epoch != f.revision { return "", fs.CONFLICT }
		return list_page(v, s, h, data)
	}
	if s.kind == .Cursor { return "", abi.DENIED }
	if !s.write && h.action != .Read { return "", abi.DENIED }
	if s.kind == .Manager && s.write {
		j := by_id(&v.files, h.id)
		if j < 0 || v.files[j].parent != s.id { return "", abi.DENIED }
		if v.files[i].revision == max(u64) { return "", abi.NO_SPACE }
		if v.files[j].revision != h.revision { return "", fs.CONFLICT }
		v.work = v.files
		v.work[i].revision += 1
		e := &v.work[j]
		#partial switch h.action {
		case .Remove:
			for node in v.files { if node.parent == e.id { return "", fs.NOT_EMPTY } }
			e^={}
		case .Rename:
			if !fs.valid_name(data) { return "", abi.INVALID }
			if find(&v.files, s.id, data) >= 0 { return "", fs.EXISTS }
			e.name = {}
			e.count = u8(copy(e.name[:], transmute([]u8)data))
		case: return "", abi.INVALID
		}
		return "", publish(v, v.root.next)
	}
	if s.kind != .Document { return "", abi.DENIED }
	#partial switch h.action {
	case .Read:
		if s.staging { return "", abi.BUSY }
		if h.revision != f.revision { return "", fs.CONFLICT }
		if h.offset > f.size { return "", abi.INVALID }
		if h.offset == f.size { return "", 0 }
		page := f.first+h.offset/4096
		if s.cached != page || s.cached_rev != f.revision {
			s.cached = 0
			if rc := read_verified(v, f, page, &s.page); rc != 0 {
				if rc == fs.CORRUPT { mark_damaged(v, i) }
				return "", rc
			}
			s.cached, s.cached_rev = page, f.revision
		}
		start := h.offset%4096
		n := min(4096-start, f.size-h.offset, u64(fs.CHUNK))
		return string(s.page[start:start+n]), 0
	case .Begin, .Begin_Save: return begin_document(v, s, f.revision, h)
	case .Write: return "", write_chunk(v, s, h^, data)
	case .Discard: discard(v, s); return "", 0
	case .Commit:
		e := s.staged
		if !s.staging || s.filled != e.size { return "", abi.INVALID }
		defer discard(v, s)
		if f.revision != e.revision { return "", fs.CONFLICT }
		v.work = v.files
		dest := &v.work[i]
		dest.revision += 1
		dest.size, dest.first, dest.checksum, dest.token = e.size, e.first, e.checksum, e.token
		rc := publish(v, after_save(v.root.next, e.token))
		if rc == 0 {
			// Record success before replying. A discarded staging buffer
			// or a missing reply must not erase the last publication.
			s.published_token = e.token
			describe(v, f, h)
		}
		return "", rc
	}
	return "", abi.INVALID
}
