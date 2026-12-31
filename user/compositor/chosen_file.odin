#+build freestanding
package compositor

import "os:abi"
import rt "os:native"
import "os:protocol"
import fs "os:storage"
import sel "os:selection"

// A pending choice is provisional and never usable by the application.
// Commit transfers a descendant only. Keep a revocation root on both
// sides of the desktop / controller boundary until retirement.
File_Picker :: struct {
	issuer, route, request, pending, offered, granted: int,
	size: u64,
	edit: u8,
	leaf,filter: sel.Name,
	row: u16,
	lease,worker,future: int,
	ticket: u64,
	create,restore,overflow,filled: bool,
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
		}
		if p.route > 0 { rt.close(p.route) }
		stop_picker(p)
		p.restore,p.overflow,p.filled = false,false,false
		drop_grant(&p.pending)
		drop_grant(&p.future)
		p.request,p.route,p.choice,p.leaf,p.filter,p.row = 0,0,{},{},{},0
	}

	// The local IPC path can fail before the provider sees a request.
	picker_route_error :: proc "contextless" (rc: int) -> int {
		return protocol.NO_ROUTE if rc == abi.NO_SPACE else rc
	}

	start_choice :: proc "contextless" (d: ^Grid_Desktop) -> int {
		a := &d.app
		p := &a.file
		cancel_choice(p)
		if p.issuer <= 0 || !a.shown || !protocol.window_access(a.state.requested,p.edit) { return abi.DENIED }
		q := protocol.Window_Choice{protocol.WINDOW_VERSION,p.edit,u8(p.create),a.state.id,a.state.scene,a.state.digest}
		packet := transmute([size_of(q)]u8)q
		p.lease = rt.mint_endpoint(protocol.PICKER_LIFE)
		if p.lease <= 0 { return picker_route_error(p.lease) }
		p.worker = rt.request(p.issuer,protocol.WINDOW_PICK,string(packet[:]),p.lease)
		if p.worker <= 0 { rc := p.worker; cancel_choice(p); return picker_route_error(rc) }
		p.choice = {version=protocol.WINDOW_VERSION,edit=p.edit,instance=a.state.id,epoch=a.state.scene}
		desktop_panel(d,.Loading,"Opening picker. Esc to cancel.")
		return 0
	}

	stop_picker :: proc "contextless" (p: ^File_Picker) {
		drop_grant(&p.lease)
		if p.worker > 0 { rt.close(p.worker) }
		p.worker = 0
	}

	attach_picker :: proc "contextless" (d: ^Grid_Desktop,n: int) {
		p := &d.app.file
		if n != 1 || p.worker <= 0 || p.route > 0 || !d.app.panel { rt.reply(abi.CANCELLED); return }
		p.route = rt.accept_endpoint(protocol.PICKER_STEP,abi.REPLY_HANDLE)
		rt.reply(0 if p.route > 0 else abi.NO_SPACE)
		if p.route <= 0 { choice_failure(d,picker_route_error(p.route)); return }
		choice_field(d)
	}

	choice_field :: proc "contextless" (d: ^Grid_Desktop) {
		p := &d.app.file
		desktop_panel(d,.Leaf,"New @projects/" if p.create else "Edit @projects/" if p.edit != 0 else "Read @projects/")
	}

	step_choice :: proc "contextless" (d: ^Grid_Desktop,op: protocol.Picker_Operation) {
		p := &d.app.file
		name := p.filter if op == .Browse else p.leaf
		q := protocol.Picker_Command{op,p.row,name.count,name.bytes}
		m := rt.message()
		m^ = {op=protocol.PICKER_STEP,length=size_of(q)}
		copy(m.bytes[:],(cast(^[size_of(q)]u8)&q)[:])
		p.request = rt.submit(p.route,abi.REPLY_HANDLE)
		if p.request <= 0 { choice_failure(d,picker_route_error(p.request)); return }
		desktop_panel(d,.Loading,"Listing files. Esc to cancel." if op == .Browse else "Checking file. Esc to cancel.")
	}

	choice_failure :: proc "contextless" (d: ^Grid_Desktop,rc: int) {
		p := &d.app.file
		restore := p.ticket != 0
		report_choice(d,rc if rc < 0 else abi.INVALID)
		cancel_choice(p)
		p.restore = restore
		label := "File lookup interrupted. Try again."
		if rc == abi.NOT_FOUND { label = "No such file in @projects. Esc back." }
		if rc == protocol.NO_CHILD { label = "Picker needs free memory or a task slot. Esc back." }
		if rc == protocol.NO_ROUTE { label = "Picker needs a free route. Finish a job. Esc back." }
		if rc == abi.NO_SPACE { label = "No file slot. Finish another operation." }
		if rc == fs.OFFLINE { label = "File service offline. Check storage. Esc back." }
		if rc == fs.CONFLICT { label = "File changed. Choose again." }
		if rc == fs.EXISTS { label = "File exists. Choose a new name. Esc back." }
		if rc == abi.DENIED { label = "File access denied. Esc back." }
		desktop_panel(d,.Notice,label)
	}

	complete_choice :: proc "contextless" (d: ^Grid_Desktop) {
		a := &d.app
		p := &a.file
		result,rc := rt.collect(p.request)
		if rc != 0 { rt.close(p.request) }
		p.request = 0
		value := result.value
		if rc != 0 || result.kind != .Replied { value = abi.CLOSED }
		if !a.panel || a.state.id != p.choice.instance || a.state.scene != p.choice.epoch {
			if value > 0 { rt.close(value) }
			cancel_choice(p)
			return
		}
		if p.pending > 0 {
			if value == 0 {
				h,data,ok := fs.decode(rt.message())
				v := protocol.Window_Preview{file=p.choice,version=protocol.PREVIEW_VERSION,length=p.size}
				if ok && h.action == .Read && h.revision == p.choice.revision && u64(len(data)) == min(p.size,fs.CHUNK) {
					if p.size <= len(v.bytes) { copy(v.bytes[:],transmute([]u8)data) }
					if apply_choice(d,true,&v) { select_app(d,false); return }
				}
			}
			choice_failure(d,value)
			return
		}
		if value == protocol.PICKER_ROW {
			m := rt.message()
			q: protocol.Picker_Command
			if m.length != size_of(q) { choice_failure(d,abi.INVALID); return }
			copy((cast(^[size_of(q)]u8)&q)[:],m.bytes[:m.length])
			if !sel.assign(&p.leaf,string(q.name[:q.length])) { choice_failure(d,abi.INVALID); return }
			p.row = q.row
			desktop_panel(d,.Browse,"000 Up/Dn Enter F  ")
			return
		}
		if value == protocol.PICKER_REVIEW {
			desktop_panel(d,.Confirm_File,"Enter new @projects/" if p.create else "Enter edit @projects/" if p.edit == 1 else "Enter read @projects/")
			return
		}
		if value <= 0 { choice_failure(d,value); return }
		if p.create && p.future == 0 {
			p.future = value
			desktop_panel(d,.Confirm_File,"Enter new @projects/")
			return
		}
		rt.close(p.route)
		p.route = 0
		stop_picker(p)
		h,_,ok := fs.decode(rt.message())
		if !ok || h.writable != p.choice.edit || h.directory != 0 || h.durable != 1 || h.volume == 0 ||
		   (h.action != .Prepare_Create || h.id != fs.PROJECTS+1 || h.revision != 0 if p.create else
		    h.action != .Open || h.id <= 5 || h.revision == 0) {
			rt.close(value)
			choice_failure(d,abi.INVALID)
			return
		}
		p.pending,p.size = value,h.length
		p.choice.volume,p.choice.object,p.choice.revision = h.volume,h.id,h.revision
		if !apply_choice(d,true) { choice_failure(d,abi.DENIED); return }
		if p.request <= 0 { select_app(d,false) }
	}

	// The scene holds both roots until pickup or decline. The desktop
	// keeps the corresponding ancestors until that result is known.
	settle_file :: proc "contextless" (d: ^Grid_Desktop) {
		p := &d.app.file
		if p.offered <= 0 && p.granted <= 0 { return }
		switch send_client(d,.File_Result) {
		case 1:
			if p.offered <= 0 { return }
			drop_grant(&p.granted)
			p.granted,p.offered = p.offered,0
		case 2:
			drop_grant(&p.offered)
		case 3:
			drop_grant(&p.offered)
			drop_grant(&p.granted)
		}
	}

	apply_choice :: proc "contextless" (d: ^Grid_Desktop,approve: bool,v: ^protocol.Window_Preview = nil) -> bool {
		a := &d.app
		p := &a.file
		if !a.shown || a.id == 0 { return false }
		q := protocol.Window_File{version=protocol.WINDOW_VERSION,instance=a.state.id,epoch=a.state.scene}
		h := 0
		if approve && p.create {
			if p.ticket == 0 || p.pending <= 0 || p.future <= 0 || report_choice(d,0) != 0 { return false }
			rt.close(p.pending)
			rt.close(p.future)
			p.pending,p.future = 0,0
			return true
		}
		if approve {
			if p.offered > 0 || p.pending <= 0 || p.choice.instance != q.instance || p.choice.epoch != q.epoch { return false }
			q,h = p.choice,p.pending
		}
		if v != nil {
			if !approve || v.file != q || report_choice(d,0) != 0 { return false }
			packet := (cast(^[size_of(v^)]u8)v)[:]
			if rt.request(d.source,SOURCE,string(packet),h) != 0 {
				// Revoke the staged name too. A cancellation between
				// messages can never turn a late preview into an offer.
				report_choice(d,abi.CANCELLED)
				return false
			}
			p.ticket = 0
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
		if r := active_choice(); r != nil { cancel_dialog(r,abi.CANCELLED) }
		if scene_app.grant <= 0 && scene_app.offered <= 0 && scene_app.selections.creator <= 0 { return }
		drop_creator()
		scene_app.selections.save = {}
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
		scene_app.selections.open = {}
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
		prev_file := q
		q.serial = e.document+1
		if preview {
			r := &scene_app.selections.open
			if r.state != .Picking || r.file != prev_file || r.length == 0 {
				rt.close(next)
				return abi.CANCELLED
			}
			v := &scene_app.preview
			copy((cast(^[size_of(v^)]u8)v)[:],m.bytes[:m.length])
			r.state,r.file = .Ready,q
			v.file,scene_app.offered,e.document = q,next,q.serial
			notify_client()
			return 0
		}
		dispose_offer()
		drop_creator()
		scene_app.selections.save = {}
		drop_grant(&scene_app.grant)
		prev^,scene_app.grant,e.document = q,next,q.serial
		notify_client()
		return 0
	}

	file_pickup :: proc "contextless" (m: ^abi.Message) {
		if m.length == size_of(protocol.Destination_Call) { destination_pickup(m); return }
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
