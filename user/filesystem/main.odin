package filesystem

import "os:abi"
import rt "os:native"
import fs "os:storage"
import "os:store"

volume: store.Volume
#assert(size_of(fs.Live_Builds) <= len(abi.Payload))
// The provider chooses one backend at startup. Disk mounts can use
// the RAM disk's otherwise idle address range for private checksums.
backing: struct #raw_union {
	ram: [224]store.Page,
	disk_checks: [store.MAX_BLOCKS]u64,
}
ram_checks: [len(backing.ram)]u64
Binding :: struct {
	root: int,
	method: u64,
	session: store.Session,
	group: u64,
	role: enum { Access, Controller, Revoker, Picker, Selected, Destination, Awaiting },
	leaf: [255]u8,
	create: bool,
	partner: u64,
	length: u8,
}
bindings: [24]Binding
#assert(len(bindings)+1 <= abi.HANDLE_COUNT) // selected methods and the power barrier
serial: u64 = 0x100000000
temporary: bool

ram_io :: proc "contextless" (_: rawptr, op: store.Operation, block: u64, p: ^store.Page) -> bool {
	switch op {
	case .Write: backing.ram[block] = p^
	case .Read: p^=backing.ram[block]
	case .Flush:
	}
	return true
}

when #config(OPERATION_TEST, false) {
	selected_command :: proc "contextless" (s: ^store.Session) -> string {
		if s.kind == .Document && s.boundary != 0 {
			for &r in volume.registrations {
				if r.id == s.boundary { return string(r.build.command[:r.build.length]) }
			}
		}
		return ""
	}

	// Pause individual requests before and after the publication boundary.
	lookup_delayed, delay_stat, stat_delayed, delay_list: bool
	delay_operation :: proc "contextless" (action: fs.Action, data: string) {
		if action == .Open && data == "startup" && !stat_delayed { delay_stat = true }
		if action == .Open && data == "complete" { delay_list = true }
		if action == .Open && data == "slow" && !lookup_delayed { lookup_delayed = true }
		else if action == .Stat && delay_stat { delay_stat, stat_delayed = false, true }
		else if action == .List && delay_list { delay_list = false }
		else if !(action == .Write && data == "staging" || action == .Commit && data == "uncertain") { return }
		end := rt.monotonic_ns() + 8_000_000_000
		for rt.monotonic_ns() < end { rt.invoke(abi.SYS_SLEEP_TICK) }
	}
}

// Called while servicing one request. Init inspects only its own records.
// Cleanup must include preparations. A restore prompt describes started
// applications only. This call overwrites the incoming request packet.
snapshot_builds :: proc "contextless" (live: ^fs.Live_Builds, started_only := false) -> bool {
	req := rt.message()
	req^ = {op=fs.LIVE_BUILDS, length=1}
	req.bytes[0] = fs.VERSION
	if started_only { req.length, req.bytes[1] = 2, 1 }
	if rt.invoke(abi.SYS_CALL, rt.handle("live"), 0, abi.REPLY_VALUE) != 0 ||
	   req.length != size_of(fs.Live_Builds) { return false }
	copy((cast(^[size_of(fs.Live_Builds)]u8)live)[:], req.bytes[:size_of(fs.Live_Builds)])
	return true
}

// A Session contains an entire page. Keep the application factories'
// result buffers off the ordinary directory and save call paths.
application_session :: #force_no_inline proc "contextless" (out, session: ^store.Session, h: fs.Header, data: string) -> (^fs.Registration, u64, int) {
	previous: ^fs.Registration
	running: u64
	rc := 0
	if session.kind == .Stage_Root {
		out^, rc = store.prepare_stage(&volume, session, h, data)
	} else if session.kind == .Load_Root {
		out^, rc = store.select_command(&volume, session, h, data)
	} else if h.action == .Select_Previous {
		out^, previous, rc = store.select_previous(&volume, session, h, data)
		if rc == 0 {
			live: fs.Live_Builds
			if !snapshot_builds(&live, started_only=true) { rc = fs.OFFLINE }
			else { running, rc = store.running_pair(previous, &live) }
			if rc != 0 { store.release(&volume, out) }
		}
	} else {
		out^, rc = store.prepare_registry(&volume, session, h, data)
	}
	return previous, running, rc
}

