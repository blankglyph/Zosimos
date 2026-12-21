#+build freestanding
package compositor

import "os:abi"
import rt "os:native"
import "os:protocol"

// Diagnostic bindings for two independent sessions and one attached view.
// The supervisor owns the roots. Neither the shell nor the view can attach
// another view or synthesize input.
Desktop :: struct {
	session, reader, scene: Peer,
	access: Terminal_Grants,
	screen, source, paint, keys: int,
	layout: Layout,
	area: protocol.Rect,
	revision: u64,
	focused: bool,
}

open_scene :: proc "contextless" (d: ^Desktop) {
	area, ok := restore_placement(d.layout.windows[0], screen_extent(d.screen))
	require(ok && area.area.width == WIDTH && area.area.height == HEIGHT)
	d.area = area.area
	d.scene = start("scene")
	rect := transmute([size_of(d.area)]u8)d.area
	d.paint = rt.request(d.scene.route, CONTROL, string(rect[:]))
	d.source = rt.request(d.scene.route, CONTROL, "source")
	require(d.paint > 0 && d.source > 0)
	when !BOOT_GRID {
		d.keys = rt.request(d.scene.route, CONTROL, "\x00")
		require(d.keys > 0 && rt.request(d.session.route, CONTROL, "", d.keys) == 0)
	}
	d.focused, d.revision = false, 0
}

attach :: proc "contextless" (d: ^Desktop) {
	if d.reader.route == 0 {
		d.reader = start("reader", {"snapshot", d.access.snapshot}, layout=d.access.layout)
	}
	// Binding always pulls a new snapshot, even if an earlier view
	// acknowledged every write before it disappeared.
	require(rt.request(d.reader.route, CONTROL, "", d.paint) == 0)
}

focus_window :: proc "contextless" (d: ^Desktop, active: bool) {
	if active { d.revision = select_point(d.source, {d.area.x+1, d.area.y+1}) }
	else { d.revision = clear_focus(d.source) }
	command := "+" if active else "-"
	when !BOOT_GRID { require(rt.request(d.session.route, CONTROL, command) == 0) }
	require(rt.request(d.reader.route, CONTROL, command) == 0)
	d.focused = active
}

replace_scene :: proc "contextless" (d: ^Desktop) {
	require(rt.request(d.session.route, CONTROL, "-") == 0)
	require(rt.request(d.scene.route, CONTROL, "") == abi.CLOSED)
	result, rc := rt.wait(d.scene.completion)
	require(rc == 0 && result.kind == .Faulted)
	rt.close(d.source)
	rt.close(d.keys)
	rt.close(d.paint)
	rt.close(d.scene.route)
	require(rt.revoke_descendants(d.screen) == 0)
	extent := screen_extent(d.screen)
	require(submit(d.screen, protocol.PRESENT, {0,0,extent[0],extent[1]}, {}) == 0)
	require(next_generation(&d.layout))
	open_scene(d)
	attach(d)
}

detach :: proc "contextless" (d: ^Desktop, fault: bool) {
	// A replacement compositor starts without a target or focus revision.
	if d.focused { clear_focus(d.source) }
	d.focused = false
	require(rt.request(d.session.route, CONTROL, "-") == 0)
	// Retain copies across the exit to check both revocation boundaries.
	old := rt.duplicate(d.access.snapshot)
	old_paint := rt.duplicate(d.paint)
	require(old > 0 && old_paint > 0)
	require(rt.request(d.reader.route, CONTROL, "!" if fault else "d") == abi.CLOSED)
	result, rc := rt.wait(d.reader.completion)
	require(rc == 0)
	if fault { require(result.kind == .Faulted) } else { require(result.kind == .Exited && result.exit_code == 0) }
	rt.close(d.reader.route)
	d.reader = {}
	require(rt.revoke_descendants(d.access.snapshot) == 0)
	require(rt.revoke_descendants(d.paint) == 0)
	require(rt.request(old, SCREEN_READ, "") == abi.CLOSED)
	require(rt.request(old_paint, PAINT, "") == abi.CLOSED)
	rt.close(old)
	rt.close(old_paint)
	require(rt.request(d.session.route, CONTROL, "d") == 0)
	require(submit(d.screen, protocol.PRESENT, d.area, BACKGROUND) == 0)
}

