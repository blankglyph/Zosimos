#+build freestanding
package compositor

import "os:abi"
import rt "os:native"
import "os:protocol"
import term "os:terminal"

// Both endpoints of the private snapshot transfer agree on the type
// when launched. The paragraph budget is independent of window size.
init_text :: proc "contextless" (doc: ^term.Text_Buffer) {
	storage: rt.Args
	args := rt.args(&storage)
	if len(args) == 0 {
		doc.columns, doc.rows = term.dimensions({WIDTH,HEIGHT})
		return
	}
	require(len(args) == 1 && args[0] == "flow")
	doc.layout, doc.rows = .Flow, 16
}

// The session never waits on a window. One supervisor receives the control
// grant and delegates separate read/write routes to the shell. A view can
// read a snapshot but cannot call the shell methods or bind an input source.
register_terminal :: proc "contextless" () {
	require(rt.handle(protocol.INPUT) == abi.NOT_FOUND && rt.handle(protocol.LAUNCHER) == abi.NOT_FOUND)
	require(rt.handle("screen") == abi.NOT_FOUND && rt.startup().display == {})
	ready := rt.handle("ready")
	offers := [?]int{rt.mint_endpoint(CONTROL), rt.mint_endpoint(protocol.READ),
	                 rt.mint_endpoint(protocol.WRITE), rt.mint_endpoint(SCREEN_READ),
	                 rt.mint_endpoint(protocol.TERMINAL_EDIT), rt.mint_endpoint(protocol.TERMINAL_INFO)}
	for h, i in offers {
		require(h > 0)
		rt.handle_list()[i] = u64(h)
	}
	rt.message()^ = abi.Message{op=REGISTER}
	require(rt.invoke(abi.SYS_CALL, ready, len(offers), abi.REPLY_VALUE) == 0)
	for h in offers { rt.close(h) }
	rt.close(ready)
}

Session :: struct {
	sizes: Grid_Sizes,
	doc: term.Text_Buffer,
	input: term.Queue,
	frozen: term.Screen_Transfer,
	keys, status, log: int,
	log_method: u64,
	route: protocol.Input_Route,
	generation: u64,
	pointer, mapping, sequence: u64,
	receipt: u64,
	packet: Reader_Packet,
	position: u32,
	track: Track_Gesture,
	active: bool,
	prompt_announced: bool,
	window: View_Record,
	job: Foreground,
}

suspend_input :: proc "contextless" (s: ^Session) {
	s.active = false
	s.receipt = 0
	s.input = {}
}

unbind_keys :: proc "contextless" (s: ^Session) {
	when BIND_TEST { check_old_binding(s) }
	suspend_input(s)
	if s.keys > 0 { rt.close(s.keys) }
	if s.status > 0 { rt.close(s.status) }
	s.keys, s.status, s.generation = 0, 0, 0
	s.pointer, s.mapping, s.sequence = 0,0,0
	s.packet.count, s.position = 0,0
	s.track = {}
	s.prompt_announced = false
	when BOOT_GRID {
		if s.job.target > 0 { rt.close(s.job.target) }
		s.job.target = 0
		require(rt.set_ready(protocol.SESSION_INPUT, true) == 0)
	}
}

// Inspect the startup set before issuing even a status request. Replacement
// must use the same methods even after an intervening disconnect.
startup_route :: proc "contextless" (keys, status, target: int) -> protocol.Input_Route {
	methods: [3]u64
	for h, i in ([3]int{keys, status, target}) {
		require(rt.invoke(abi.SYS_ENDPOINT_INFO, h) == abi.REPLY_VALUE)
		methods[i] = rt.message().op
	}
	route := protocol.Input_Route{methods[0], methods[1], methods[2]}
	require(protocol.valid_input_route(route))
	return route
}

// Startup and replacement both require a current snapshot. A new set of
// grants cannot resume a surviving reader on the previous device stream.
bind_session_input :: proc "contextless" (s: ^Session, keys, status, target: int, replacement := false) -> int {
	s.keys, s.status, s.job.target = keys, status, target
	if replacement {
		action := protocol.Input_Target.Recover if reading(&s.job.stack) else protocol.Input_Target.Pause
		if rc := set_target(s, action); rc != 0 { unbind_keys(s); return rc }
	}
	sync_input(s)
	if s.status <= 0 { return abi.CLOSED }
	require(rt.set_ready(protocol.SESSION_INPUT, false) == 0)
	return 0
}

