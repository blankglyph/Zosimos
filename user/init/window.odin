package init

import "os:abi"
import "os:catalog"
import fs "os:storage"
import "os:protocol"
import rt "os:native"

when abi.OFFLINE_KIT {
	// No terminal slot or ticket. The loader and the application run
	// sequentially, each with a real wait. A task access pins the exact
	// build even when the desktop or its controller has gone away.
	installed_window: struct {
		state: protocol.Instance,
		record: Command_Record,
		construction: Construction,
		wait: int,
		connected, document: bool,
	}

	notify_instance :: proc "contextless" (phase: protocol.Instance_Phase, reason := 0) {
		w := &installed_window
		w.state.phase,w.state.reason = phase,reason
		if rt.set_ready(protocol.WINDOW_FACTORY,true) != 0 { rt.exit(1) }
	}

	finish_instance :: proc "contextless" (reason: int) {
		w := &installed_window
		discard_load(&w.record)
		abort_build(&builds_in_use,w.state.id)
		w.record = {}
		if rt.revoke(protocol.WINDOW_CONNECT) != 0 || rt.set_ready(protocol.WINDOW_CONNECT,false) != 0 { rt.exit(1) }
		w.connected,w.document = false,false
		notify_instance(.Ended,reason)
	}

	abandon_window_load :: proc "contextless" () {
		w := &installed_window
		if w.state.phase == .Loading {
			discard_load(&w.record)
			notify_instance(.Retiring,abi.CANCELLED)
		} else if w.state.phase == .Prepared { finish_instance(abi.CANCELLED) }
	}

	lose_client_scene :: proc "contextless" () {
		w := &installed_window
		w.connected,w.document,w.state.scene = false,false,0
		if rt.set_ready(protocol.WINDOW_CONNECT,false) != 0 { rt.exit(1) }
	}

	collect_window :: proc "contextless" () {
		w := &installed_window
		result,rc := rt.wait(w.wait)
		if rc != 0 { rt.exit(1) }
		w.wait = 0
		if w.state.phase == .Retiring { finish_instance(w.state.reason); return }
		code := result.exit_code if result.kind == .Exited else protocol.LOAD_FAILED
		if w.state.phase == .Running {
			collect_builds()
			finish_instance(code)
			return
		}
		c := w.record.loading
		if code != 0 { finish_instance(code); return }
		b := build_for(&builds_in_use,w.state.id)
		if c == nil || !c.ready || b == nil || b.seal == 0 || b.access != 0 ||
		   !protocol.window_request(c.requested) { finish_instance(protocol.LOAD_FAILED); return }
		w.state.requested,w.state.digest = c.requested,b.digest
		notify_instance(.Prepared)
	}

	begin_window :: proc "contextless" (index: catalog.Index, r: ^protocol.Instance_Request) -> int {
		w := &installed_window
		if !client_grid || scene_service.wait <= 0 || !persistent { return protocol.NO_SURFACE }
		if w.state.phase != .Vacant && w.state.phase != .Ended { return abi.BUSY }
		key := string(r.selector[:r.length])
		if !protocol.valid_selector(key) || catalog.protected(key) { return abi.NOT_FOUND }
		if _,found := catalog.lookup(index,key); found { return abi.NOT_FOUND }
		if last_command == max(u64) { return protocol.NO_INSTANCE }
		// The worker wait is resident. Recheck the missing roots and
		// recovery allowance before securing the second child in map_installed.
		if !secure_construction() { return protocol.NO_ROUTE }
		last_command += 1
		w.record.row.id = last_command
		wait := start_loader(&w.record,&w.construction,len(commands),key)
		if wait <= 0 { w.record = {}; return wait }
		w.wait = wait
		w.state = {version=protocol.WINDOW_VERSION,id=last_command,phase=.Loading,
		           selector=r.selector,length=r.length}
		return 0
	}

	commit_window :: proc "contextless" () -> int {
		w := &installed_window
		c := w.record.loading
		b := build_for(&builds_in_use,w.state.id)
		if w.state.phase != .Prepared || c == nil || !c.ready || c.child <= 0 ||
		   b == nil || b.seal == 0 || b.access != 0 || b.digest != w.state.digest ||
		   c.requested != w.state.requested || !protocol.window_request(c.requested) ||
		   !protocol.executable_request(c.requested) || c.selector != w.state.selector ||
		   c.length != w.state.length { return abi.DENIED }
		if !secure_construction() { return protocol.NO_ROUTE }
		launch: abi.Payload
		n,ok := protocol.encode_launch(launch[:],string(c.selector[:c.length]),nil)
		if !ok { return abi.INVALID }
		if rt.revoke(protocol.LOAD_WINDOW) != 0 { rt.exit(1) }
		w.record.loading = nil
		child := start_image(c.child,c.layout.entry,"window",launch[:n],.Window,0,nil,0,&b.access,0)
		if child <= 0 { finish_instance(child); return child }
		w.wait = rt.invoke(abi.SYS_MAKE_WAIT,child)
		if w.wait <= 0 { rt.exit(1) }
		w.state.phase = .Running
		return 0
	}

	window_action :: proc "contextless" (index: catalog.Index, r: ^protocol.Instance_Request) -> int {
		w := &installed_window
		if r.version != protocol.WINDOW_VERSION { return abi.INVALID }
		if r.action == .Inspect { return 0 }
		if stopped != .None { return abi.CLOSED }
		if r.action == .Prepare { return begin_window(index,r) }
		if r.id == 0 || r.id != w.state.id { return abi.NOT_FOUND }
		#partial switch r.action {
		case .Cancel:
			if w.state.phase != .Loading && w.state.phase != .Prepared { return abi.BUSY }
			abandon_window_load()
			return 0
		case .Commit, .Attach:
			if scene_service.wait <= 0 || r.scene != scene_service.instance { return abi.CLOSED }
			if r.action == .Commit {
				if rc := commit_window(); rc != 0 { return rc }
			} else if w.state.phase != .Running { return abi.NOT_FOUND }
			w.state.scene = r.scene
			return rt.set_ready(protocol.WINDOW_CONNECT,!w.connected)
		case .Stop:
			if w.state.phase != .Running { return abi.NOT_FOUND }
			return stop_command(&w.record)
		}
		return abi.INVALID
	}

	client_endpoint :: proc "contextless" (m: ^abi.Message) -> int {
		w := &installed_window
		if w.state.phase != .Running || scene_service.wait <= 0 || stopped != .None ||
		   w.state.scene == 0 || w.state.scene != scene_service.instance { return abi.WOULD_BLOCK }
		if m.length != 2 || m.bytes[0] != protocol.WINDOW_VERSION || m.bytes[1] > 1 { return abi.INVALID }
		document := m.bytes[1] == 1
		if document && (w.document || w.state.requested == protocol.WINDOW_REQUEST) ||
		   !document && w.connected { return abi.DENIED }
		method := protocol.WINDOW_DOCUMENT if document else protocol.WINDOW_STREAM
		h := rt.invoke(abi.SYS_CONTROL_ENDPOINT,scene_service.wait,method,int(document))
		if h <= 0 { return h }
		if document { w.document = true }
		else {
			w.connected = true
			if rt.set_ready(protocol.WINDOW_CONNECT,false) != 0 { rt.exit(1) }
		}
		m^ = {length=12}
		copy(m.bytes[:8],(cast(^[8]u8)&w.state.id)[:])
		copy(m.bytes[8:12],(cast(^[4]u8)&w.state.requested)[:])
		return h
	}

	serve_window :: proc "contextless" (index: catalog.Index,m: ^abi.Message,offers: int) {
		w := &installed_window
		if offers != 0 { m^ = {}; rt.reply(abi.DENIED); return }
		if m.op == protocol.WINDOW_PICK {
			q: protocol.Window_Choice
			if m.length != size_of(q) { m^ = {}; rt.reply(abi.INVALID); return }
			copy((cast(^[size_of(q)]u8)&q)[:],m.bytes[:m.length])
			m^ = {}
			if stopped != .None || w.state.phase != .Running || !w.connected ||
			   q.version != protocol.WINDOW_VERSION || q.instance != w.state.id ||
			   q.digest != w.state.digest || !protocol.window_access(w.state.requested,q.edit) {
				rt.reply(abi.DENIED)
				return
			}
			provider := root_provider(fs.PROJECTS)
			if provider <= 0 { rt.reply(fs.OFFLINE); return }
			method := fs.PICK_EDIT if q.edit == 1 else fs.PICK_READ
			h := rt.invoke(abi.SYS_CONTROL_ENDPOINT,provider,method,1)
			if h > 0 { rt.reply(0,h) } else { rt.reply(h) }
			return
		}
		if m.op == protocol.WINDOW_CONNECT {
			h := client_endpoint(m)
			if h > 0 { rt.reply(0,h) } else { m^ = {}; rt.reply(h) }
			return
		}
		if m.op == protocol.LOAD_WINDOW {
			rc := map_installed(&w.record,m,offers)
			if rc == 0 && w.record.loading.ready {
				if build_object(abi.BUFFER_INIT,w.construction.child,protocol.CLIENT_PAGES) <= 0 { rc = protocol.NO_WRITER }
			}
			if rc != 0 { discard_load(&w.record) }
			m^ = {}
			rt.reply(rc)
			return
		}
		r: protocol.Instance_Request
		if m.length != size_of(r) { m^ = {}; rt.reply(abi.INVALID); return }
		copy((cast(^[size_of(r)]u8)&r)[:],m.bytes[:m.length])
		rc := window_action(index,&r)
		m^ = {}
		if rc == 0 {
			if rt.set_ready(protocol.WINDOW_FACTORY,false) != 0 { rt.exit(1) }
			state := w.state
			if route_limited { state.reason = protocol.NO_ROUTE }
			state.version,state.scene = protocol.WINDOW_VERSION,scene_service.instance
			m.length = size_of(state)
			copy(m.bytes[:],(cast(^[size_of(state)]u8)&state)[:])
		}
		rt.reply(rc)
	}
}
