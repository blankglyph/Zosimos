package display

import "base:intrinsics"
import "os:abi"
import "os:protocol"
import rt "os:native"

Scanout :: struct {
	layout: abi.Display_Layout,
	pixels: []u32,
}

when #config(GPU_DELAY_TEST, false) {
	delayed_edits: int
	delay_switch, delayed_selection: bool
	delay_output :: proc "contextless" () {
		until := rt.monotonic_ns()+650_000_000
		for rt.monotonic_ns() < until { rt.invoke(abi.SYS_SLEEP_TICK) }
	}
}

valid_layout :: proc "contextless" (d: abi.Display_Layout, capacity: int) -> bool {
	return d.width > 0 && d.height > 0 && d.width <= d.stride &&
	       (d.format == abi.RGBX || d.format == abi.BGRX) &&
	       u64(d.height)*u64(d.stride) <= u64(min(capacity, abi.DISPLAY_LIMIT/4))
}

pixel :: proc "contextless" (format: u32, color: protocol.RGB) -> u32 {
	r, g, b := u32(color[0]), u32(color[1]), u32(color[2])
	if format == abi.RGBX { return r | g<<8 | b<<16 }
	return b | g<<8 | r<<16
}

// Only the boot display service knows the scanout layout. Reject the whole
// request before making a visible change. Never write pitch padding.
present :: proc "contextless" (s: ^Scanout, m: ^abi.Message, offers: int, pair: ^Scanout_Pair = nil) -> int {
	d := s.layout
	if offers != 0 || m.op != protocol.PRESENT || !valid_layout(d, len(s.pixels)) { return abi.INVALID }
	extent := protocol.Extent{d.width, d.height}
	if m.length == len(protocol.PRESENT_QUERY) && string(m.bytes[:m.length]) == protocol.PRESENT_QUERY {
		bytes := transmute([size_of(protocol.Extent)]u8)extent
		m^ = abi.Message{op=protocol.PRESENT, length=len(bytes)}
		copy(m.bytes[:], bytes[:])
		return 0
	}
	when abi.BULK {
		if m.length == size_of(protocol.Output_Batch) {
			batch: protocol.Output_Batch
			bodies: [protocol.GRID_WINDOWS]protocol.Bulk_Output
			copy((cast(^[size_of(batch)]u8)&batch)[:], m.bytes[:m.length])
			if pair == nil || pair.changed != {} || !decode_batch(&batch, d, &bodies) { return abi.INVALID }
			when abi.OFFLINE_KIT {
				if batch.windows == {} {
					if !stage_cursor(pair,s,batch.cursor) { return abi.INVALID }
					m^ = {}
					return 0
				}
			}
			address := rt.invoke(abi.BUFFER_READ, protocol.FRONT_PAGES)
			if address <= 0 { return abi.DENIED }
			src := cast(^[protocol.GRID_WINDOWS][protocol.WINDOW_PIXELS]protocol.RGB)uintptr(address)
			when #config(GPU_DELAY_TEST, false) {
				// First two single-character edits, with the loan held and
				// then after the last CPU read, before the device switch.
				for w in batch.windows {
					if w.header == 0 && w.caret != {} && w.count != 0 && w.body[0][2] < 100 {
						delayed_edits += 1
						if delayed_edits == 1 { delay_output() }
						delay_switch = delayed_edits == 2
					}
					// A newly centered survivor must not consume the left
					// selection delay during a close and reopen.
					if delayed_edits >= 2 && !delayed_selection && w.header != 0 &&
					   w.caret != {} && w.area.x+w.area.width <= d.width/2 {
						delay_switch, delayed_selection = true, true
					}
				}
			}
			if !stage_batch(pair, s, &batch, &bodies, src) { return abi.INVALID }
			when abi.OFFLINE_KIT { final_image.shown = {} }
			when #config(GPU_FLUSH_TEST, false) {
				// First edit in the left window of the two-window layout,
				// then the next selection of the right window after reset.
				left, right := batch.windows[0], batch.windows[1]
				if !reset_attempted && left.area.x+left.area.width <= d.width/2 && left.header == 0 &&
				   left.count > 0 && left.caret != {} {
					lose_flush = true
				} else if reset_attempted && right.header != 0 && right.caret != {} {
					lose_flush = true
				}
			}
			m^ = {}
			return 0
		}
		if m.length == size_of(protocol.Bulk_Output) {
			p: protocol.Bulk_Output
			copy((cast(^[size_of(p)]u8)&p)[:], m.bytes[:m.length])
			if pair == nil || !valid_output(&p, d) { return abi.INVALID }
			address := rt.invoke(abi.BUFFER_READ, protocol.FRONT_PAGES)
			if address <= 0 { return abi.DENIED }
			src := cast(^[protocol.GRID_WINDOWS][protocol.WINDOW_PIXELS]protocol.RGB)uintptr(address)
			if !stage_output(pair, s, &p, src[p.slot][:]) { return abi.INVALID }
			when abi.OFFLINE_KIT { final_image.shown = {} }
			m^ = {}
			return 0
		}
	}
	rect, colors, ok := protocol.decode_rect(m, extent)
	if !ok || pair != nil && !stage(pair, s, rect) { return abi.INVALID }
	when abi.OFFLINE_KIT { final_image.shown = {} }
	color := pixel(d.format, colors[0])
	for y in 0..<int(rect.height) {
		start := (int(rect.y)+y)*int(d.stride)+int(rect.x)
		for &p, x in s.pixels[start:start+int(rect.width)] {
			if len(colors) != 1 { color = pixel(d.format, colors[y*int(rect.width)+x]) }
			intrinsics.volatile_store(&p, color)
		}
	}
	when #config(VIRTIO_GPU, false) && !abi.GPU_GRID {
		// Never reuse queue memory after an unconfirmed device operation.
		if !transfer(rect, d.stride, RESOURCE) ||
		   !command(FLUSH, {rect.x,rect.y,rect.width,rect.height,RESOURCE,0}) { rt.exit(1) }
	}
	m^ = {}
	return 0
}

