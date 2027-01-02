#+build freestanding
package compositor

import "base:intrinsics"
import "os:abi"
import rt "os:native"
import "os:protocol"

// A replacement request acknowledges only the observed instance. If the
// desktop dies on either side of that call its successor gets the report
// or the live service grant, never a second launch for the same failure.
replace_service :: proc "contextless" (observer: int, scene: bool) -> int {
	method: u64 = protocol.SCENE_EXIT if scene else protocol.INPUT_EXIT
	replace: u64 = protocol.REPLACE_SCENE if scene else protocol.REPLACE_INPUT
	grant := rt.handle("replace_scene" if scene else "replace_input")
	report: protocol.Exit_Report
	rc := rt.request(observer, method, "")
	if rc == 0 {
		require(rt.message().length == size_of(report))
		copy((cast(^[size_of(report)]u8)&report)[:], rt.message().bytes[:size_of(report)])
		require(report.instance != 0)
	} else {
		require(scene && rc == abi.WOULD_BLOCK) // Initial launch.
	}
	id := transmute([8]u8)report.instance
	when SERVICE_TEST {
		if report.instance > 0 {
			stale := transmute([8]u8)(report.instance-1)
			require(rt.request(grant, replace, string(stale[:])) == abi.DENIED)
			require(rt.request(observer, method, "") == 0)
		}
	}
	h := rt.request(grant, replace, string(id[:]))
	when #config(MEMORY_TEST, false) {
		if scene && report.instance == 1 {
			// The second table was only partly populated. No launch or
			// acknowledgement may have escaped the aborted construction.
			require(h == abi.NO_SPACE && rt.request(observer, method, "") == 0)
			again: protocol.Exit_Report
			require(rt.message().length == size_of(again))
			copy((cast(^[size_of(again)]u8)&again)[:], rt.message().bytes[:size_of(again)])
			require(again == report)
			h = rt.request(grant, replace, string(id[:]))
		}
		if scene && report.instance == 2 { require(report.result.kind == .Exited && report.result.exit_code == 0) }
		else if report.instance > 0 { require(report.result.kind == .Faulted) }
	}
	require(h > 0)
	when SERVICE_TEST {
		require(rt.request(grant, replace, string(id[:])) == abi.BUSY)
		require(rt.request(observer, method, "") == abi.WOULD_BLOCK)
		if !#config(LIMIT_TEST, false) && scene && report.instance == 3 && rt.program() == "desktop-restart" { intrinsics.trap() }
	}
	return h
}

attach_actions :: proc "contextless" (actions: int) {
	lifetime := rt.mint_endpoint(protocol.DESKTOP_LIFETIME)
	require(lifetime > 0 && rt.request(actions, protocol.INPUT_ACTION, "", lifetime) == 0)
	rt.close(lifetime)
}

// Shells, reader ownership and diagnostics stay in the terminal processes.
// The desktop holds only view, presentation and focus-selection grants.
Grid_Window :: struct {
	id: Window_Id,
	session, snapshot, paint: int,
	completion: int,
	control: View_Control,
	reopen: bool,
	state: Window_State,
}

Grid_Desktop :: struct {
	scene: Peer,
	source, selected: int,
	focused, transfer: bool,
	layout: Layout,
	recovery: int,
	offers, sessions: protocol.Stopped_Shells,
	armed, parked: u8,
	record: Task_Layout,
	app: Desktop_App,
	windows: [protocol.GRID_WINDOWS]Grid_Window,
}

when SERVICE_TEST {
	stale_paint, stale_snapshot: [protocol.GRID_WINDOWS]int
}

FOCUS_TEST :: #config(FOCUS_TEST, false)
VIEW_BUDGET_TEST :: #config(VIEW_BUDGET_TEST, false)
when FOCUS_TEST { gated: bool }

show_failure :: proc "contextless" (d: ^Grid_Desktop, i: int) {
	request := [2]u8{'x' if d.windows[i].state == .Lost else 'f', u8(i)}
	rc := rt.request(d.source, SOURCE, string(request[:]))
	require(rc == 0 || rc == abi.CLOSED) // A replacement scene restores the panel.
}

retire_view :: proc "contextless" (w: ^Grid_Window, slot: int) {
	require(rt.revoke(VIEW_BIND+u64(slot)) == 0)
	require(rt.revoke(VIEW_ACTION+u64(slot)) == 0)
	if w.snapshot > 0 {
		rc := rt.revoke_descendants(w.snapshot)
		require(rc == 0 || rc == abi.CLOSED)
	}
	w.control = {}
}

