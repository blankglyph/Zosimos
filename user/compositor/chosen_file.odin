#+build freestanding
package compositor

import "os:abi"
import rt "os:native"
import "os:protocol"
import fs "os:storage"

// A pending choice is provisional and never usable by the application.
// Commit transfers a descendant only. Keep a revocation root on both
// sides of the desktop / controller boundary until retirement.
File_Picker :: struct {
	issuer, route, request, pending, offered, granted: int,
	size: u64,
	edit: u8,
	leaf: [32]u8,
	length: u8,
	choice: protocol.Window_File,
}

when abi.OFFLINE_KIT {
	drop_grant :: proc "contextless" (h: ^int) {
		if h^ <= 0 { return }
		rc := rt.revoke_descendants(h^)
		require(rc == 0 || rc == abi.CLOSED)
		rt.close(h^)
		h^ = 0
	}

	cancel_choice :: proc "contextless" (p: ^File_Picker) {
		if p.request > 0 {
			res,rc := rt.collect(p.request,true)
			if rc != 0 { rt.close(p.request) }
			else if res.kind == .Replied && res.value > 0 { rt.close(res.value) }
			p.request = 0
			if p.route > 0 { rt.close(p.route) }
			p.route = 0
		}
		drop_grant(&p.pending)
		p.choice = {}
	}

	begin_choice :: proc "contextless" (d: ^Grid_Desktop, name: string) -> int {
		a := &d.app
		p := &a.file
		cancel_choice(p)
		if p.issuer <= 0 || !a.shown || !fs.valid_name(name) || len(name) > len(p.leaf) ||
		   !protocol.window_access(a.state.requested,p.edit) { return abi.DENIED }
		q := protocol.Window_Choice{protocol.WINDOW_VERSION,p.edit,a.state.id,a.state.digest}
		m := rt.message()
		m^ = {op=protocol.WINDOW_PICK,length=size_of(q)}
		copy(m.bytes[:],(cast(^[size_of(q)]u8)&q)[:])
		grant := rt.invoke(abi.SYS_CALL,p.issuer,0,abi.REPLY_HANDLE)
		if grant <= 0 { return grant }
		p.length = u8(copy(p.leaf[:],transmute([]u8)name))
		m^ = {op=fs.PICK_EDIT if p.edit == 1 else fs.PICK_READ}
		if !fs.encode(m,{action=.Open,writable=p.edit},name) { rt.close(grant); return abi.INVALID }
		p.choice = {version=protocol.WINDOW_VERSION,edit=p.edit,instance=a.state.id,epoch=a.state.scene}
		p.request = rt.submit(grant,abi.REPLY_HANDLE)
		if p.request <= 0 { rt.close(grant); return p.request }
		// Closing the exact endpoint cancels a still queued lookup.
		p.route = grant
		return 0
	}

	complete_choice :: proc "contextless" (d: ^Grid_Desktop) {
		a := &d.app
		p := &a.file
		result,rc := rt.collect(p.request)
		if rc != 0 { rt.close(p.request) }
		if p.pending > 0 {
			p.request = 0
			if a.panel && rc == 0 && result.kind == .Replied && result.value == 0 {
				h,data,ok := fs.decode(rt.message())
				v := protocol.Window_Preview{file=p.choice,version=protocol.PREVIEW_VERSION,length=p.size}
				if ok && h.action == .Read && h.revision == p.choice.revision &&
				   u64(len(data)) == min(p.size,fs.CHUNK) {
					if p.size <= len(v.bytes) { copy(v.bytes[:],transmute([]u8)data) }
					if apply_choice(d,true,&v) { select_app(d,false); return }
				}
			}
			cancel_choice(p)
			if a.panel { desktop_panel(d,.Notice,"Could not open. Previous file kept. Esc back.") }
			return
		}
		rt.close(p.route)
		p.request,p.route = 0,0
		value := result.value
		if rc != 0 || result.kind != .Replied || value <= 0 {
			if a.panel {
				label := fs.error_text(value)
				if rc != 0 || result.kind != .Replied { label = "File lookup interrupted. Try again." }
				if value == abi.NOT_FOUND { label = "No such file in @projects. Esc back." }
				if value == abi.NO_SPACE { label = "No file slot. Finish another operation." }
				desktop_panel(d,.Notice,label)
			}
			return
		}
		h,_,ok := fs.decode(rt.message())
		if !a.panel || a.state.id != p.choice.instance || a.state.scene != p.choice.epoch ||
		   !ok || h.action != .Open || h.writable != p.choice.edit || h.directory != 0 ||
		   h.durable != 1 || h.volume == 0 || h.id <= 5 || h.revision == 0 {
			rt.close(value)
			if a.panel { desktop_panel(d,.Notice,"File changed. Choose again.") }
			return
		}
		p.pending,p.size = value,h.length
		p.choice.volume,p.choice.object,p.choice.revision = h.volume,h.id,h.revision
		desktop_panel(d,.Confirm_File,"Enter edit @projects/" if p.edit == 1 else "Enter read @projects/")
	}

	// The scene holds both roots until pickup or decline. The desktop
	// keeps the corresponding ancestors until that result is known.
	settle_file :: proc "contextless" (d: ^Grid_Desktop) {
		p := &d.app.file
		if p.offered <= 0 { return }
		switch send_client(d,.File_Result) {
		case 1:
			drop_grant(&p.granted)
			p.granted,p.offered = p.offered,0
		case 2:
			drop_grant(&p.offered)
		}
	}

	apply_choice :: proc "contextless" (d: ^Grid_Desktop,approve: bool,v: ^protocol.Window_Preview = nil) -> bool {
		a := &d.app
		p := &a.file
		if !a.shown || a.id == 0 { return false }
		q := protocol.Window_File{version=protocol.WINDOW_VERSION,instance=a.state.id,epoch=a.state.scene}
		h := 0
		if approve {
			if p.offered > 0 || p.pending <= 0 || p.choice.instance != q.instance || p.choice.epoch != q.epoch { return false }
			q,h = p.choice,p.pending
		}
		if v != nil {
			if !approve || v.file != q { return false }
			packet := (cast(^[size_of(v^)]u8)v)[:]
			if rt.request(d.source,SOURCE,string(packet),h) != 0 { return false }
			p.offered,p.pending,p.choice = h,0,{}
			return true
		}
		bytes := transmute([size_of(q)]u8)q
		rc := rt.request(d.source,SOURCE,string(bytes[:]),h)
		if approve && rc == abi.WOULD_BLOCK {
			// Read only after review and from this very grant. Reuse
			// the lookup slot. The controller never waits for storage.
			m := rt.message()
			m^ = {}
			if rt.invoke(abi.SYS_ENDPOINT_INFO,h) != abi.REPLY_VALUE ||
			   !fs.encode(m,{action=.Read,revision=q.revision}) { return false }
			p.request = rt.submit(h,abi.REPLY_VALUE)
			if p.request <= 0 { return false }
			desktop_panel(d,.Loading,"Reading file. Esc to cancel.")
			return true
		}
		if rc != 0 { return false }
		drop_grant(&p.offered)
		drop_grant(&p.granted)
		p.granted,p.pending,p.choice = h,0,{}
		return true
	}

	// An incoming desktop has no predecessor's revocation root. Allocate
	// serials here for the whole scene lifetime, even across a takeover.
	withdraw_file :: proc "contextless" () {
		if scene_app.grant <= 0 && scene_app.offered <= 0 { return }
		dispose_offer()
		drop_grant(&scene_app.grant)
		q := &scene_app.file
		q.serial = scene_app.event.document
		if q.serial < max(u64) { q.serial += 1 }
		q.volume,q.object,q.revision = 0,0,0
		scene_app.event.document = q.serial
		notify_client()
	}

	dispose_offer :: proc "contextless" () {
		drop_grant(&scene_app.offered)
		scene_app.preview,scene_app.inspected = {},false
	}

	inspect_file :: proc "contextless" (c: protocol.Window_Call,m: ^abi.Message) -> int {
		a := &scene_app
		if !protocol.window_access(a.identity.requested,0) { return abi.DENIED }
		if c.action == .Preview && c.sequence == 0 && a.event.document == 0 {
			a.guarded = true
			m^ = {length=1,bytes={0=protocol.CHECKED_PICKUP}}
			return protocol.PREVIEW_VERSION
		}
		if !a.guarded || c.sequence == 0 || c.sequence != a.event.document { return abi.CANCELLED }
		if a.offered <= 0 { return abi.DENIED }
		if c.action == .Decline {
			dispose_offer()
			require(rt.set_ready(SOURCE,true) == 0)
			return 0
		}
		a.inspected = true
		m.length = size_of(a.preview)
		copy(m.bytes[:],(cast(^[size_of(a.preview)]u8)&a.preview)[:])
		return 0
	}

	change_file :: proc "contextless" (m: ^abi.Message,offers: int) -> int {
		q: protocol.Window_File
		copy((cast(^[size_of(q)]u8)&q)[:],m.bytes[:size_of(q)])
		preview := m.length == size_of(protocol.Window_Preview)
		if preview && (!scene_app.guarded || offers != 1 || m.bytes[size_of(q)] != protocol.PREVIEW_VERSION) { return abi.INVALID }
		prev := &scene_app.file
		e := &scene_app.event
		if q.version != protocol.WINDOW_VERSION || e.instance == 0 ||
		   q.instance != e.instance || q.epoch != e.epoch ||
		   q.serial != 0 || e.document == max(u64) || !protocol.window_access(scene_app.identity.requested,q.edit) { return abi.DENIED }
		next := 0
		if offers == 1 && q.volume != 0 && q.object > 5 && q.revision > 0 {
			if scene_app.offered > 0 || scene_app.lost { return abi.BUSY }
			if scene_app.guarded && !preview { return abi.WOULD_BLOCK }
			next = rt.accept_endpoint()
			if next <= 0 { return next }
			if rt.invoke(abi.SYS_ENDPOINT_INFO,next) != abi.REPLY_VALUE { rt.close(next); return abi.DENIED }
		} else if offers != 0 || q.volume != 0 || q.object != 0 || q.revision != 0 { return abi.INVALID }
		q.serial = e.document+1
		if preview {
			v := &scene_app.preview
			copy((cast(^[size_of(v^)]u8)v)[:],m.bytes[:m.length])
			v.file,scene_app.offered,e.document = q,next,q.serial
			notify_client()
			return 0
		}
		dispose_offer()
		drop_grant(&scene_app.grant)
		prev^,scene_app.grant,e.document = q,next,q.serial
		notify_client()
		return 0
	}

	file_pickup :: proc "contextless" (m: ^abi.Message) {
		q := &scene_app.file
		serial: u64
		if m.length == 8 { copy((cast(^[8]u8)&serial)[:],m.bytes[:8]) }
		m^ = {}
		if serial == 0 || serial != scene_app.event.document { rt.reply(abi.CANCELLED); return }
		if scene_app.offered > 0 {
			v := &scene_app.preview
			if serial != v.file.serial || !scene_app.inspected || scene_app.event.close != 0 ||
			   scene_app.lost { rt.reply(abi.CANCELLED); return }
			// Duplicate before retirement. A failed allocation cannot
			// strand the original. The reply slot is already reserved.
			h := rt.duplicate(scene_app.offered)
			if h <= 0 { rt.reply(h); return }
			// Acceptance is this nonblocking observation on the exact
			// approved method. A subsequent move affects the new file.
			// No storage call or allocation remains before handover.
			if !rt.ready(rt.wait_any([]int{h},0),h) {
				rt.close(h)
				dispose_offer()
				require(rt.set_ready(SOURCE,true) == 0)
				rt.reply(fs.CONFLICT)
				return
			}
			drop_grant(&scene_app.grant)
			q^,scene_app.grant,scene_app.offered = v.file,scene_app.offered,0
			dispose_offer()
			require(rt.set_ready(SOURCE,true) == 0)
			m.length = size_of(q^)
			copy(m.bytes[:],(cast(^[size_of(q^)]u8)q)[:])
			rt.reply(0,h)
			return
		}
		if serial != q.serial { rt.reply(abi.CANCELLED); return }
		if scene_app.grant <= 0 { rt.reply(abi.DENIED); return }
		h := rt.duplicate(scene_app.grant)
		if h <= 0 { rt.reply(h); return }
		m.length = size_of(q^)
		copy(m.bytes[:],(cast(^[size_of(q^)]u8)q)[:])
		rt.reply(0,h)
	}
}
