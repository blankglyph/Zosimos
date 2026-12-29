#+build freestanding
package compositor

import "base:intrinsics"
import "os:abi"
import rt "os:native"
import "os:protocol"
import term "os:terminal"

Presented_Grid :: struct {
	sequence: u64,
	image: term.Grid_Image,
}

Window :: struct {
	shown: Presented_Grid,
	display: term.Terminal,
	text: term.Text_Buffer,
	pending: term.Screen_Transfer,
	view: int,
	method: u64,
	mode: term.Input_Mode,
}

// One synchronous frame per redraw. Retain logical text, never pixels,
// while the compositor is absent.
painting, paint_method: u64

paint_terminal :: proc "contextless" (view: int, m: ^abi.Message) -> int {
	r, colors, valid := protocol.decode_rect(m, {WIDTH,HEIGHT})
	if !valid { return abi.INVALID }
	return send_frame(view, paint_method, {.Paint,painting}, r, colors)
}

repaint :: proc "contextless" (t: ^term.Terminal, view: int, mode: term.Input_Mode,
                               method: u64 = PAINT, shown: ^Presented_Grid = nil, focus: u64 = 0) -> int {
	if !BOOT_GRID && focus != 0 && mode != .Focused { return abi.INVALID }
	next: term.Grid_Image
	selective := shown != nil && term.grid_image(t, mode, &next)
	when BOOT_GRID && !ROUTING_TEST {
		require((selective || abi.OFFLINE_KIT && protocol.grid_fits(t.extent)) && mode == .Inactive)
		next.column, next.row = min(t.column, t.columns-1), t.row
	}
	base := shown.sequence if selective else u64(0)
	if focus == 0 && base != 0 && next == shown.image {
		when abi.BULK { if !unsent && (snapshot_route == 0 || submitted_route == snapshot_route) { return 0 } }
		else { return 0 }
	}
	when abi.BULK { return repaint_bulk(t, view, method, shown, &next, focus) }
	command := Frame_Command{.Acquire,base}
	if focus != 0 { command.action = .Acquire_Focus }
	rc := send_frame(view, method, command, focus=focus)
	if base != 0 && rc == abi.INVALID {
		// The full snapshot is already validated. Rebuild from it if
		// the compositor can no longer supply the exact pixel base.
		base, shown.sequence = 0, 0
		command.sequence = 0
		rc = send_frame(view, method, command, focus=focus)
	}
	if rc != 0 { return rc }
	require(rt.message().length == size_of(painting))
	copy((cast(^[size_of(painting)]u8)&painting)[:], rt.message().bytes[:size_of(painting)])
	when STALL_TEST {
		if focus != 0 && method == PAINT+1 && stall_count == 1 {
			// Hold a claimed focus request until after a competing switch.
			stall_count += 1
			stall_renderer()
		}
	}
	paint_method = method
	t.endpoint, t.submit = view, paint_terminal
	if base == 0 { term.open_display(t, {WIDTH,HEIGHT}, mode, content_only=BOOT_GRID && !ROUTING_TEST) }
	else { term.redraw_grid(t, &shown.image, &next, refresh_status=focus != 0 && (!BOOT_GRID || ROUTING_TEST)) }
	if t.submit == nil {
		rc = send_frame(view, method, {.Cancel,painting})
		return abi.CLOSED if rc == abi.CLOSED else abi.INVALID
	}
	t.submit = nil
	when BOOT_GRID && !ROUTING_TEST {
		rc = send_frame(view, method, {.Present_Grid,painting}, caret={GRID_PRESENT_VERSION,u8(next.column),u8(next.row)})
	} else {
		rc = send_frame(view, method, {.Present,painting})
	}
	if rc == 0 && shown != nil {
		if selective { shown^ = {painting,next} }
		else { shown.sequence = 0 }
	}
	return rc
}

pull_screen :: proc "contextless" (w: ^Window, snapshot: int) -> int {
	// Leave stack space for the optional shaper during repaint.
	w.pending.header = {}
	when abi.OFFLINE_KIT {
		if view_buffer != nil {
			if rc := start_grid_read(w,snapshot); rc != 0 { return rc }
		}
	}
	for {
		m := rt.message()
		term.screen_request(m, SCREEN_READ, &w.pending, w.text.layout)
		rc := rt.invoke(abi.SYS_CALL, snapshot, 0, abi.REPLY_VALUE)
		when abi.BULK {
			if w.pending.header.id == 0 && rc >= 0 {
				snapshot_route = u64(rc)
				rc = 0
			}
		}
		if rc != 0 { return rc }
		if m.op != SCREEN_READ { return abi.INVALID }
		when #config(VIEW_FAULT_TEST, false) {
			// Corrupt the first reply once per session. Boot must recover
			// through a new full read before the first frame is published.
			if m.length >= size_of(term.Screen_Header) {
				h := cast(^term.Screen_Header)&m.bytes[0]
				if h.id == 1 { h.revision = 0 }
			}
		}
		ok, complete := term.accept_screen(&w.pending, &w.text, m)
		if !ok { return abi.INVALID }
		if complete { return 0 }
	}
}