// Once collected, no copy of the previous view's snapshot may survive.
// Closing the window deliberately does not spend a retry.
collect_view :: proc "contextless" (w: ^Grid_Window) -> bool {
	clean := false
	if w.completion > 0 {
		result, rc := rt.wait(w.completion)
		require(rc == 0)
		clean = result.kind == .Exited && result.exit_code == 0
	}
	w.completion = 0
	return clean
}

// A successful rebind revokes the old PAINT method. Exhaustion instead
// revokes it in the scene while installing the trusted replacement.
view_lost :: proc "contextless" (d: ^Grid_Desktop, i: int, binding := false) {
	w := &d.windows[i]
	when VIEW_BUDGET_TEST {
		old_snapshot, old_paint := rt.duplicate(w.snapshot), rt.duplicate(w.paint)
		require(old_snapshot > 0 && old_paint > 0)
		defer {
			require(rt.request(old_snapshot, SCREEN_READ, "") == abi.CLOSED)
			if w.state == .Failed { require(rt.request(old_paint, PAINT+u64(i), "") == abi.CLOSED) }
			rt.close(old_snapshot)
			rt.close(old_paint)
		}
	}
	if d.selected == i { clear_selection(d) }
	clean := collect_view(w)
	retire_view(w, i)
	if w.paint > 0 { rt.close(w.paint); w.paint = 0 }
	if clean && !binding {
		rc := rt.request(w.session, CONTROL, "-")
		require(rc == 0 || rc == abi.CLOSED)
		return
	}
	state := rt.request(w.session, CONTROL, "f")
	if state == abi.CLOSED { return }
	require(state == int(Window_State.Open) || state == int(Window_State.Failed))
	w.state = Window_State(state)
	if w.state == .Failed { show_failure(d, i) }
}

// The desktop publishes bounded state. The view pulls only its own new
// paint grant and requests. A hung view cannot block another slot's work.
bind_view :: proc "contextless" (d: ^Grid_Desktop, i: int) -> bool {
	w := &d.windows[i]
	if w.state == .Lost { return false }
	if w.paint == 0 {
		w.paint = paint_grant(d.scene.route, i, &w.id)
		if w.paint == abi.CLOSED { w.paint = 0; return false }
		require(w.paint > 0)
	}
	if w.completion == 0 {
		rc := rt.request(w.session, CONTROL, "d")
		if rc == abi.CLOSED { return false }
		require(rc == 0)
		snapshot := rt.Grant{"snapshot", w.snapshot}
		when VIEW_BUDGET_TEST {
			if w.state == .Failed && (rt.program() == "desktop" || i == 1 && d.windows[0].state == .Failed) {
				snapshot.name = "missing"
			}
		}
		bind, action := rt.mint_endpoint(VIEW_BIND+u64(i), true), rt.mint_endpoint(VIEW_ACTION+u64(i))
		require(bind > 0 && action > 0)
		name := "reader" if i == 0 else "reader2"
		w.completion = rt.launch_request(rt.handle(protocol.LAUNCHER), protocol.WINDOW_LAUNCH,
		    []rt.Grant{snapshot, {"binding",bind}, {"actions",action}}, name, nil)
		rt.close(bind)
		rt.close(action)
		if w.completion <= 0 {
			view_lost(d, i, true)
			if w.state == .Open { bind_view(d, i) }
			return false
		}
	}
	require(w.control.binding < max(u64))
	// A new scene supersedes the old selection, not a requested exit.
	w.control = {binding=w.control.binding+1, binding_pending=true, replace=w.control.replace}
	require(rt.set_ready(VIEW_ACTION+u64(i), w.control.replace) == 0)
	require(rt.set_ready(VIEW_BIND+u64(i), true) == 0)
	when SERVICE_TEST {
		if stale_paint[i] > 0 {
			require(rt.request(stale_snapshot[i], SCREEN_READ, "") == abi.CLOSED)
			require(rt.request(stale_paint[i], PAINT+u64(i), "") == abi.CLOSED)
			rt.close(stale_snapshot[i])
			rt.close(stale_paint[i])
			stale_snapshot[i], stale_paint[i] = 0, 0
		}
	}
	return true
}

notify_view :: proc "contextless" (d: ^Grid_Desktop, i: int, action: View_Action) {
	v := &d.windows[i].control
	if action == .Replace { v.replace = true }
	if action == .Repaint { v.repaint = true }
	require(rt.set_ready(VIEW_ACTION+u64(i), true) == 0)
}

indicator :: proc "contextless" (d: ^Grid_Desktop, mode: u8) {
	request := [2]u8{mode, u8(d.selected)}
	rc := rt.request(d.source, SOURCE, string(request[:]))
	require(rc == 0 || rc == abi.CLOSED)
}