serve :: proc "contextless" (source: ^Binding, m: ^abi.Message) -> (int, int) {
	session := &source.session
	if volume.offline { return fs.OFFLINE, 0 }
	h, data, ok := fs.decode(m)
	when #config(FAULT_TEST, false) {
		if h.action == .Recover_Save {
			// Make the reconciliation interval long enough for a real edit.
			end := rt.monotonic_ns()+1_600_000_000
			for rt.monotonic_ns() < end { rt.invoke(abi.SYS_SLEEP_TICK) }
		}
		if temporary && data == "#slow" {
			for _ in 0..<50 { rt.invoke(abi.SYS_SLEEP_TICK) }
		}
		if temporary && data == "#fault" ||
		   volume.device.durable && h.action == .Open && data == "#diskfault" {
			rt.startup().version = 0 // Fault the selected diagnostic provider.
		}
	}
	if !ok { return abi.INVALID, 0 }
	when #config(OPERATION_TEST, false) {
		// Hold a later packet of a selected test document. Another
		// terminal can queue a real replacement or cancel the checker.
		if h.action == .Write && h.offset == fs.CHUNK && session.kind == .Stage {
			end := rt.monotonic_ns()+3_000_000_000
			for rt.monotonic_ns() < end { rt.invoke(abi.SYS_SLEEP_TICK) }
		}
		// Lose an accepted read with an inert child already under construction.
		if h.action == .Read && h.offset == 8192 && volume.attempt == 0 && selected_command(session) == "lost" {
			rt.exit(1)
		}
		if h.action == .Read && h.offset == 4096 && selected_command(session) == "paused" {
			end := rt.monotonic_ns()+6_000_000_000
			for rt.monotonic_ns() < end { rt.invoke(abi.SYS_SLEEP_TICK) }
		}
		if h.action == .Read && h.offset == fs.CHUNK && session.kind == .Document {
			i := store.by_id(&volume.files, session.id)
			if i >= 0 && store.name(&volume.files[i]) == "paused.pkg" {
				end := rt.monotonic_ns()+3_000_000_000
				for rt.monotonic_ns() < end { rt.invoke(abi.SYS_SLEEP_TICK) }
			}
		}
		delay_operation(h.action, store.name(&session.staged) if session.kind == .Pending_Create else data)
	}
	when abi.OFFLINE_KIT {
		if source.role == .Awaiting { return abi.DENIED,0 }
		if source.role == .Destination { return destination_part(source,m,h,data) }
		if source.role == .Picker {
			if !volume.device.durable { return abi.DENIED,0 }
			if h.action != .List {
				action := fs.Action.Prepare_Create if source.create else fs.Action.Open
				if h != (fs.Header{version=fs.VERSION,action=action,writable=u8(session.write),revision=h.revision}) ||
				   !fs.valid_name(data) || session.write && volume.read_only { return abi.DENIED,0 }
				if h.revision != 0 {
					// A listed row never follows a change of directory generation.
					i := store.by_id(&volume.files,session.id)
					if i < 0 || volume.files[i].revision != h.revision { return fs.CONFLICT,0 }
					h.revision = 0
				}
			}
		}
		if source.role == .Selected && h.action != .Discard {
			if !selection_live(source) { return fs.CONFLICT,0 }
			if h.action == .Recover_Save {
				if data != "" { return abi.INVALID,0 }
				if source.create && h.revision == 0 {
					if rc := store.check_created_save(&volume,session,&h); rc != 0 { return rc,0 }
				} else if rc := store.check_selected_save(&volume,session,&h); rc != 0 { return rc,0 }
				if !fs.encode(m,h) { return abi.INVALID,0 }
				return 0,0
			}
			if source.create && session.kind == .Document { return abi.DENIED,0 }
			if h.action != .Stat && h.action != .Read && h.action != .Begin_Save &&
			   h.action != .Write && h.action != .Commit { return abi.DENIED,0 }
		}
	}
	if source.role == .Revoker {
		if h != (fs.Header{version=fs.VERSION, action=.Withdraw}) || len(data) != 0 { return abi.DENIED, 0 }
		withdraw(source.group)
		return 0, 0
	}
	if source.role == .Controller && h.action != .View && h.action != .Revoker { return abi.DENIED, 0 }
	if h.action == .Scope && source.group != 0 ||
	   h.action == .Revoker && source.role != .Controller || h.action == .Withdraw { return abi.DENIED, 0 }
	if session.kind == .Stage_Root && h.action != .Prepare_Stage { return abi.DENIED, 0 }
	registry := session.kind == .Install_Root || session.kind == .Registry_Root || session.kind == .Uninstall_Root
	if registry && h.action != .Prepare_Install && h.action != .Prepare_Uninstall && h.action != .Inventory &&
	   h.action != .Prune_Access && h.action != .Select_Previous { return abi.DENIED, 0 }
	if session.kind == .Load_Root && h.action != .Select_Command { return abi.DENIED, 0 }
	if session.kind != .Collection && session.kind != .Stage_Root && session.kind != .Load_Root && !registry {
		live: fs.Live_Builds
		if session.kind == .Pruner && h.action == .Prune || session.kind == .Ready_Uninstall && h.action == .Uninstall {
			if !snapshot_builds(&live) { return fs.OFFLINE, 0 }
		}
		out, rc := store.request(&volume, session, &h, data, &live)
		if rc != 0 { return rc, 0 }
		when #config(FAULT_TEST, false) {
			// Exercise a lost acknowledgement after both barriers.
			if volume.device.durable && (h.action == .Commit && (h.token == 991 || h.token & fs.SAVE_TOKEN != 0 && volume.attempt == 0) || h.action == .Register || h.action == .Uninstall) {
				rt.startup().version = 0
			}
		}
		if source.role == .Selected {
			if h.action == .Commit {
				session.epoch = h.revision
				if source.create { activate_destination(source) }
			}
			// The application already has the authorized name. Keep the
			// value-only receipt format also for creation.
			if h.action == .Begin_Save { out = "" }
		}
		if !fs.encode(m, h, out) { return abi.INVALID, 0 }
		when #config(OPERATION_TEST, false) {
			// Alter only the bytes in transit after a valid mount and plan.
			if h.action == .Read && h.offset == 4096 && selected_command(session) == "tamper" && len(out) > 0 {
				m.bytes[m.length-1] ~= 1
			}
		}
		return 0, 0
	}
	if serial == max(u64) { return abi.NO_SPACE, 0 }
	for &b in bindings {
		if b.root != 0 { continue }
		serial += 1
		// Mint distinct methods even for two groups on the same object.
		// The controller never goes to a recipient. A view inherits rights
		// through the same validation as an ordinary directory view.
		next := Binding{method=serial, group=source.group}
		if h.action == .Scope {
			next.role, next.group = .Controller, serial
			h.action = .View
		} else if h.action == .Revoker {
			next.role = .Revoker
		}
		collection := source.role == .Picker && source.create && h.action == .Prepare_Create ||
		              h.action == .Directory || h.action == .Make || h.action == .View || h.action == .Ascend
		root := rt.mint_endpoint(serial, collection)
		if root < 0 { return root, 0 }
		// Reserve both handles before committing any change.
		offer := rt.duplicate(root)
		if offer < 0 {
			rt.close(root)
			return offer, 0
		}
		rc := 0
		previous: ^fs.Registration
		running: u64
		if registry || session.kind == .Stage_Root || session.kind == .Load_Root {
			previous, running, rc = application_session(&next.session, session, h, data)
		} else if next.role == .Revoker {
			if h != (fs.Header{version=fs.VERSION, action=.Revoker}) || data != "" { rc = abi.INVALID }
		} else {
			next.session, rc = store.child(&volume, session, h, data)
		}
		if rc != 0 {
			rt.close(offer)
			rt.close(root)
			return rc, 0
		}
		next.root = root
		b = next
		// data borrows the request packet. Save the bytes before reuse.
		if source.role == .Picker && h.action != .List {
			b.role,b.create = .Selected,source.create
			b.length = u8(copy(b.leaf[:],transmute([]u8)data))
		}
		m^={}
		if b.role == .Selected {
			reply := fs.Header{action=h.action,volume=volume.device.id,durable=1,writable=h.writable,id=b.session.id}
			if b.create {
				b.role = .Destination
				b.session.epoch = 1
			} else {
				store.describe(&volume,&volume.files[store.by_id(&volume.files,b.session.id)],&reply)
				b.session.epoch,reply.writable = reply.revision,u8(b.session.write)
			}
			if rt.set_ready(b.method,true) != 0 {
				rt.close(offer)
				release_binding(&b)
				return abi.NO_SPACE,0
			}
			fs.encode(m,reply)
		} else if previous != nil {
			fs.encode(m, {action=.Select_Previous, offset=running}, fs.registration_bytes(previous))
		} else if h.action == .Recover_Save {
			reply := fs.Header{action=.Recover_Save, volume=volume.device.id, durable=1, writable=1}
			if b.session.kind == .Document {
				store.describe(&volume, &volume.files[store.by_id(&volume.files, b.session.id)], &reply)
			}
			fs.encode(m, reply)
		}
		return 0, offer
	}
	return abi.NO_SPACE, 0
}