// The issuer vouches for a single target. Validate each offered method
// and reply kind before using any of them. A partial set grants no input.
replace_session_input :: proc "contextless" (s: ^Session, m: ^abi.Message, offers: int) -> int {
	when BIND_TEST {
		if m.length == 8 && string(m.bytes[:8]) == "pressure" && offers == 0 {
			require(s.status == 0 && s.keys == 0 && s.job.target == 0 && !s.active && s.input.count == 0)
			press_binding = true
			free_handles(true)
			return 0
		}
	}
	methods := [?]u64{s.route.read, s.route.status, s.route.target}
	provider := m.bytes[0] == protocol.SESSION_INPUT_FRESH
	if m.length != 1 || (!provider && (!INPUT_STATUS_TEST || m.bytes[0] != protocol.SESSION_INPUT_VERSION)) || offers != len(methods) {
		return abi.INVALID
	}
	if s.status > 0 { return abi.BUSY }
	fresh: [len(methods)]int
	for method, i in methods {
		h := rt.accept_endpoint(method, abi.REPLY_VALUE)
		if h < 0 {
			for old in fresh[:i] { rt.close(old) }
			when BIND_TEST { if press_binding { pressure_result(s, i, h) } }
			return h
		}
		fresh[i] = h
	}
	if provider {
		// The provider is waiting for this reply. Its first published
		// status, observed by wait_session, is the earliest possible input.
		suspend_input(s)
		s.keys, s.status, s.job.target = fresh[0], fresh[1], fresh[2]
		when BIND_TEST { require(!press_binding && s.generation == 0 && !s.active); copy_binding(s) }
		// Rebinding a device cannot acknowledge a foreground loss.
		// Only the replacement job's first read consumes that state.
		require(rt.set_ready(protocol.SESSION_INPUT, false) == 0)
		return int(reading(&s.job.stack))
	}
	return bind_session_input(s, fresh[0], fresh[1], fresh[2], replacement=true)
}

when SERVICE_TEST { old_supervisor: int }

session_control :: proc "contextless" (s: ^Session, m: ^abi.Message, offers: int) -> int {
	when SERVICE_TEST {
		if offers == 1 && m.length == 1 && m.bytes[0] == '!' {
			takeover := old_supervisor > 0
			if takeover {
				require(rt.invoke(abi.SYS_ENDPOINT_INFO, old_supervisor) == abi.CLOSED)
				require(rt.close(old_supervisor) == 0)
			}
			old_supervisor = rt.accept_endpoint()
			require(old_supervisor > 0 && rt.invoke(abi.SYS_ENDPOINT_INFO, old_supervisor) == abi.REPLY_HANDLE)
			require(rt.message().op == protocol.REPLACE_INPUT || rt.message().op == protocol.REPLACE_SCENE)
			return int(takeover)
		}
	}
	when BOOT_GRID {
		if offers != 0 || m.length != 1 || m.bytes[0] == '+' { return abi.DENIED }
	}
	if offers == 1 && m.length == 0 {
		if s.keys > 0 && rt.invoke(abi.SYS_ENDPOINT_INFO, s.keys) != abi.CLOSED { return abi.BUSY }
		fresh := rt.accept_endpoint(KEYS, abi.REPLY_VALUE)
		if fresh < 0 { return fresh }
		unbind_keys(s)
		s.keys = fresh
		return 0
	}
	if offers != 0 || m.length != 1 { return abi.INVALID }
	switch m.bytes[0] {
	case '-': suspend_input(s)
	case 'v': return int(s.window.state)
	case 'c':
		// Commit detachment without interrupting an in-flight snapshot.
		// The supervisor retires the reader's branch after collection.
		suspend_input(s)
		s.window.state = .Closed
	case 'd':
		// Leave a failed slot failed until a manual retry has actually
		// displayed its full first frame, even if the desktop dies.
		if s.window.state != .Failed { s.window.state = .Open }
		s.frozen.header.first = u16(s.frozen.header.rows)
	case 'f':
		suspend_input(s)
		s.frozen.header.first = u16(s.frozen.header.rows)
		return int(view_failed(&s.window))
	case 'a':
		if s.window.state != .Failed { return abi.INVALID }
		s.window.state = .Open
	case '+':
		if s.keys == 0 { return abi.CLOSED }
		s.active = true
	case: return abi.INVALID
	}
	return 0
}