clear_selection :: proc "contextless" (d: ^Grid_Desktop) {
	i := d.selected
	v := &d.windows[i].control
	v.selection, v.due = 0, 0
	if !v.replace && !v.repaint { require(rt.set_ready(VIEW_ACTION+u64(i), false) == 0) }
	d.focused,d.app.active,d.app.panel = false,false,false
	when FOCUS_TEST { gated = false }
	clear_focus(d.source)
}

request_frame :: proc "contextless" (d: ^Grid_Desktop, i: int, pause := false) {
	v := &d.windows[i].control
	if !v.attached { return } // Resume after the matching first presentation.
	request := Selection{version=SELECTION_VERSION,kind=.Window,window=d.windows[i].id}
	if d.transfer { request.kind = .Transfer }
	selection := select_target(d.source,request)
	// The paired scene has a confirmed image from this binding. It can
	// switch the trusted decoration without waking a stalled painter.
	when abi.OFFLINE_KIT {
		v.selection, v.due = 0, 0
		return
	}
	v.selection = selection
	when FOCUS_TEST {
		if pause {
			gated = true
			notify_view(d, i, .Repaint)
			return
		}
	}
	// Feedback only. No polling and no automatic restart on expiry.
	v.due = rt.monotonic_ns()+1_000_000_000
	notify_view(d, i, .Select)
}

// Selection is intent. It may be superseded even while the renderer is
// busy. Only the compositor knows when the keyboard has been activated.
select_window :: proc "contextless" (d: ^Grid_Desktop, i: int, transfer := false) {
	when abi.OFFLINE_KIT { if i == CLIENT_INDEX { select_app(d,transfer); return } }
	if i < 0 || i >= len(d.windows) || d.windows[i].state != .Open { return }
	pause := FOCUS_TEST && d.focused && d.selected == 1 && i == 0
	if d.focused || d.app.active || d.app.panel { clear_selection(d) }
	d.selected,d.focused,d.transfer = i,true,transfer
	d.parked &~= task_bit(i)
	request_frame(d, i, pause)
}

serve_view :: proc "contextless" (d: ^Grid_Desktop) {
	m, n := rt.receive_offers(poll=true)
	if m == nil { return }
	when abi.OFFLINE_KIT {
		if m.op == protocol.PICKER_LIFE { attach_picker(d,n); return }
	}
	if n != 0 || m.op < VIEW_BIND || m.op >= VIEW_ACTION+len(d.windows) { rt.reply(abi.DENIED); return }
	bind := m.op < VIEW_ACTION
	i := int(m.op)-(VIEW_BIND if bind else VIEW_ACTION)
	w := &d.windows[i]
	v := &w.control
	if m.length == 0 {
		msg: View_Message
		transfer := 0
		if bind {
			if !v.binding_pending { rt.reply(abi.WOULD_BLOCK); return }
			transfer = rt.duplicate(w.paint)
			if transfer <= 0 { rt.reply(transfer); return }
			v.binding_pending = false
			msg = {version=VIEW_VERSION, action=.Bind, binding=v.binding}
		} else {
			cmd, ok := next_action(v)
			if !ok { rt.reply(abi.WOULD_BLOCK); return }
			msg = cmd
		}
		require(rt.set_ready(m.op, false) == 0)
		data := transmute([size_of(msg)]u8)msg
		m^ = {}
		m.length = u64(copy(m.bytes[:], data[:]))
		rt.reply(0, transfer)
		return
	}
	msg, ok := view_message(m)
	if bind || !ok || !acknowledge(v, msg) { rt.reply(abi.CANCELLED); return }
	m^ = {}
	rt.reply(0)
	if msg.action == .Bind {
		if w.state == .Failed {
			rc := rt.request(w.session, CONTROL, "a")
			if rc == abi.CLOSED { return }
			require(rc == 0)
			w.state = .Open
		}
		if d.focused && d.selected == i { request_frame(d, i) }
	}
	when FOCUS_TEST {
		if msg.action == .Repaint && gated { indicator(d, '?') }
	}
}

