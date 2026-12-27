#+build freestanding
package compositor

import "base:intrinsics"
import "os:abi"
import "os:protocol"
import rt "os:native"
import term "os:terminal"

when abi.PRESENT_TRACE {
	snapshot_start: int

	// The right shell prints a five-digit line ID and a space. Its
	// newest complete line sits just above the blank input row.
	trace_grid :: proc "contextless" (next: ^term.Grid_Image, sequence, draw, ready: int) {
		row := &next.cells[len(next.cells)-2]
		if row[5].value != 0 { return }
		id := 0
		for c in row[:5] {
			if c.value < '0' || c.value > '9' { return }
			id = 10*id+int(c.value-'0')
		}
		// Pair the line with this exact right-window acknowledgement.
		rt.invoke(abi.TRACE_FRAME, sequence<<32 | id, snapshot_start, draw, ready)
	}
}

// The bitmap view is a separate single-threaded process. Its working
// image survives ordinary redraws, including rows that do not change.
when abi.BULK {
	working: Surface
	changes: Damage
	unsent, awaiting_switch: bool
	snapshot_route, submitted_route: u64
	when abi.OFFLINE_KIT { view_track, old_track: term.Scroll_Position }

	local_tile :: proc "contextless" (endpoint: int, m: ^abi.Message) -> int {
		r, colors, ok := protocol.decode_rect(m, {working.area.width,working.area.height})
		if !ok || !paint(&working, r, colors) { return abi.INVALID }
		record_damage(&changes, working.area, r)
		return 0
	}

	repaint_bulk :: proc "contextless" (t: ^term.Terminal, view: int, method: u64, shown: ^Presented_Grid,
	                                     next: ^term.Grid_Image, focus: u64) -> int {
		when abi.OFFLINE_KIT {
			if view_buffer != nil {
				size := view_size.extent
				working = {{0,0,size[0],size[1]},view_buffer[:size[0]*size[1]],true}
				if size != protocol.GRID_DEFAULT { shown.sequence = 0 }
			}
		}
		if working.pixels == nil {
			addr := rt.invoke(abi.BUFFER_SELF, protocol.VIEW_PAGES)
			require(addr > 0)
			working = {{0,0,WIDTH,HEIGHT}, (cast(^[protocol.WINDOW_PIXELS]protocol.RGB)uintptr(addr))[:], false}
		}
		base := shown.sequence
		// A rejected or interrupted submission invalidates this working base.
		shown.sequence = 0
		// A delayed display can leave the newest complete working image
		// unsent. Accumulate its damage against the same acknowledged base.
		if !unsent || base == 0 { changes = {} }
		unsent = false
		when abi.PRESENT_TRACE { draw := rt.monotonic_ns() }
		t.submit = local_tile
		if base == 0 {
			term.open_display(t, {working.area.width,working.area.height}, .Inactive, content_only=true)
			changes.count, changes.rects[0] = 1,working.area
		}
		else {
			when #config(ROW_REUSE, true) {
				move_rows(&working, &changes, t, &shown.image, next, find_rows(&shown.image, next))
			}
			term.redraw_grid(t, &shown.image, next)
		}
		when abi.OFFLINE_KIT {
			if base == 0 || view_track != old_track {
				draw_track(&working, &changes, view_track)
				old_track = view_track
			}
		}
		require(t.submit != nil)
		t.submit = nil
		when abi.PRESENT_TRACE { ready := rt.monotonic_ns() }
		when STALL_TEST {
			if focus != 0 && method == PAINT+1 && stall_count == 1 {
				stall_count += 1
				stall_renderer()
			}
		}
		for {
			p := protocol.Bulk_Frame{protocol.BULK_VERSION, u16(next.column), u16(next.row), base, focus, snapshot_route, changes}
			m := rt.message()
			m^ = {op=method, length=size_of(p)}
			copy(m.bytes[:], (cast(^[size_of(p)]u8)&p)[:])
			when abi.OFFLINE_KIT {
				if view_buffer != nil {
					large := protocol.Grid_Frame{view_size,p}
					m.length = u64(copy(m.bytes[:],(cast(^[size_of(large)]u8)&large)[:]))
				}
			}
			rc := rt.invoke(abi.SYS_CALL, view, 0, abi.REPLY_VALUE, abi.CALL_BUFFER)
			if rc == abi.WOULD_BLOCK {
				unsent = true
				shown^ = {base, next^}
				return rc
			}
			if rc == abi.INVALID && base != 0 {
				// The view still has a complete image. Resend it when the
				// scene lacks the exact acknowledged base.
				base = 0
				changes.count, changes.rects[0] = 1, working.area
				continue
			}
			if rc <= 0 { return abi.INVALID if rc == 0 else rc }
			when abi.PRESENT_TRACE { if method == PAINT+1 { trace_grid(next, rc, draw, ready) } }
			// Binding and selection are acknowledged to the desktop only
			// after the exact switch. Ordinary paints can prepare immediately.
			awaiting_switch = base == 0 || focus != 0
			submitted_route = snapshot_route
			shown^ = {u64(rc), next^}
			return 0
		}
	}

	receive_bulk :: proc "contextless" (output: ^Frame_Output, f: ^Copy_Frame, s: ^Surface, m: ^abi.Message) -> (int, u64) {
		when abi.OFFLINE_KIT {
			if floating.factory > 0 { return large_paint(output,f,s,m) }
		}
		p: protocol.Bulk_Frame
		if m.length != size_of(p) { return abi.INVALID, 0 }
		copy((cast(^[size_of(p)]u8)&p)[:], m.bytes[:m.length])
		if rc := check_bulk(output, f, s, &p); rc != 0 { return rc, 0 }
		when SERVICE_TEST { require(rt.invoke(abi.BUFFER_READ, protocol.VIEW_PAGES+1) == abi.DENIED) }
		addr := rt.invoke(abi.BUFFER_READ, protocol.VIEW_PAGES)
		if addr <= 0 { return abi.DENIED, 0 }
		when SERVICE_TEST { require(rt.invoke(abi.BUFFER_READ, protocol.VIEW_PAGES) == abi.BUSY) }
		src := cast(^[protocol.WINDOW_PIXELS]protocol.RGB)uintptr(addr)
		// Never import view bytes into the trusted header, even for a
		// complete replacement or damage spanning the boundary.
		n := 0
		for r in p.damage.rects[:p.damage.count] {
			if body, ok := grid_content(r); ok { p.damage.rects[n] = body; n += 1 }
		}
		p.damage.count = n
		output_queue.confirm[m.op-PAINT] = p.base == 0 || p.selection != 0
		output_queue.prompt_route[m.op-PAINT] = p.prompt_route
		retain_bulk(output, f, s, &p, src[:])
		when SERVICE_TEST {
			if exit_during_paint { rt.exit(0) }
			// The recovery test requires this store to fault. If the
			// reader were writable, no scene replacement would occur.
			if fault_during_paint { intrinsics.volatile_store(&src[0][0], u8(0)) }
		}
		return 0, f.sequence
	}
}