// The optional diagnostic still gets synthetic events from its scene.
receive_key :: proc "contextless" (s: ^Session) {
	rc := rt.request(s.keys, KEYS, "")
	if rc == abi.CLOSED { unbind_keys(s); return }
	if rc == abi.WOULD_BLOCK { return }
	require(rc == 0 && rt.message().length == size_of(Key_Event))
	event: Key_Event
	copy((cast(^[size_of(event)]u8)&event)[:], rt.message().bytes[:size_of(event)])
	if event.kind == .Cancel { s.input = {}; return }
	if s.active && (event.kind == .Press || event.kind == .Repeat) {
		term.push(&s.input, event.key)
	}
}

// The input service is the only possible writer of the status snapshot.
// A generation transition also invalidates bytes already pulled locally.
sync_input :: proc "contextless" (s: ^Session) {
	status: protocol.Input_Status
	when abi.OFFLINE_KIT {
		both: Reader_Status
		rc := rt.request(s.status,s.route.status,READER_STATUS)
		if rc != 0 || rt.message().length != size_of(both) { unbind_keys(s); return }
		copy((cast(^[size_of(both)]u8)&both)[:],rt.message().bytes[:size_of(both)])
		if (both.pointer.generation == 0) != (both.pointer.layout == 0) { unbind_keys(s); return }
		if s.pointer != both.pointer.generation || s.mapping != both.pointer.layout { s.track = {} }
		status, s.pointer, s.mapping = both.keys, both.pointer.generation, both.pointer.layout
	} else {
		rc := rt.request(s.status, s.route.status, "")
		if rc != 0 || rt.message().length != size_of(status) { unbind_keys(s); return }
		copy((cast(^[size_of(status)]u8)&status)[:], rt.message().bytes[:size_of(status)])
	}
	if status.generation == 0 || status.generation < s.generation ||
	   status.cancel > 1 || status.active > 1 || status.lost > 1 || (status.active == 1 && status.lost == 1) {
		unbind_keys(s)
		return
	}
	if status.generation != s.generation || status.active != 1 || status.lost != 0 { suspend_input(s) }
	s.generation = status.generation
	s.active = status.active == 1
	if status.lost == 0 && status.cancel == 1 && s.job.command != 0 {
		when #config(SESSION_TEST, false) { rt.exit(74) }
		packet := protocol.command_id(s.job.command)
		rt.request(s.job.cancel, s.job.cancel_method, string(packet[:]))
	}
}

// A snapshot can already be obsolete when its reply arrives. Never deliver
// from the observation that led to a status read. Wait for a fresh check
// of both grants, even if the returned generation and focus look unchanged.
input_current :: proc "contextless" (s: ^Session, events: ^rt.Events, include_pointer := false) -> bool {
	if s.status <= 0 || s.keys <= 0 { return false }
	if rt.is_closed(events, s.status) || rt.is_closed(events, s.keys) {
		unbind_keys(s)
		return false
	}
	if rt.is_ready(events, s.status) {
		sync_input(s)
		return false
	}
	return include_pointer && s.pointer != 0 || s.active && reading(&s.job.stack)
}