replace_view :: proc "contextless" (d: ^Grid_Desktop) {
	// Prefer recovery over deliberately restarting a working renderer.
	// When both are down alternate attempts so one persistent failure
	// cannot strand the other session.
	for i in ([2]int{d.selected, 1-d.selected}) {
		if d.windows[i].state != .Failed || d.windows[i].completion > 0 { continue }
		// Ctrl+T cancelled the current input interval. Restore the
		// healthy target before the slow launch so an immediate Ctrl+]
		// after the new frame cannot be flushed by a later reset.
		if d.focused { select_window(d, d.selected) }
		bind_view(d, i)
		if !d.focused {
			d.selected = i
			if d.windows[i].state == .Failed && d.windows[1-i].state == .Failed {
				d.selected = 1-i
			}
		}
		return
	}
	if d.windows[d.selected].completion > 0 {
		if d.focused {
			clear_selection(d)
			indicator(d, 'w')
		}
		notify_view(d, d.selected, .Replace)
	}
}

// Recompute placement without changing a window's session, input route
// or paint method. A failed proposal leaves the last layout intact.
place_windows :: proc "contextless" (d: ^Grid_Desktop, extent: protocol.Extent, takeover := false) {
	eligible := [protocol.GRID_WINDOWS]bool{placed(d.windows[0].state), placed(d.windows[1].state)}
	next := d.layout
	if takeover { require(next_generation(&next)) }
	proposal := Grid_Proposal{generation=next.generation, base=next.revision}
	areas: Grid_Areas
	ok: bool
	if takeover { areas, ok = recover_grid(&d.layout,eligible,extent) }
	if !ok { areas, ok = grid_areas(eligible,extent) }
	proposal.areas = areas
	require(ok && commit_grid(&next, proposal, eligible, extent))
	source := send_layout(d.scene.route, areas[:], takeover)
	require(source > 0)
	if d.source > 0 { rt.close(d.source) }
	d.source, d.layout = source, next
	for w, i in d.windows {
		if w.state == .Failed || w.state == .Lost { show_failure(d, i) }
	}
}

restore_scene :: proc "contextless" (d: ^Grid_Desktop, extent: protocol.Extent) -> bool {
	// Sessions survive the loss of either or both supervisors. Distinguish
	// the first boot from a user who deliberately closed every window.
	for &w, i in d.windows {
		state := rt.request(w.session, CONTROL, "v") if w.session > 0 else abi.CLOSED
		if state == abi.CLOSED {
			forget_session(&w, i)
			continue
		}
		require(state >= 0 && state <= int(Window_State.Failed))
		w.state = Window_State(state)
		if i == 0 && w.state == .New { w.state = .Open }
	}
	place_windows(d, extent, true)
	when abi.OFFLINE_KIT { restore_tasks(d,extent) }
	publish_shells(d)
	ready := true
	for w, i in d.windows {
		if w.state == .Failed && w.completion > 0 {
			// A retry interrupted by scene loss has no authority on
			// the fresh scene. Its eventual exit cannot spend a retry.
			retire_view(&d.windows[i], i)
		} else if w.state == .Open && !bind_view(d, i) { ready = false }
	}
	if d.layout.count == 1 { d.selected = int(d.layout.windows[0].key)-1 }
	return ready
}

open_window :: proc "contextless" (d: ^Grid_Desktop, extent: protocol.Extent, pending := -1) {
	if d.layout.count == len(d.windows) {
		// Even an over-capacity request reaches the real compositor. It
		// must refuse the extra slot without changing any live grant.
		extra: [protocol.GRID_WINDOWS+1]protocol.Rect
		for p, i in d.layout.windows[:d.layout.count] { extra[i] = p.area }
		extra[len(d.windows)] = {0,0,WIDTH,HEIGHT}
		require(send_layout(d.scene.route, extra[:]) == abi.NO_SPACE)
	}
	if d.layout.count == len(d.windows) || d.layout.count == 1 && extent[0] < WIDTH*2 {
		if d.focused { select_window(d, d.selected) }
		return
	}
	i := d.selected if d.layout.count == 0 else 1-d.selected
	// A queued reopen still belongs to this slot even if the user has
	// since selected or closed the other window.
	if pending >= 0 { i = pending }
	w := &d.windows[i]
	reopening := w.state == .Closed
	activate := d.focused && !reopening
	resume := pending >= 0 && d.focused
	clear_selection(d)
	if w.completion > 0 { w.reopen = true; return }
	w.state = .Open
	place_windows(d, extent)
	if !bind_view(d, i) { return }
	// Opening a never-used sibling retains the boot shortcut's behavior.
	// A detached job requires a separate selection after the full repaint.
	if resume { select_window(d, d.selected) }
	else if activate { select_window(d, i) }
	else if reopening { d.selected = i }
}