refresh :: proc "contextless" (w: ^Window, snapshot: int, focus: u64 = 0) -> int {
	when abi.PRESENT_TRACE { snapshot_start = rt.monotonic_ns() }
	// One fresh full read after a lost transfer. Do not paint scratch
	// rows or loop forever against an incompatible endpoint.
	rc := pull_screen(w, snapshot)
	if rc == abi.INVALID {
		w.shown.sequence = 0
		rc = pull_screen(w, snapshot)
	}
	if rc != 0 { return rc }
	ok: bool
	w.display.column, w.display.row, ok = term.line_position(w.text.lines[:], w.text.column, w.text.row, w.text.cursor_back)
	if !ok { return abi.INVALID }
	when abi.OFFLINE_KIT { view_track = w.text.track }
	return repaint(&w.display, w.view, w.mode, w.method, &w.shown, focus)
}

// Neither role returns. Their private zero-filled scratch can occupy
// the same offset in the two separate address spaces.
when abi.OFFLINE_KIT {
	window_state: struct #raw_union { view: Window, session: Session }
} else { window_state: struct { view: Window } }

terminal_view :: proc "contextless" () -> ! {
	snapshot := rt.handle("snapshot")
	require(snapshot > 0)
	require(rt.handle("keys") == abi.NOT_FOUND && rt.handle(protocol.INPUT) == abi.NOT_FOUND)
	when !BOOT_GRID {
		require(rt.request(snapshot, protocol.READ, "") == abi.DENIED)
		require(rt.request(snapshot, protocol.WRITE, "bad") == abi.DENIED)
		require(rt.terminal_edit(snapshot, .Erase_Previous) == abi.DENIED)
		require(rt.request(snapshot, CONTROL, "+") == abi.DENIED)
		require(rt.request(snapshot, SCREEN_READ, "bad") == abi.INVALID)
	}
	when !BOOT_GRID { register(false) }
	w := &window_state.view
	w.method = PAINT
	when BOOT_GRID {
		if rt.program() == "reader2" { w.method += 1 }
	}
	w.mode = .Inactive
	w.display.source = &w.text
	init_text(&w.text)
	when SHAPING_DEMO { enable_shaping(&w.display) }
	term.open_display(&w.display, {WIDTH,HEIGHT}, w.mode)
	when abi.OFFLINE_KIT {
		addr := rt.invoke(abi.BUFFER_SELF,protocol.LARGE_VIEW_PAGES)
		if addr > 0 { view_buffer = (cast(^[protocol.GRID_CAPACITY]protocol.RGB)uintptr(addr))[:] }
	}
	when BOOT_GRID { grid_view(w, snapshot) }
	diagnostic_view(w, snapshot)
}

// The serial experiment still drives its view synchronously.
diagnostic_view :: proc "contextless" (w: ^Window, snapshot: int) -> ! {
	for {
		watches := [2]int{abi.SELF, snapshot}
		n := 2 if w.view > 0 else 1
		events, status := rt.wait_events(watches[:n])
		require(status == 0)
		require(!rt.is_closed(&events, snapshot))
		called := rt.is_ready(&events, abi.SELF)
		if called {
			m, count := rt.receive_offers()
			require(m.op == CONTROL)
			if count == 1 && m.length == 0 {
				if w.view > 0 {
					require(rt.invoke(abi.SYS_ENDPOINT_INFO, w.view) == abi.CLOSED)
					rt.close(w.view)
				}
				w.shown.sequence = 0
				w.view = rt.accept_endpoint(w.method, abi.REPLY_VALUE)
				require(w.view > 0)
				w.mode = .Inactive
			} else if count == 0 && m.length == 1 {
				switch m.bytes[0] {
				case '+':
					w.mode = .Focused
				case '-': w.mode = .Inactive
				case '?': w.mode = .Interrupted
				case 'w':
					if w.text.layout != .Flow { rt.reply(abi.INVALID); continue }
					w.display.narrow = !w.display.narrow
				case '!': intrinsics.trap()
				case 'd': rt.exit(0)
				case: rt.reply(abi.INVALID); continue
				}
			} else {
				rt.reply(abi.INVALID)
				continue
			}
		}
		rc := refresh(w, snapshot)
		if rc == abi.CLOSED && rt.invoke(abi.SYS_ENDPOINT_INFO, w.view) == abi.CLOSED {
			rt.close(w.view)
			w.view, w.mode = 0, .Inactive
		} else {
			require(rc == 0)
		}
		if called {
			rt.message()^ = {}
			rt.reply(rc)
		}
	}
}