when abi.OFFLINE_KIT {
	copy_events :: proc "contextless" (s: ^Session) {
		// A shorter turn must not change the packet layout.
		turn :: #config(INPUT_READER_LIMIT, READER_TURN)
		#assert(turn >= 1 && turn <= READER_TURN)
		limit := min(turn,len(s.input.bytes)-s.input.count)
		if limit <= 0 { return }
		req := Reader_Request{READER_VERSION,u32(limit),s.generation,s.pointer,s.mapping}
		token := transmute([size_of(req)]u8)req
		rc := rt.request(s.keys,s.route.read,string(token[:]))
		if rc == abi.DENIED { sync_input(s); return }
		if rc == abi.WOULD_BLOCK { return }
		packet: Reader_Packet
		if rc != 0 || !decode_reader(req,s.sequence,rt.message(),&packet) { unbind_keys(s); return }
		s.packet, s.position = packet,0
	}

	receive_events :: proc "contextless" (s: ^Session) {
		if s.position == s.packet.count { copy_events(s) }
		for s.position < s.packet.count {
			// A batch is a copy, never continued authority. Refresh independent
			// status even between events. A change yields the turn without
			// losing unrelated keys. Recheck both grants on the next turn.
			events, result := rt.wait_events([]int{s.status,s.keys},0)
			if result != 0 { unbind_keys(s); return }
			if !input_current(s,&events,true) {
				if s.keys != 0 && !rt.is_ready(&events,s.status) { s.position = s.packet.count }
				return
			}
			e := s.packet.events[s.position]
			s.position += 1
			s.sequence = e.sequence
			delta := 0
			if e.kind == u16(Event_Kind.Wheel) {
				if e.generation != s.pointer || e.mapping != s.mapping { continue }
				delta = int(e.y)
			} else if e.mapping != 0 {
				if e.generation != s.pointer || e.mapping != s.mapping || !s.active { continue }
				if track_event(&s.track,&s.doc,e,s.sizes.active) { require(rt.set_ready(SCREEN_READ,true) == 0) }
			} else {
				if e.generation != s.generation || !s.active || !reading(&s.job.stack) { continue }
				switch e.code {
				case SCROLL_BACK: delta = max(term.history_room(&s.doc),1)
				case SCROLL_FORWARD: delta = -max(term.history_room(&s.doc),1)
				case:
					term.push(&s.input,u8(e.code))
					if e.kind == u16(Event_Kind.Key_Down) { s.receipt = e.sequence }
					if e.code == 13 { delta = -len(s.doc.lines) }
				}
			}
			if delta != 0 && navigate_history(&s.track,&s.doc,delta) { require(rt.set_ready(SCREEN_READ,true) == 0) }
		}
	}
}

can_deliver :: proc "contextless" (s: ^Session) -> bool {
	if s.input.count == 0 { return false }
	events, rc := rt.wait_events([]int{s.status, s.keys}, 0)
	if rc != 0 { unbind_keys(s); return false }
	return input_current(s, &events)
}

// The trusted shell asks for its first read after writing the prompt.
// A pre-focus snapshot or an editor waiting for a key cannot prove this.
prompt_route :: proc "contextless" (s: ^Session) -> u64 {
	if s.active && s.job.owner > 0 && s.job.stack.count == 1 && reading(&s.job.stack) {
		return s.generation
	}
	return 0
}

wait_session :: proc "contextless" (s: ^Session) -> bool {
	when abi.BULK {
		// The view may already have copied the prompt before READ or focus.
		if !s.prompt_announced && prompt_route(s) != 0 {
			require(rt.set_ready(SCREEN_READ, true) == 0)
			s.prompt_announced = true
		}
	}
	watches: [5]int
	watches[0], watches[1] = abi.SELF, s.log
	n := 2
	if s.job.owner > 0 { watches[n] = s.job.owner; n += 1 }
	if s.status > 0 {
		watches[n] = s.status
		n += 1
		if (reading(&s.job.stack) && s.active || s.pointer != 0) && s.input.count < len(s.input.bytes) {
			watches[n] = s.keys
			n += 1
		}
	}
	pending := abi.OFFLINE_KIT && s.position < s.packet.count
	events, rc := rt.wait_events(watches[:n],0 if pending else abi.FOREVER)
	require(rc == 0)
	if rt.is_closed(&events, s.job.owner) {
		shell_lost(s)
	} else if pending && !rt.is_ready(&events,s.status) {
		when abi.OFFLINE_KIT { receive_events(s) }
	} else if input_current(s, &events, abi.OFFLINE_KIT) && rt.is_ready(&events, s.keys) {
		when abi.OFFLINE_KIT { receive_events(s) } else {
		token := transmute([8]u8)s.generation
		key := rt.request(s.keys, s.route.read, string(token[:]))
		if key == abi.CLOSED { unbind_keys(s) } else if key == abi.DENIED { sync_input(s) } else if key != abi.WOULD_BLOCK {
			require(key > 0 && key <= 255)
			term.push(&s.input, u8(key))
		}
		}
	}
	if rt.is_ready(&events, s.log) {
		// Retire a lost shell's input before consuming the last report
		// that can make a manual retry visible to the desktop.
		check_shell(s)
		// A failed construction may never have acquired an owner.
		if s.job.owner == 0 { s.job.recover = true }
		require(rt.request(s.log, s.log_method, "") == 0)
		m := rt.message()
		m.op = protocol.WRITE
		_, changed := term.session_request(&s.doc, &s.input, m)
		if changed { require(rt.set_ready(SCREEN_READ, true) == 0) }
		return false
	}
	return rt.is_ready(&events, abi.SELF)
}

