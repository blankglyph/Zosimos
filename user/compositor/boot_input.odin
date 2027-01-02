#+build freestanding
package compositor

import "base:intrinsics"
import "os:abi"
import rt "os:native"
import "os:protocol"

reset_keys :: proc "contextless" (endpoint: int, snapshot := false) -> int {
	when abi.OFFLINE_KIT {
		// Even while replying to a focus request, a failed driver must
		// not pin the input service and all its dependent grants.
		d := Device_Input{endpoint=endpoint}
		if rc := submit_input(&d,protocol.KEY_RESET,snapshot); rc != 0 { return rc }
		_, rc := rt.wait_until([]int{d.request},d.due)
		if rc != 0 { rt.close(d.request); return rc }
		reply := collect_input(&d)
		if reply.kind == .Unknown && reply.value == abi.CANCELLED { rt.exit(protocol.KEY_OVERDUE) }
		if reply.kind != .Replied { return abi.CLOSED }
		return reply.value
	} else {
		return rt.request(endpoint,protocol.KEY_RESET,protocol.KEY_SNAPSHOT if snapshot else "")
	}
}

reset_focus :: proc "contextless" (g: ^Input_Group, reset, target: int, retry := false) -> int {
	if target < 0 || target > len(g.targets) { return abi.INVALID }
	s := &g.targets[g.selected]
	if g.scene == 0 || g.desktop == 0 { s.cycle = {} }
	snapshot := s.cycle.left || s.cycle.right
	next := reset_keys(reset,snapshot)
	defer rt.message()^ = {}
	if next <= 0 || u64(next) <= s.generation || !finish_focus_reset(g, target, u64(next), retry, rt.message()) {
		cancel_input(s)
		return abi.CLOSED
	}
	when abi.OFFLINE_KIT {
		// On deselection only, the live scene takes custody of a client
		// interruption. Do not poison the next panel or a later instance.
		if target == 0 && g.selected == CLIENT_INDEX { s.lost = false }
	}
	return 0
}

when abi.OFFLINE_KIT {
	// Keep the one-shot decision separate from action encoding. Inlining the
	// two together duplicates the dispatch table in each paired grid image.
	settle_choice :: #force_no_inline proc "contextless" (g: ^Input_Group, choices: Action_Choices,
	                                                     action: protocol.Shortcut, reset: int) {
		if !resume_refused(g,choices,action,points.selection) { return }
		// Only this uninterrupted reader can renew here. As on a real
		// transfer, reconcile any further taps and releases in the old
		// snapshot before publishing the new interval.
		if reset_focus(g,reset,g.selected+1) != 0 { lose_reader_keys(&g.targets[g.selected]) }
		rt.message()^ = {op=protocol.INPUT_ACTION}
	}
}