// Try the editing and reading methods with only a WRITE grant. Then
// exercise packet splitting with a multi-byte scalar at byte 256.
check_text_writer :: proc "contextless" (writer: int) {
	_, status := rt.terminal_layout(writer)
	require(status == abi.DENIED)
	require(rt.terminal_edit(writer, .Erase_Previous) == abi.DENIED)
	require(rt.request(writer, protocol.READ, "\x00") == abi.DENIED)
	require(rt.request(writer, SCREEN_READ, "") == abi.DENIED)
	require(rt.request(writer, protocol.WRITE, "bad\xf0\x80") == abi.INVALID)
	sample :: "Aé🚀\x1b[2J\b\rXe"
	buf: [protocol.MAX_WRITE-2+len(sample)]u8
	for &c in buf[:protocol.MAX_WRITE-2] { c = '\r' }
	copy(buf[protocol.MAX_WRITE-2:], transmute([]u8)string(sample))
	n, rc := rt.write_all(writer, string(buf[:]))
	require(rc == 0 && n == len(buf))
	// The accent and emoji sequences cross independent application writes.
	for part in ([?]string{"\u0301中👩", "\u200d", "💻!\n"}) {
		n, rc = rt.write_all(writer, part)
		require(rc == 0 && n == len(part))
	}
}

terminal_supervisor :: proc "contextless" () -> ! {
	d := Desktop{screen=rt.handle(protocol.DISPLAY)}
	place_terminal(&d)
	d.session = start("terminal", access=&d.access)
	parked: Peer
	other: Terminal_Grants
	open_scene(&d)
	attach(&d)
	focus_window(&d, true)
	rt.write("terminal ready\r\n")
	for {
		key := read_byte()
		if d.reader.route == 0 {
			switch key {
			case 0x1d: // Ctrl-] attaches without restoring input.
				attach(&d)
				rt.write("view inactive\r\n")
			case 0x05: // Ctrl-E runs an output-only writer while detached.
				child := rt.launch_with_output(d.access.writer, "echo", "detached")
				require(child > 0)
				done, status := rt.wait(child)
				require(status == 0 && done.kind == .Exited && done.exit_code == 0)
				rt.write("writer finished\r\n")
			case 0x15: // Ctrl-U checks the plain UTF-8 path while detached.
				check_text_writer(d.access.writer)
				rt.write("text checked\r\n")
			}
			continue
		}
		switch key {
		case 0x06: // Ctrl-F selects the other session, always without focus.
			detach(&d, false)
			// Invalidate every key reader before lending this surface's
			// input to the other session, even if a copy was retained.
			old := rt.duplicate(d.keys)
			require(old > 0 && rt.revoke_descendants(d.keys) == 0)
			require(rt.request(old, KEYS, "") == abi.CLOSED)
			rt.close(old)
			if parked.route == 0 {
				parked = start("terminal", access=&other, layout=.Flow)
			}
			d.session, parked = parked, d.session
			d.access, other = other, d.access
			require(rt.request(d.session.route, CONTROL, "", d.keys) == 0)
			attach(&d)
			rt.write("flow inactive\r\n" if d.access.layout == .Flow else "grid inactive\r\n")
		case 0x17: // Ctrl-W changes only the flowing view's reading width.
			if d.access.layout == .Flow {
				require(rt.request(d.reader.route, CONTROL, "w") == 0)
				rt.write("flow rewrapped\r\n")
			}
		case 0x07: // Ctrl-G sends separate single-script lines through WRITE.
			sample :: "\nfile.ini\nWAVE.png\noffice\nسلام\nक्षि\n"
			n, status := rt.write_all(d.access.writer, sample)
			require(status == 0 && n == len(sample))
			rt.write("font sample sent\r\n")
		case 0x12: // Ctrl-R faults the compositor.
			replace_scene(&d)
			rt.write("terminal restored inactive\r\n")
		case 0x04, 0x14: // Ctrl-D closes the view. Ctrl-T faults it.
			detach(&d, key == 0x14)
			rt.write("view detached\r\n")
		case 0x1d:
			focus_window(&d, !d.focused)
			rt.write("terminal focused\r\n" if d.focused else "terminal inactive\r\n")
		case:
			if key == 0 { continue }
			if !d.focused {
				require(inject(d.source, d.revision, {.Press,key}) == abi.DENIED)
				continue
			}
			forward_key(&d, key)
		}
	}
}

place_terminal :: proc "contextless" (d: ^Desktop) {
	extent := screen_extent(d.screen)
	require(extent[0] >= WIDTH && extent[1] >= HEIGHT)
	area := protocol.Rect{(extent[0]-WIDTH)/2, (extent[1]-HEIGHT)/2, WIDTH, HEIGHT}
	require(next_generation(&d.layout))
	require(commit_layout(&d.layout, d.layout.generation, 1, extent, []Placement{{1,1,0,area}}))
}

forward_key :: proc "contextless" (d: ^Desktop, key: u8) {
	for event in ([2]Key_Event{{.Press,key},{.Release,key}}) {
		for {
			rc := inject(d.source, d.revision, event)
			if rc == 0 { break }
			require(rc == abi.WOULD_BLOCK)
			require(rt.wait_any([]int{d.session.completion}, 1) == 0)
		}
	}
}
