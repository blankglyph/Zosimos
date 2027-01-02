#+build freestanding
package field

import "os:abi"
import rt "os:native"
import "os:protocol"
import fs "os:storage"

release_file :: proc "contextless" (p: ^Pad) {
	if p.file > 0 { rt.close(p.file) }
	p.file,p.identity = 0,{}
}

// Decide on the same serialized turn as pickup. A clean image on the
// screen is no proof that the current draft is safe to replace.
receive_file :: proc "contextless" (p: ^Pad) -> string {
	if saving(p) {
		if p.guarded { rt.decline_file(&p.ui) }
		return "Saving. Choose again later"
	}
	if !p.guarded { return legacy_file(p) }
	v: protocol.Window_Preview
	rc := rt.inspect_file(&p.ui,&v)
	if rc == abi.DENIED {
		when CHECK_SCOPE {
			if p.file > 0 && rt.invoke(abi.SYS_ENDPOINT_INFO,p.file) != abi.CLOSED { rt.exit(41) }
		}
		release_file(p)
		return "Access revoked"
	}
	accepted := false
	defer if !accepted { rt.decline_file(&p.ui) }
	if rc != 0 { return "Open interrupted. File kept" }
	if p.closing != 0 || p.ui.event.close != 0 { return "Open cancelled. Draft kept" }
	if p.dirty {
		if p.file > 0 && p.identity.edit == 1 { return "Save first. Ctrl+S or Esc" }
		return "Draft kept. No write access"
	}
	next := Window{open=true,focused=true}
	if v.length > len(next.bytes) { return "File larger than 256 bytes" }
	if edit(&next,.Insert,string(v.bytes[:v.length])) != .OK { return "Needs plain ASCII text" }
	q,h := rt.selected_file(&p.ui)
	if h == fs.CONFLICT { return "File changed. Choose again" }
	if h <= 0 { return "Open interrupted. File kept" }
	accepted = true
	when CHECK_SCOPE {
		if p.file > 0 && rt.invoke(abi.SYS_ENDPOINT_INFO,p.file) != abi.CLOSED { rt.exit(41) }
	}
	release_file(p)
	defer if p.file != h { rt.close(h) }
	if q != v.file { return "Access changed. Choose again" }
	// Only older preview scenes need the late check. With checked
	// pickup, the switch has succeeded and a later change belongs to B.
	if !p.checked {
		info,status := fs.stat(h)
		if status != 0 || info.id != q.object || info.volume != q.volume || info.revision != q.revision ||
		   info.directory != 0 || info.durable != 1 || info.writable != q.edit ||
		   info.length != v.length { return "File changed. Choose again" }
	}
	when CHECK_SCOPE { check_selected(h,q) }
	next.focused = p.body.focused
	p.body,p.file,p.identity = next,h,q
	p.pending.failed = false
	when CHECK_SCOPE {
		if check_reselection(h,q) { return "New selection. Receipt refused" }
	}
	return "Read only" if q.edit == 0 else "Ctrl+S saves"
}

// A v1 scene without previews has already withdrawn the previous
// grant. Never claim a retained edit route there.
legacy_file :: proc "contextless" (p: ^Pad) -> string {
	when CHECK_SCOPE {
		if p.file > 0 && rt.invoke(abi.SYS_ENDPOINT_INFO,p.file) != abi.CLOSED { rt.exit(41) }
	}
	release_file(p)
	q,h := rt.selected_file(&p.ui)
	if h == abi.DENIED { return "Access revoked" }
	if h <= 0 { return "Choose file again" }
	defer if p.file != h { rt.close(h) }
	if p.dirty || p.closing != 0 { return "Draft kept. Close before open" }
	info,rc := fs.stat(h)
	if rc != 0 || info.id != q.object || info.volume != q.volume || info.revision != q.revision ||
	   info.directory != 0 || info.durable != 1 || info.writable != q.edit { return "File changed. Choose again" }
	when CHECK_SCOPE { check_selected(h,q) }
	if info.length > len(p.body.bytes) { return "File larger than 256 bytes" }
	_,data,status := fs.rpc(h,{action=.Read,revision=q.revision},guard=h)
	if status != 0 || u64(len(data)) != info.length { return "Read failed. Choose again" }
	next := Window{open=true,focused=true}
	if edit(&next,.Insert,data) != .OK { return "Needs plain ASCII text" }
	next.focused = p.body.focused
	p.body,p.file,p.identity = next,h,q
	p.pending.failed = false
	return "Read only" if q.edit == 0 else "Ctrl+S saves"
}

// The app is serialized while its one guarded save is outstanding.
// Other windows and the trusted close action are independent. Never
// retry a commit with uncertain effects or silently change destinations.
save :: proc "contextless" (p: ^Pad) -> string {
	if p.file <= 0 { return "No write access. Draft kept" if p.dirty else "No edit access. F4 to open" }
	if p.identity.edit == 0 { return "Read only. File unchanged" }
	q := &p.identity
	s := fs.replacement(p.file,q.revision,text(&p.body),0)
	s.packet.action = .Begin_Save
	for {
		reply,_,rc := fs.rpc(p.file,s.packet,s.part,guard=p.file)
		when CHECK_SCOPE {
			if rc == 0 && s.packet.action == .Begin_Save { prior_save = reply }
		}
		if !fs.next_part(&s,reply,rc) { break }
	}
	h := &s.info
	if s.status == abi.NO_SPACE { return "Storage full. Draft kept" }
	if s.status == fs.CONFLICT { release_file(p); return "File changed. Draft kept" }
	if s.status != 0 || h.id != q.object || h.volume != q.volume || h.revision != q.revision+1 ||
	   h.directory != 0 || h.durable != 1 || h.length != u64(p.body.count) {
		release_file(p)
		return "Check file. Save unconfirmed"
	}
	when CHECK_SCOPE { check_saved(p.file,h^) }
	p.dirty,q.revision = false,h.revision
	return "Saved (durable)"
}