selected_index :: proc "contextless" (b: ^Binding) -> int {
	i := store.by_id(&volume.files,b.session.id)
	if i < 0 || volume.files[i].parent != fs.PROJECTS+1 || volume.files[i].directory != 0 ||
	   volume.files[i].revision != b.session.epoch ||
	   store.name(&volume.files[i]) != string(b.leaf[:b.length]) { return -1 }
	return i
}

selection_live :: proc "contextless" (b: ^Binding) -> bool {
	if b.session.epoch == 0 || volume.offline || volume.read_only && (b.session.write || b.create) { return false }
	if b.create && b.session.kind == .Pending_Create {
		return b.session.id == fs.PROJECTS+1 && store.find(&volume.files,b.session.id,string(b.leaf[:b.length])) < 0
	}
	i := selected_index(b)
	return i >= 0 && !volume.damaged[i]
}

// Each selected method is unique and carries an immutable mode. Publish
// invalidation before acknowledging a change or serving another request.
// No later rename back can renew the old method. A successful save through
// this selection already advanced its own epoch in serve.
check_selections :: proc "contextless" () {
	for &b in bindings {
		if b.role != .Selected && b.role != .Destination || b.session.epoch == 0 { continue }
		if selection_live(&b) { continue }
		b.session.epoch = 0
		if rt.set_ready(b.method,false) != 0 { rt.exit(2) }
	}
}