input_request :: proc "contextless" (g: ^Input_Group, reset: int, m: ^abi.Message, offers: int) -> int {
	if m.op == protocol.INPUT_ACTION && offers == 1 && m.length == 0 {
		if g.desktop > 0 { return abi.BUSY }
		h := rt.accept_endpoint(protocol.DESKTOP_LIFETIME, abi.REPLY_VALUE)
		if h <= 0 { return h }
		g.desktop = h
		return reset_focus(g, reset, 0)
	}
	if m.op == protocol.INPUT_FOCUS {
		if g.desktop == 0 { return abi.CLOSED }
		when abi.OFFLINE_KIT {
			if offers == 0 && m.length == size_of(Task_List) && g.scene > 0 {
				list: Task_List
				copy((cast(^[size_of(list)]u8)&list)[:],m.bytes[:m.length])
				m^ = {}
				if !valid_list(list,len(g.targets)) { return abi.INVALID }
				publish_tasks(g.targets,list)
				return 0
			}
			if offers == 0 && m.length == size_of(Client_Focus) && g.scene > 0 {
				a: Client_Focus
				copy((cast(^[size_of(a)]u8)&a)[:],m.bytes[:m.length])
				if a.version != POINT_VERSION || !protocol.valid_focus(a.focus) ||
				   a.focus.target != CLIENT_INDEX+1 { return abi.INVALID }
				rc := reset_focus(g,reset,CLIENT_INDEX+1)
				if rc == 0 { g.targets[CLIENT_INDEX].detailed = true }
				return rc
			}
			if offers == 0 && m.length == size_of(Client_Receipt) && g.scene > 0 {
				a: Client_Receipt
				copy((cast(^[size_of(a)]u8)&a)[:],m.bytes[:m.length])
				m^ = {}
				if a.version != POINT_VERSION || a.click > 1 || g.selected != CLIENT_INDEX { return abi.DENIED }
				// An empty receipt checks an already delivered batch. Do
				// not debit any keys or click staged during the pause.
				if a.count == 0 && a.click == 0 {
					return 0 if current_client_input(&g.targets[CLIENT_INDEX],a.generation) else abi.CANCELLED
				}
				return 0 if claim_client_input(&g.targets[CLIENT_INDEX],a.generation,a.count,a.click == 1) else abi.CANCELLED
			}
			if offers == 0 && m.length == size_of(Point_Answer) { return point_exchange(g,m) }
		}
		when abi.BULK {
			if offers == 0 && m.length == size_of(protocol.Prompt_Route) {
				route: protocol.Prompt_Route
				copy((cast(^[size_of(route)]u8)&route)[:], m.bytes[:m.length])
				m^ = {}
				return 0 if prompt_active(g, route) else abi.DENIED
			}
		}
		f: protocol.Focus
		if m.length != size_of(f) { return abi.INVALID }
		copy((cast(^[size_of(f)]u8)&f)[:], m.bytes[:m.length])
		if !protocol.valid_focus(f) { return abi.INVALID }
		if offers == 1 {
			if f.target != 0 { return abi.DENIED }
			if g.scene > 0 { return abi.BUSY }
			h := rt.accept_endpoint(protocol.SCENE_LIFETIME, abi.REPLY_VALUE)
			if h <= 0 { return h }
			g.scene = h
			when abi.OFFLINE_KIT {
				publish_tasks(g.targets,{})
				revoke_points(g)
			}
			return reset_focus(g, reset, 0)
		}
		if offers != 0 { return abi.INVALID }
		if g.scene == 0 { return abi.CLOSED }
		rc := reset_focus(g, reset, int(f.target), f.retry == 1)
		when abi.OFFLINE_KIT {
			if rc == 0 && f.target == CLIENT_INDEX+1 { g.targets[CLIENT_INDEX].detailed = false }
		}
		return rc
	}
	if offers != 0 { return abi.INVALID }
	length := m.length
	m.length = 0
	current := &g.targets[g.selected]
	switch m.op {
	case protocol.INPUT_ACTION:
		when abi.OFFLINE_KIT {
			if length == size_of(Close_Refusal) && g.desktop > 0 {
				reply: Close_Refusal
				copy((cast(^[size_of(reply)]u8)&reply)[:],m.bytes[:length])
				return 0 if refuse_close(g.targets,reply) else abi.INVALID
			}
		}
		when SERVICE_TEST {
			if length == 4 && string(m.bytes[:4]) == "fail" { intrinsics.trap() }
		}
		if length == 2 && m.bytes[0] == protocol.SESSION_VERSION && m.bytes[1] < 1<<protocol.GRID_WINDOWS {
			// Every newly armed slot has lost its old owner. Withdraw
			// even copies before the factory can bind a fresh session.
			mask := m.bytes[1]
			for &s, i in g.targets {
				if (mask &~ s.fresh) & (1<<uint(i)) != 0 {
					route := protocol.input_route(i)
					for op in ([3]u64{route.read, route.status, route.target}) {
						require(rt.revoke(op) == 0)
					}
					cancel_input(&s)
					if s.reader != nil { s.reader.scroll = false }
					s = Input_Service{generation=s.generation, paused=true, changed=true, reader=s.reader}
				}
				s.fresh = mask
			}
			// An inactive desktop must also forget blind shortcuts.
			if !current.focused { return reset_focus(g, reset, 0) }
			return 0
		}
		choices: Action_Choices
		when abi.OFFLINE_KIT {
			if length != size_of(choices) || g.desktop <= 0 { return abi.INVALID }
			copy((cast(^[size_of(choices)]u8)&choices)[:],m.bytes[:length])
			if choices.version != CHOICES_VERSION || int(choices.focus) > len(g.targets) ||
			   choices.block_peer > 1 || !valid_list({ids=choices.ids},len(g.targets)) { return abi.INVALID }
		} else {
			if length != 0 { return abi.INVALID }
		}
		action := next_shortcut(current,g.targets)
		if action == .None { return abi.WOULD_BLOCK }
		when abi.OFFLINE_KIT {
			settle_choice(g,choices,action,reset)
			if action == .Input_Lost && g.selected == CLIENT_INDEX { m.length,m.bytes[0] = 1,CLIENT_INDEX+1 }
			if action == .Toggle_Focus && current.peer_only {
				current.peer_only = false
				m.length,m.bytes[0] = 1,1
			}
			if (action == .Close_Window || action == .Close_Task || action == .Minimize) && current.close_id != 0 {
				bytes := transmute([8]u8)current.close_id
				current.close_id = 0
				m.length = u64(copy(m.bytes[:],bytes[:]))
			}
			if action == .Point_Window {
				bytes := transmute([8]u8)points.selection
				points.selection = 0
				m.length = u64(copy(m.bytes[:],bytes[:]))
			}
		}
		return int(action)
	}
	s, method := input_method(g, m.op)
	switch method {
	case protocol.INPUT_STATUS:
		when abi.OFFLINE_KIT {
			if length != len(READER_STATUS) || string(m.bytes[:length]) != READER_STATUS { return abi.INVALID }
			s.reader.scroll = true
			status := Reader_Status{observe_input(s),pointer_status(&s.reader.box)}
			m.length = size_of(status)
			copy(m.bytes[:],(cast(^[size_of(status)]u8)&status)[:])
			return 0
		} else {
		if length != 0 { return abi.INVALID }
		status := observe_input(s)
		m.length = size_of(status)
		copy(m.bytes[:], (cast(^[size_of(status)]u8)&status)[:])
		when INPUT_STATUS_TEST { race_status_reply(s) }
		return 0
		}
	case protocol.INPUT_READ:
		when abi.OFFLINE_KIT { return reader_reply(s,m,length) }
		if length != size_of(u64) { return abi.INVALID }
		generation: u64
		copy((cast(^[8]u8)&generation)[:], m.bytes[:8])
		return read_input(s, generation)
	case protocol.INPUT_TARGET:
		when INPUT_STATUS_TEST {
			if length == 1 { return stage_input(g, reset, m.bytes[0]) }
		}
		if length != 2 || m.bytes[0] != protocol.INPUT_TARGET_VERSION ||
		   m.bytes[1] > u8(protocol.Input_Target.Refresh) { return abi.INVALID }
		action := protocol.Input_Target(m.bytes[1])
		if action == .Refresh {
			// Inactive routes already dropped text and need a fresh
			// generation before the scene can restore focus.
			if s != current || !s.active { return 0 }
			next := reset_keys(reset)
			m^ = {}
			if next <= 0 || !refresh_target(s, u64(next)) { return abi.CLOSED }
			return 0
		}
		pause_target(s)
		if action == .Pause { return 0 }
		// A background reader can arm its next focus interval. It must
		// never reset the driver's stream underneath the current reader.
		if s != current {
			s.paused = false
			s.lost = s.lost || action == .Recover
			return 0
		}
		// The reader has made its first READ. Drop even device input
		// that arrived while it was loading or drawing its prompt.
		next := reset_keys(reset)
		m^ = {}
		if next <= 0 || !start_target(s, u64(next), action == .Recover) { return abi.CLOSED }
		return 0
	}
	return abi.INVALID
}