@(export=ODIN_OS == .Freestanding)
user_main :: proc "c" () -> ! {
	d := rt.startup().display
	when #config(VIRTIO_GPU, false) || abi.GPU_GRID {
		ok: bool
		d, ok = start_gpu(initial=abi.GPU_GRID)
		if !ok { rt.exit(1) }
	}
	if !valid_layout(d, abi.DISPLAY_LIMIT/4) { rt.exit(1) }
	base := cast([^]u32)uintptr(abi.DISPLAY_BASE)
	screen := Scanout{d, base[:int(d.stride)*int(d.height)]}
	pair: ^Scanout_Pair
	when abi.GPU_GRID {
		second := cast([^]u32)uintptr(abi.DISPLAY_BASE+abi.GPU_IMAGE_BYTES)
		images := Scanout_Pair{front=second[:len(screen.pixels)], hidden=1}
		pair = &images
	}
	setup := rt.handle(protocol.DISPLAY_SETUP)
	if setup > 0 {
		endpoint := rt.mint_endpoint(protocol.PRESENT)
		if endpoint < 0 || rt.request(setup, protocol.DISPLAY_READY, "", endpoint) != 0 { rt.exit(1) }
		rt.close(endpoint)
		rt.close(setup)
	}
	when #config(DISPLAY_EDIT_FAULT_TEST, false) { cursors := 0 }
	when !#config(VIRTIO_GPU, false) || abi.GPU_GRID { gate: Display_Gate }
	for {
		m, offers := rt.receive_offers()
		when !#config(VIRTIO_GPU, false) || abi.GPU_GRID {
			if m.op == protocol.DISPLAY_STOPPED {
				p, ok := protocol.recovery_action(m, offers)
				next := gate
				ok = ok && advance_display(&next, p)
				if ok {
					// Withdraw queued callers and every delegated copy. A
					// resumed device accepts only newly issued PRESENT grants.
					if rt.revoke(protocol.PRESENT) != 0 { rt.exit(1) }
					when abi.OFFLINE_KIT {
						if rt.revoke(protocol.STAGE_PIXELS) != 0 { rt.exit(1) }
						final_image = {last=final_image.last}
					}
					ok = stopped_notice(&screen, u8(p.reason), p.action)
					when abi.GPU_GRID {
						if !ok { rt.exit(1) }
						// The notice replaces the whole desktop, including
						// its last pointer and any unfinished partial update.
						if !stage(pair,&screen,{0,0,d.width,d.height}) { rt.exit(1) }
						if !publish(pair, &screen) { rt.exit(1) }
					}
					if ok { gate = next }
				}
				m^ = {}
				rt.reply(0 if ok else abi.INVALID)
				continue
			}
			if gate.reason != .None { m^ = {}; rt.reply(abi.CLOSED); continue }
		}
		when abi.OFFLINE_KIT {
			if m.op == protocol.STAGE_PIXELS || m.op == protocol.PRESENT && m.length == size_of(protocol.Final_Image) {
				rc := abi.INVALID
				if offers == 0 {
					if m.op == protocol.STAGE_PIXELS { rc = accept_pixels(pair,&screen,m) }
					else { rc = final_control(pair,&screen,m) }
				}
				switched := m.op == protocol.PRESENT && rc == 0 && !final_image.armed
				m^ = {}
				rt.reply(rc)
				if switched { prepare_back(pair,&screen) }
				continue
			}
			// A new scene queries the extent before its initial full fill.
			// A read leaves the hidden backing and its owner unchanged.
			query := m.op == protocol.PRESENT && m.length == len(protocol.PRESENT_QUERY) &&
			         string(m.bytes[:m.length]) == protocol.PRESENT_QUERY
			if final_image.armed && !query {
				// A replacement controller always starts with a full fill.
				// No partial tile or generic commit can expose a stale stage.
				r,_,ok := protocol.decode_rect(m,{d.width,d.height})
				if offers != 0 || !ok || r != {0,0,d.width,d.height} {
					m^ = {}
					rt.reply(abi.BUSY)
					continue
				}
				final_image = {last=final_image.last}
			}
		}
		when #config(DISPLAY_EDIT_FAULT_TEST, false) {
			// Initial cursor, banner, prompt, then six keystrokes ("echo h").
			// Destroy the scanout before failing so stale pixels cannot pass.
			r, _, ok := protocol.decode_rect(m, {d.width, d.height})
			if setup < 0 && ok && r.width == 12 && r.height == 3 {
				cursors += 1
				if cursors == 9 {
					protocol.encode_rect(m, {0, 0, d.width, d.height}, []protocol.RGB{{0, 0, 0}})
					present(&screen, m, 0)
					intrinsics.trap()
				}
			}
		}
		when abi.GPU_GRID {
			commit_request := m.length == len(protocol.PRESENT_COMMIT) && string(m.bytes[:m.length]) == protocol.PRESENT_COMMIT
			when abi.GPU_TIMING {
				selection = {}
				if m.length == size_of(selection) {
					copy((cast(^[size_of(selection)]u8)&selection)[:], m.bytes[:m.length])
					commit_request = selection.command == protocol.TRACE_COMMIT
					if !commit_request { rt.reply(abi.INVALID); continue }
				}
			}
			if offers == 0 && m.op == protocol.PRESENT && commit_request && pair.changed != {} {
				// Never acknowledge or recycle either image on uncertain completion.
				when #config(GPU_DELAY_TEST, false) {
					if delay_switch { delay_output(); delay_switch = false }
				}
				if !publish(pair, &screen) { rt.exit(1) }
				m^ = {}
				when abi.GPU_TIMING {
					if refresh != {} {
						m.length = size_of(refresh)
						copy(m.bytes[:], (cast(^[size_of(refresh)]u8)&refresh)[:])
					}
				}
				rt.reply(0)
				continue
			}
		}
		rc := present(&screen, m, offers, pair)
		if rc != 0 {
			when abi.GPU_GRID { pair.repair, pair.changed = {}, {} }
			m^ = {}
		}
		when #config(DISPLAY_FAULT_TEST, false) {
			// Fail after the first fill, while the console is blocked in CALL.
			if rc == 0 && m.length == 0 { intrinsics.trap() }
		}
		rt.reply(rc)
	}
}