close_window :: proc "contextless" (d: ^Grid_Desktop, extent: protocol.Extent, named := -1) {
	if !d.focused && named < 0 { return }
	i := d.selected if named < 0 else named
	w := &d.windows[i]
	background := d.app.active || d.focused && i != d.selected
	transfer := d.focused && !background
	if !background { clear_selection(d) }
	// Commit the close to the surviving session before retiring the
	// grants. A successor desktop must never resurrect that view.
	rc := rt.request(w.session, CONTROL, "c")
	if rc == abi.CLOSED { return }
	require(rc == 0)
	w.state = .Closed
	d.parked &~= task_bit(i)
	d.record.frames[i] = {}
	d.record.parked &~= task_bit(i)
	forget_task(&d.record.history,i)
	when #config(DESKTOP_TEST, false) {
		// Lose the desktop between committing the association and
		// collecting the view. The next takeover must honor the close.
		rt.exit(1)
	}
	when SERVICE_TEST {
		stale_snapshot[i] = rt.duplicate(w.snapshot)
		stale_paint[i] = rt.duplicate(w.paint)
		require(stale_snapshot[i] > 0 && stale_paint[i] > 0)
	}
	retire_view(w, i)
	when SERVICE_TEST && abi.BULK {
		// A paint endpoint alone grants no right to lend a view's object.
		require(rt.invoke(abi.BUFFER_SELF, protocol.VIEW_PAGES) == abi.DENIED)
		rt.message()^ = {op=PAINT+u64(i)}
		require(rt.invoke(abi.SYS_CALL, w.paint, 0, abi.REPLY_VALUE, abi.CALL_BUFFER) == abi.DENIED)
	} else when SERVICE_TEST {
		// Leave an unpublished image in the slot being retired.
		method := PAINT+u64(i)
		require(send_frame(w.paint, method, {.Acquire,0}) == 0)
		sequence: u64
		copy((cast(^[8]u8)&sequence)[:], rt.message().bytes[:8])
		require(send_frame(w.paint, method, {.Paint,sequence}, {0,0,WIDTH,HEIGHT}, []protocol.RGB{{255,0,255}}) == 0)
	}
	place_windows(d, extent)
	when SERVICE_TEST {
		require(rt.request(stale_snapshot[i], SCREEN_READ, "") == abi.CLOSED)
		require(rt.request(w.paint, PAINT+u64(i), "") == abi.CLOSED)
		require(paint_grant(d.scene.route, i, &w.id) == abi.INVALID)
	}
	rt.close(w.paint)
	w.paint = 0
	if d.layout.count != 0 {
		d.selected = 1-i
		// Only a live survivor can take focus. Use the normal selection
		// path so input waits for its centered frame to be presented.
		if transfer && d.parked & task_bit(d.selected) == 0 && !d.windows[d.selected].control.replace {
			select_window(d,d.selected,transfer=true)
		}
	}
}