// Keep both the frozen and live text outside the 64 KiB task stack.
when !abi.OFFLINE_KIT { session_state: Session }

terminal_session :: proc "contextless" () -> ! {
	when abi.OFFLINE_KIT { s := &role_state.session }
	else { s := &session_state }
	draft: Draft_Store
	s.job.draft = &draft
	init_text(&s.doc)
	when abi.OFFLINE_KIT { s.doc.history.enabled = s.doc.layout == .Grid }
	s.doc.revision = 1
	when BOOT_GRID {
		if rt.program() == "fresh-terminal" { s.window.state = .Open }
		keys, status, target := rt.handle("keys"), rt.handle("status"), rt.handle("target")
		require(keys > 0 && status > 0 && target > 0 && rt.handle(protocol.KEYBOARD) == abi.NOT_FOUND)
		s.log = rt.handle("diagnostics")
		require(s.log > 0)
		s.route = startup_route(keys, status, target)
		slot := 0 if s.route == protocol.input_route(0) else 1
		s.log_method = protocol.session_log(slot)
		s.job.cancel, s.job.cancel_method = rt.handle("cancel"), protocol.CANCEL_FIRST + u64(slot)
		require(rt.invoke(abi.SYS_ENDPOINT_INFO, s.job.cancel) == abi.REPLY_VALUE && rt.message().op == s.job.cancel_method)
		require(rt.invoke(abi.SYS_ENDPOINT_INFO, s.log) == abi.REPLY_VALUE && rt.message().op == s.log_method)
		bind_session_input(s, keys, status, target)
		when BIND_TEST { copy_binding(s) }
	} else { register_terminal() }
	require(rt.set_ready(protocol.WRITE, true) == 0)
	for {
		require(rt.set_ready(protocol.READ, s.input.count > 0) == 0)
		when BOOT_GRID {
			if !wait_session(s) { continue }
		} else {
			watches := [2]int{abi.SELF, s.keys}
			n := 2 if s.keys > 0 && s.input.count < len(s.input.bytes) else 1
			events := rt.wait_any(watches[:n])
			if events == abi.CLOSED { unbind_keys(s); continue }
			require(events > 0)
			if rt.ready(events, s.keys) { receive_key(s) }
			if !rt.ready(events, abi.SELF) { continue }
		}
		m, offers := rt.receive_offers(poll=true)
		if m == nil { continue }
		when BOOT_GRID {
			if m.op == protocol.DISARM {
				valid := offers == 0 && m.length == 0
				if valid { disarm(s) }
				m^ = {}
				rt.reply(0 if valid else abi.INVALID)
				continue
			}
			if m.op == protocol.SESSION_INPUT {
				rc := replace_session_input(s, m, offers)
				m^ = {}
				rt.reply(rc)
				continue
			}
			if m.op == protocol.DRAFT_EDIT || m.op == protocol.DRAFT_ADMIN {
				saved := m^
				check_shell(s)
				m^ = saved
				rc := abi.INVALID
				if offers == 0 { rc = draft_request(s.job.draft, &s.job.stack, m) }
				if rc == 0 && m.op == protocol.DRAFT_ADMIN && s.job.draft.owner == 0 {
					require(rt.set_ready(protocol.DRAFT_PENDING, false) == 0)
				}
				if rc != 0 || m.bytes[1] != u8(protocol.Draft_Action.Read) && m.bytes[1] != u8(protocol.Draft_Action.Query) { m^ = {} }
				rt.reply(rc)
				continue
			}
			edit := m.op == protocol.LINE_EDIT || m.op == protocol.TERMINAL_CLEAR
			if m.op == protocol.SHELL_START || protocol.is_foreground(m.op) ||
			   m.op == protocol.READ || edit {
				saved := m^
				check_shell(s)
				m^ = saved
				if m.op == protocol.SHELL_START || protocol.is_foreground(m.op) {
					h := foreground_request(s, m, offers)
					m^ = {}
					if h > 0 { rt.reply(0, h) } else { rt.reply(h) }
					continue
				}
				if edit && !reading(&s.job.stack) {
					m^ = {}
					rt.reply(abi.DENIED)
					continue
				}
			}
		}
		if m.op == CONTROL {
			status := session_control(s, m, offers)
			m^ = {}
			rt.reply(status)
			continue
		}
		if offers != 0 { m^ = {}; rt.reply(abi.INVALID); continue }
		when abi.OFFLINE_KIT {
			if m.op == protocol.GRID_SIZE {
				rt.reply(size_request(s,m))
				continue
			}
			if m.op == SCREEN_READ && m.length == len(protocol.GRID_SNAPSHOT) && string(m.bytes[:m.length]) == protocol.GRID_SNAPSHOT {
				rt.reply(grid_snapshot(s,m))
				continue
			}
		}
		if m.op == SCREEN_READ {
			ok, began := term.screen_reply(&s.frozen, &s.doc, m)
			// A write after the first packet sets readiness again. Reading
			// the tail of an older snapshot must not clear that notification.
			if began { require(rt.set_ready(SCREEN_READ, false) == 0) }
			if !ok { m^ = {} }
			result := 0 if ok else abi.INVALID
			when abi.BULK { if ok && began { result = int(prompt_route(s)) } }
			rt.reply(result)
			continue
		}
		when BOOT_GRID {
			if m.op == protocol.READ && m.length == len(protocol.FRESH_INPUT) &&
			   string(m.bytes[:m.length]) == protocol.FRESH_INPUT {
				rc := abi.DENIED
				if reading(&s.job.stack) && s.job.stack.jobs[s.job.stack.count-1].role == .Editor {
					rc = refresh_reader(s, .Refresh)
				}
				m^ = {}
				rt.reply(rc)
				continue
			}
			if m.op == protocol.READ && !reading(&s.job.stack) {
				if m.length != 1 { m^ = {}; rt.reply(abi.INVALID); continue }
				saved := m^
				if rc := start_reader(s); rc != 0 { m^ = {}; rt.reply(rc); continue }
				m^ = saved
			}
			// A focus change may race the wakeup, even when the queue
			// is full. Check the separate level again at delivery.
			if m.op == protocol.READ && s.input.count > 0 {
				saved := m^
				when INPUT_STATUS_TEST { check_pending_enter(s) }
				if !can_deliver(s) {
					m^ = {}
					rt.reply(abi.WOULD_BLOCK)
					continue
				}
				m^ = saved
			}
		}
		when #config(SESSION_TEST, false) {
			if m.op == protocol.TERMINAL_CLEAR { rt.exit(73) }
		}
		// Editing an unchanged prompt row does not move the scroll
		// control. A new history range or different wrapping does.
		line_edit := m.op == protocol.LINE_EDIT
		history, room := s.doc.history, term.history_room(&s.doc)
		status, changed := term.session_request(&s.doc, &s.input, m)
		if changed {
			if !line_edit || history != s.doc.history || room != term.history_room(&s.doc) {
				s.track = {}
			}
			require(rt.set_ready(SCREEN_READ, true) == 0)
		}
		when abi.OFFLINE_KIT {
			if m.op == protocol.READ && status == 0 && m.length > 0 && s.input.count == 0 && s.receipt != 0 {
				// Only the successful reply transfers these bytes. A later
				// confirmation cannot undo a concurrent loss warning.
				rc := rt.try_reply(status)
				if rc == abi.ABANDONED { continue }
				require(rc == 0)
				answer := Reader_Receipt{READER_VERSION,0,s.generation,s.receipt}
				token := transmute([size_of(answer)]u8)answer
				s.receipt = 0
				rc = rt.request(s.keys,s.route.read,string(token[:]))
				if rc == abi.CLOSED { unbind_keys(s) }
				else { require(rc == 0 || rc == abi.DENIED) }
				continue
			}
		}
		rt.reply(status)
	}
}