release_binding :: proc "contextless" (b: ^Binding) {
	if (b.role == .Selected || b.role == .Destination) && rt.set_ready(b.method,false) != 0 { rt.exit(2) }
	store.release(&volume, &b.session)
	if rt.close(b.root) != 0 { rt.exit(2) }
	b^ = {}
}

// The server accepts one request at a time, including nested disk calls.
// All earlier opens have published their membership before we get here.
// Revoke queued calls and copies before replying on the accepted request.
withdraw :: proc "contextless" (group: u64) {
	if group == 0 { rt.exit(2) }
	for &b in bindings {
		if b.group != group { continue }
		if rt.revoke(b.method) != 0 { rt.exit(2) }
		release_binding(&b)
	}
}

binding_for :: proc "contextless" (method: u64) -> ^Binding {
	for &b in bindings {
		if b.root != 0 && b.method == method { return &b }
	}
	return nil
}

// Only Move accepts an offer. It must come back to this provider. No
// caller-supplied volume, method or object number can stand in for it.
move :: proc "contextless" (m: ^abi.Message) -> int {
	h, data, ok := fs.decode(m)
	if !ok || h != (fs.Header{version=fs.VERSION, action=.Move}) || data != "" { return abi.INVALID }
	source := binding_for(m.op)
	if source == nil || source.role != .Access || source.session.kind != .Move_Source { return abi.DENIED }
	method, rc := rt.accept_local(abi.REPLY_VALUE)
	if rc != 0 { return abi.DENIED }
	target := binding_for(method)
	if target == nil || target.role != .Access { return abi.DENIED }
	return store.move(&volume, &source.session, &target.session)
}