// Publish the new levels before waking a caller. A status read clears only
// the observed change and a last data read clears data readiness immediately.
publish_input :: proc "contextless" (g: ^Input_Group) {
	when abi.OFFLINE_KIT {
		s := &g.targets[g.selected]
		ready := g.selected == CLIENT_INDEX && s.active && s.count != 0 && s.staged < len(s.bytes) ||
		         point_ready(&points,rt.monotonic_ns() if points.title != {} else 0) || s.adjust.turn.count != 0
		require(rt.set_ready(protocol.INPUT_FOCUS,g.scene > 0 && g.desktop > 0 && ready) == 0)
	}
	for &s, i in g.targets {
		if i == CLIENT_INDEX { break }
		route := protocol.input_route(i)
		require(rt.set_ready(route.status, s.changed) == 0)
		ready := reader_pending(s.reader) if s.reader != nil else s.count > 0
		require(rt.set_ready(route.read, ready) == 0)
	}
	current := &g.targets[g.selected]
	require(rt.set_ready(protocol.INPUT_ACTION, current.action != .None || current.cycle.pending > 0) == 0)
}

// Only a replacement gets these per-session bind grants. Issue all three
// endpoints from this address space and one route. No key or status grant
// travels through the desktop. Both readers start without focus.
reconnect_reader :: proc "contextless" (bind, slot: int, s: ^Input_Service) {
	defer rt.close(bind)
	ready := rt.wait_any([]int{bind})
	if ready == abi.CLOSED { return }
	require(ready > 0)
	when BIND_TEST { probe_binding(bind, slot) }
	rc := rt.issue_input(abi.SELF, slot, bind)
	if rc == abi.CLOSED { return }
	require(rc == 0 || rc == 1)
	s.paused = rc == 0
}