boot_desktop :: proc "contextless" () -> ! {
	d: Grid_Desktop
	when abi.OFFLINE_KIT { d.app.factory,d.app.file.issuer = rt.handle("windows"),rt.handle("choose-file") }
	d.windows[0].session, d.windows[0].snapshot = rt.handle("session"), rt.handle("snapshot")
	d.windows[1].session, d.windows[1].snapshot = rt.handle("session2"), rt.handle("snapshot2")
	when SERVICE_TEST {
		// Keep copies outside this supervisor so takeover checks revocation,
		// including when the previous desktop faulted during a replacement.
		for name, i in ([2]string{"replace_scene", "replace_input"}) {
			require(rt.request(d.windows[i].session, CONTROL, "!", rt.handle(name)) == int(rt.program() == "desktop-restart"))
		}
	}
	actions := rt.handle("actions")
	input_exit := rt.handle("input_exit")
	require(rt.handle(protocol.KEYBOARD) == abi.NOT_FOUND)
	if actions <= 0 { actions = replace_service(input_exit, false) }
	attach_actions(actions)
	extent := screen_extent(rt.handle(protocol.DISPLAY))
	d.scene = {rt.handle("surviving_scene"), rt.handle("scene_exit")}
	if d.scene.route <= 0 { d.scene.route = replace_service(d.scene.completion, true) }
	d.recovery = rt.handle("retry_shell")
	read_shells(&d)
	confirm := rt.handle("restored")
	ready := restore_scene(&d, extent)
	clear_focus(d.source)
	when abi.OFFLINE_KIT { refresh_app(&d,true) }
	when SERVICE_TEST { scene_faults: int }
	if ready && rt.program() == "desktop" { select_window(&d, 0) }
	for {
		when VIEW_BUDGET_TEST {
			// Fault the background view with a staged write without
			// sending a shortcut or changing the healthy input route.
			if rt.program() == "desktop" && d.focused && d.selected == 1 && d.windows[0].state == .Open {
				if d.windows[0].control.attached && !d.windows[0].control.replace { notify_view(&d, 0, .Replace) }
			}
		}
		if confirm > 0 {
			drawn := true
			for w in d.windows {
				if w.state == .Open && !w.control.attached { drawn = false }
			}
			if drawn {
				// Flush even desktop shortcuts typed during the rebuild.
				clear_focus(d.source)
				packet := [1]u8{protocol.RECOVERY_VERSION}
				require(rt.request(confirm, protocol.GRID_READY, string(packet[:])) == 0)
				rt.close(confirm)
				confirm = 0
			}
		}
		when abi.OFFLINE_KIT {
			if !d.app.panel && (d.app.file.ticket != 0 || d.app.file.worker > 0 || d.app.file.request > 0) {
				end_choice(&d,false)
			}
		}
		if d.sessions != {} { session_losses(&d, extent) }
		if confirm <= 0 { arm_sessions(&d, actions) }
		watches := [8+protocol.GRID_WINDOWS]int{d.scene.completion, input_exit, actions, abi.SELF, d.recovery, 0, 0, 0, 0, 0}
		n := 5
		when abi.OFFLINE_KIT {
			watches[n] = d.source; n += 1
			if d.app.factory > 0 { watches[n] = d.app.factory; n += 1 }
			if d.app.file.request > 0 { watches[n] = d.app.file.request; n += 1 }
			else if d.app.file.worker > 0 { watches[n] = d.app.file.worker; n += 1 }
		}
		for w in d.windows {
			if w.completion > 0 { watches[n] = w.completion; n += 1 }
		}
		events: rt.Events
		err: int
		due := d.windows[d.selected].control.due
		if due != 0 { events, err = rt.wait_until(watches[:n], due) }
		else { events, err = rt.wait_events(watches[:n]) }
		require(err == 0)
		if rt.is_closed(&events, d.recovery) { rt.exit(0) }
		input_lost := rt.is_ready(&events, input_exit) || rt.is_closed(&events, actions)
		scene_lost := rt.is_ready(&events, d.scene.completion)
		when SERVICE_TEST {
			// Wait for the fault in the event loop so the view can
			// still fetch the repaint that triggers it.
			if !#config(LIMIT_TEST, false) && scene_lost && scene_faults == 2 {
				require(rt.request(actions, protocol.INPUT_ACTION, "fail") == abi.CLOSED)
				require(rt.wait_any([]int{input_exit}) > 0)
				require(rt.request(input_exit, protocol.INPUT_EXIT, "") == 0)
				require(rt.request(d.scene.completion, protocol.SCENE_EXIT, "") == 0)
				intrinsics.trap()
			}
		}
		if input_lost || scene_lost {
			when FOCUS_TEST { gated = false }
			d.focused = false
			if input_lost {
				rt.close(actions)
				// Closure can precede publication of the retained completion.
				require(rt.wait_any([]int{input_exit}) > 0)
				actions = replace_service(input_exit, false)
				attach_actions(actions)
				d.armed = 0
			}
			if scene_lost {
				rt.close(d.scene.route)
				for &w in d.windows {
					if w.paint > 0 { rt.close(w.paint); w.paint = 0 }
				}
				d.scene.route = replace_service(d.scene.completion, true)
				restore_scene(&d, extent)
				// Flush shortcuts from the interval without a visible scene.
				clear_focus(d.source)
				when abi.OFFLINE_KIT { refresh_app(&d,true) }
			} else {
				clear_selection(&d)
			}
			continue
		}
		when abi.OFFLINE_KIT {
			if rt.is_ready(&events,d.source) { read_tasks(&d,extent); read_panel(&d,actions) }
			if rt.is_ready(&events,d.app.factory) { refresh_app(&d) }
			if rt.is_ready(&events,d.app.file.request) { complete_choice(&d) }
			else if rt.is_ready(&events,d.app.file.worker) {
				_,_ = rt.wait(d.app.file.worker)
				d.app.file.worker = 0
				choice_failure(&d,abi.CLOSED)
			}
		}
		for &w, i in d.windows {
			if !rt.is_ready(&events, w.completion) { continue }
			if w.state == .Lost || w.state == .Closed || w.state == .Failed && w.control.binding == 0 {
				collect_view(&w)
				if w.reopen { w.reopen = false; open_window(&d, extent, i) }
				continue
			}
			view_lost(&d, i, !w.control.attached && !w.control.replace)
			if w.state == .Open { bind_view(&d, i) }
		}
		if rt.is_ready(&events, d.recovery) {
			read_shells(&d)
			publish_shells(&d)
		}
		if rt.is_ready(&events, abi.SELF) { serve_view(&d) }
		if events.expired && d.windows[d.selected].control.due == due {
			d.windows[d.selected].control.due = 0
			indicator(&d, 'w')
		}
		if !rt.is_ready(&events, actions) { continue }
		// No desktop state changes between collection and the decision.
		// Exclude even still-published names when the view is leaving.
		choices := Action_Choices{version=CHOICES_VERSION}
		rc: int
		when abi.OFFLINE_KIT {
			if confirm <= 0 && (d.layout.count != 0 || d.app.shown) {
				if d.app.shown { choices.ids[CLIENT_INDEX] = d.app.id }
				if d.app.active { choices.focus = CLIENT_INDEX+1 }
				for win,i in d.windows {
					if win.state == .Open && !win.control.replace { choices.ids[i] = win.id }
				}
				if d.focused {
					choices.focus = u16(d.selected+1)
					peer := &d.windows[1-d.selected]
					choices.block_peer = u16(peer.state == .Open && peer.control.replace)
				}
			}
			bytes := transmute([size_of(choices)]u8)choices
			rc = rt.request(actions,protocol.INPUT_ACTION,string(bytes[:]))
		} else {
			rc = rt.request(actions,protocol.INPUT_ACTION,"")
		}
		if rc == abi.CLOSED { continue }
		if rc == abi.WOULD_BLOCK { continue }
		require(rc > 0)
		// The input owner has withheld this name at pickup. Resolve a
		// refusal before collecting another action, including on early
		// exits during recovery. Only the scene publishes a successor.
		when abi.OFFLINE_KIT {
			refusal: Close_Refusal
			if protocol.Shortcut(rc) == .Close_Task && rt.message().length == size_of(Window_Id) {
				refusal.version = CLOSE_REFUSAL_VERSION
				copy((cast(^[size_of(Window_Id)]u8)&refusal.id)[:],rt.message().bytes[:size_of(Window_Id)])
			}
			defer if refusal.id != 0 {
				bytes := transmute([size_of(refusal)]u8)refusal
				result := rt.request(actions,protocol.INPUT_ACTION,string(bytes[:]))
				require(result == 0 || result == abi.CLOSED)
			}
		}
		if confirm > 0 { continue }
		action := protocol.Shortcut(rc)
		if d.layout.count == 0 && !d.app.shown && action != .Open_Terminal && action != .Applications { continue }
		w := &d.windows[d.selected]
		when abi.OFFLINE_KIT {
			if d.app.file.issuer <= 0 && (action == .Applications || action == .Choose_File || action == .Revoke_File) {
				// The fixed desktop has no task strip. A refusal there
				// leaves the terminal and its draft selected.
				notice := "R" if d.app.state.reason == protocol.NO_ROUTE else "N"
				if rt.request(d.source,SOURCE,notice) == protocol.NO_SURFACE {
					desktop_panel(&d,.Notice,failure_label(protocol.NO_SURFACE))
				}
				continue
			}
		}
		switch action {
		case .Applications:
			when abi.OFFLINE_KIT { end_choice(&d,false); client_status(&d) }
		case .Choose_File,.Revoke_File:
			when abi.OFFLINE_KIT {
				end_choice(&d,false)
				if !d.app.shown || !protocol.window_access(d.app.state.requested,0) {
					desktop_panel(&d,.Notice,"No open app with file access. Esc back.")
				} else if action == .Revoke_File {
					if apply_choice(&d,false) { desktop_panel(&d,.Notice,"File access revoked. Esc back.") }
					else { desktop_panel(&d,.Notice,"Could not revoke. Close the app.") }
				} else {
					settle_file(&d)
					if d.app.file.offered > 0 { desktop_panel(&d,.Notice,"App still checking file. Esc back.") }
					else { desktop_panel(&d,.Mode,"@projects   R read   E edit   Esc cancel") }
				}
			}
		case .Minimize:
			when abi.OFFLINE_KIT { minimize_task(&d) }
		case .Point_Window:
			// A named selection can expire before the desktop wakes.
			// Never turn it into a relative switch or reuse a slot.
			id: Window_Id
			m := rt.message()
			if m.length != size_of(id) { continue }
			copy((cast(^[size_of(id)]u8)&id)[:],m.bytes[:m.length])
			if i := choice_slot(choices,id); i >= 0 { select_window(&d,i) }
		case .Toggle_Focus:
			when abi.OFFLINE_KIT {
				if choices.block_peer == 1 { continue }
				if d.app.active {
					if choices.ids[d.selected] != 0 { select_window(&d,d.selected) }
					else if choices.ids[1-d.selected] != 0 { select_window(&d,1-d.selected) }
					else { clear_selection(&d) }
					continue
				}
				if d.app.shown && !d.focused && d.layout.count == 0 { select_app(&d,false); continue }
				if rt.message().length == 1 {
					// Other never deactivates the last visible terminal.
					if d.focused {
						other := 1-d.selected
						if d.windows[other].state != .Open { other = d.selected }
						select_window(&d, other)
					}
					continue
				}
			}
			when FOCUS_TEST {
				if gated {
					gated = false
					notify_view(&d, d.selected, .Select)
					continue
				}
			}
			if !d.focused {
				select_window(&d, d.selected if w.state == .Open && !w.control.replace else 1-d.selected)
			} else if d.windows[1-d.selected].state == .Open { select_window(&d, 1-d.selected) }
			else {
				clear_selection(&d)
			}
		case .Open_Terminal:
			when VIEW_BUDGET_TEST {
				if d.layout.count == 2 && rt.program() == "desktop" { rt.exit(1) }
			}
			when SERVICE_TEST {
				if d.layout.count == 2 {
					mode := "fail"
					when #config(MEMORY_TEST, false) { if scene_faults == 1 { mode = "exit" } }
					require(rt.request(d.source, SOURCE, mode) == 0)
					notify_view(&d, d.selected, .Repaint)
					scene_faults += 1
					continue
				}
			}
			when #config(DESKTOP_TEST, false) {
				if d.layout.count == 2 { rt.exit(1) }
			}
			open_window(&d, extent)
		case .Close_Window, .Close_Task:
			named := -1
			when abi.OFFLINE_KIT {
				if action == .Close_Window && d.app.active && rt.message().length == 0 {
					// Ctrl+W on the already selected application. Keep the
					// ordinary path for a pending selection or any refusal.
					v := &d.windows[d.selected].control
					if d.app.shown && d.app.id != 0 && !d.focused && !d.app.panel &&
					   v.selection == 0 && v.due == 0 && send_client(&d,.Close_Focused) == 0 {
						d.parked &~= task_bit(CLIENT_INDEX)
						continue
					}
					select_app(&d,false)
					_ = send_client(&d,.Close)
					continue
				}
				// A menu press names the window that showed the command.
				m := rt.message()
				if m.length != 0 || action == .Close_Task {
					id: Window_Id
					if m.length != size_of(id) { continue }
					copy((cast(^[size_of(id)]u8)&id)[:],m.bytes[:m.length])
					if id != 0 && d.app.id == id && (action == .Close_Task || d.app.active) {
						// A document owner can ask for confirmation. Bring its
						// prompt forward before withholding further selections.
						select_app(&d,false)
						if send_client(&d,.Close) == 0 && action == .Close_Task {
							d.app.closing = true
							refusal.id = 0
						}
						continue
					}
					for win,i in d.windows {
						if id != 0 && win.id == id && win.state == .Open && !win.control.replace { named = i }
					}
					// Only a title-bar X can name a background lifetime.
					if named < 0 || action == .Close_Window && (!d.focused || named != d.selected) { continue }
				}
			}
			when VIEW_BUDGET_TEST {
				// Exercise a second independent budget while the other
				// panel is still visible and Ctrl+T is reserved for retry.
				if d.focused && d.windows[1-d.selected].state == .Failed {
					notify_view(&d, d.selected, .Replace)
					continue
				}
			}
			close_window(&d, extent,named)
			when abi.OFFLINE_KIT {
				if named >= 0 && d.windows[named].state == .Closed { refusal.id = 0 }
			}
		case .Replace_View:
			when #config(LIMIT_TEST, false) || #config(SESSION_TEST, false) { intrinsics.trap() }
			replace_view(&d)
		case .Fresh_First, .Fresh_Second:
			fresh_session(&d, actions, 0 if action == .Fresh_First else 1)
		case .Retry_First, .Retry_Second:
			retry_shell(&d, 0 if action == .Retry_First else 1)
		case .Input_Lost:
			when abi.OFFLINE_KIT {
				if rt.message().length == 1 && rt.message().bytes[0] == CLIENT_INDEX+1 {
					if d.app.panel {
						end_choice(&d,false)
						desktop_panel(&d,.Notice,"Input lost. Choice cancelled. Esc back.")
					} else {
						_ = send_client(&d,.Lost)
						clear_selection(&d)
					}
					continue
				}
			}
			clear_selection(&d)
			indicator(&d, '?')
		case .None: rt.exit(1)
		}
	}
}