grid_images :: proc "contextless" (storage: []protocol.RGB, slot: int) -> (front, staging: []protocol.RGB) {
	when abi.BULK {
		when abi.OFFLINE_KIT {
			if len(storage) == protocol.GRID_WINDOWS*protocol.GRID_CAPACITY && slot >= 0 && slot < protocol.GRID_WINDOWS {
				return storage[slot*protocol.GRID_CAPACITY:][:protocol.GRID_CAPACITY],nil
			}
		}
		if slot < 0 || slot >= len(storage)/protocol.WINDOW_PIXELS { return nil, nil }
		return storage[slot*protocol.WINDOW_PIXELS:][:protocol.WINDOW_PIXELS], nil
	} else { return window_images(storage, slot, WIDTH*HEIGHT) }
}

submit_body :: proc "contextless" (screen, i: int, s: ^Surface, damage: ^Damage) {
	when abi.BULK {
		if s.visible && damage.count > 0 {
			p := protocol.Bulk_Output{version=protocol.BULK_VERSION, slot=u32(i), area=s.area}
			for r in damage.rects[:damage.count] {
				body, visible := grid_content(r)
				if !visible { continue }
				p.damage.rects[p.damage.count] = body
				p.damage.count += 1
			}
			if p.damage.count == 0 { return }
			m := rt.message()
			m^ = {op=protocol.PRESENT, length=size_of(p)}
			copy(m.bytes[:], (cast(^[size_of(p)]u8)&p)[:])
			require(rt.invoke(abi.SYS_CALL, screen, 0, abi.REPLY_VALUE, abi.CALL_BUFFER) == 0)
			output_pending = true
			return
		}
	}
	for r in damage.rects[:damage.count] { compose_grid_body(screen, s, r, BACKGROUND, display_tile) }
}