boot_input :: proc "contextless" () -> ! {
	device, reset := rt.handle(protocol.KEYBOARD), rt.handle("reset")
	require(device > 0 && reset > 0 && rt.handle(protocol.LAUNCHER) == abi.NOT_FOUND)
	targets: [SCENE_SLOTS]Input_Service
	for &s in targets { s = Input_Service{generation=1, changed=true, paused=true} }
	when abi.OFFLINE_KIT {
		for &s, i in targets {
			if i == CLIENT_INDEX { s.paused = false; continue }
			s.reader = &role_state.readers[i]
			s.reader.order = &reader_order
		}
	}
	group := Input_Group{targets=targets[:]}
	when BOOT_GRID {
		for label, i in ([2]string{"bind", "bind2"}) {
			if bind := rt.handle(label); bind > 0 { reconnect_reader(bind, i, &targets[i]) }
		}
	}
	when abi.OFFLINE_KIT { live_input(&group,device,reset) }
	watches := [4]int{abi.SELF, device, 0, 0}
	publish_input(&group)
	for {
		s := &targets[group.selected]
		n := 2
		if group.desktop > 0 { watches[n] = group.desktop; n += 1 }
		if group.scene > 0 { watches[n] = group.scene; n += 1 }
		events: rt.Events
		rc: int
		if s.due != 0 {
			events, rc = rt.wait_until(watches[:n], s.due)
		} else {
			events, rc = rt.wait_events(watches[:n])
		}
		if rc != 0 || rt.is_closed(&events, device) { rt.exit(1) }
		if rt.is_closed(&events, group.desktop) || rt.is_closed(&events, group.scene) {
			// Close the old interval before a simultaneous key, read or repeat.
			if rt.is_closed(&events, group.desktop) {
				rt.close(group.desktop)
				group.desktop = 0
				for &target in group.targets { target.fresh = 0 }
			}
			// A surviving scene must reconnect unfocused after desktop
			// takeover. Reject a late focus commit from the old desktop.
			if group.scene > 0 { rt.close(group.scene); group.scene = 0 }
			require(reset_focus(&group, reset, 0) == 0)
			publish_input(&group)
			continue
		}

		// At expiry include releases behind the prefetched event. Ordinary
		// reads still transfer one key and give the reader a turn between keys.
		if rt.is_ready(&events, device) || events.expired {
			rc = rt.request(device, protocol.KEY_EVENT, protocol.KEY_SNAPSHOT if events.expired else "")
			if rc == 0 {
				if group.desktop > 0 && group.scene > 0 {
					require(input_reports(s, rt.message(), events.expired, rt.monotonic_ns()))
				}
				when #config(INPUT_RELEASE_TEST, false) {
					// Delay only the original press. Both physical releases
					// can reach Virtio before we handle the first expiry.
					if !events.expired && s.repeating == 14 {
						for _ in 0..<60 { rt.invoke(abi.SYS_SLEEP_TICK) }
					}
				}
				// Publish cancellation before a racing read or action.
				if s.changed { require(rt.set_ready(protocol.input_route(group.selected).status, true) == 0) }
			} else { require(rc == abi.WOULD_BLOCK) }
		}
		reply := false
		if rt.is_ready(&events, abi.SELF) {
			m, offers := rt.receive_offers(poll=true)
			if m != nil {
				rc = input_request(&group, reset, m, offers)
				if rc < 0 { m^ = {} }
				reply = true
			}
		}
		// An ignored device repeat cannot veto an expired service timer.
		// Recheck the current hold, authorization and due time inside.
		if events.expired { repeat_input(&targets[group.selected], rt.monotonic_ns()) }
		publish_input(&group)
		if reply { rt.reply(rc) }
	}
}