dispatch :: proc "contextless" (m: ^abi.Message, count: int) -> (int, int) {
	if barrier > 0 { return abi.BUSY, 0 }
	if m.op == fs.QUIESCE && count == 0 { return quiesce(m) }
	if count == 1 { return move(m), 0 }
	if count != 0 { return abi.INVALID, 0 }
	// Each binding contains a full page. Share one root scratch binding
	// across the mutually exclusive routes on the 16-page task stack.
	root: Binding
	when abi.OFFLINE_KIT {
		if !temporary && (m.op == fs.PICK_READ || m.op == fs.PICK_EDIT || m.op == fs.PICK_CREATE) {
			root.role,root.create = .Picker,m.op == fs.PICK_CREATE
			root.session = {kind=.Collection,id=fs.PROJECTS+1,write=m.op != fs.PICK_READ}
			return serve(&root,m)
		}
	}
	if m.op >= fs.ROOT && m.op <= fs.TEMP && (m.op == fs.TEMP) == temporary {
		root.session.kind, root.session.write = .Collection, true
		root.session.id = 1 if temporary else m.op-fs.ROOT+1
	} else if !temporary && m.op == fs.STAGE_ROOT {
		root.session.kind = .Stage_Root
	} else if !temporary && m.op == fs.INSTALL_ROOT {
		root.session.kind = .Install_Root
	} else if !temporary && m.op == fs.LOAD_ROOT {
		root.session.kind = .Load_Root
	} else if !temporary && m.op == fs.UNINSTALL_ROOT {
		root.session.kind = .Uninstall_Root
	} else if !temporary && m.op == fs.REGISTRY_ROOT {
		root.session.kind = .Registry_Root
	} else if b := binding_for(m.op); b != nil { return serve(b, m) }
	else { return abi.DENIED, 0 }
	return serve(&root, m)
}

@(export)
user_main :: proc "c" () -> ! {
	temporary = rt.program() == "temporary"
	d := store.Device{io = ram_io, blocks = len(backing.ram), id = 2 if temporary else 1, checkpoints = ram_checks[:]}
	if rt.program() == "persistent" {
		if !mount_disk() { volume.offline = true }
	} else if store.format(&volume, d) != 0 { rt.exit(1) }
	when #config(POWER_STALL, 0) != 0 {
		if temporary {
			when #config(POWER_STALL, 0) == 2 {
				if rt.receive().op != fs.QUIESCE { rt.exit(1) }
			}
			for { rt.invoke(abi.SYS_SLEEP_TICK) }
		}
	}
	for {
		roots: [len(bindings)+1]int
		n := 0
		if barrier > 0 { roots[0] = barrier; n = 1 }
		for &b in bindings {
			if b.root > 0 {
				roots[n] = b.root
				n += 1
			}
		}
		events := rt.wait_any([]int{abi.SELF}, abi.FOREVER, roots[:n])
		if events < 0 { rt.exit(2) }
		if barrier > 0 && rt.ready(events, barrier) {
			if rt.set_ready(fs.QUIESCE, false) != 0 || rt.close(barrier) != 0 { rt.exit(2) }
			barrier = 0
		}
		for &b in bindings {
			if b.root > 0 && rt.ready(events, b.root) {
				release_binding(&b)
			}
		}
		if !rt.ready(events, abi.SELF) { continue }
		m, count := rt.receive_offers(poll = true)
		if m == nil { continue }
		// Nested block RPCs overwrite the IPC page. Keep a private copy.
		req := m^
		previous := volume.root.generation
		rc, offer := dispatch(&req, count)
		when abi.OFFLINE_KIT {
			if volume.root.generation != previous || volume.offline || volume.read_only { check_selections() }
		}
		if rc == 0 { m^=req } else { m^={} }
		rt.reply(rc, offer)
		// Once publication is uncertain only a fresh mount may allocate.
		if rc == fs.UNCERTAIN { rt.exit(3) }
	}
}
