package pointer

import "os:abi"
import "os:drivers"
import "os:protocol"
import rt "os:native"
import v "os:virtio"

// The probe integrates signed motion without desktop clipping. The click
// records the aim at the press even when later movement shares a packet.
Aim :: struct {
	position, click: [2]i64,
	known: [2]bool,
	down: bool,
	presses: u64,
}

apply_report :: proc "contextless" (aim: ^Aim, mode: Mode, r: ^Report) -> bool {
	next := aim^
	for e in r.events[:r.count] {
		switch e.kind {
		case ABS:
			next.position[e.code] = i64(e.value)
			next.known[e.code] = true
		case REL:
			if e.code > 1 { continue } // Wheel motion never changes aim.
			d := i64(i32(e.value))
			old := next.position[e.code]
			if d > 0 && old > max(i64)-d || d < 0 && old < min(i64)-d { return false }
			next.position[e.code] += d
		case 1:
			if e.code != LEFT { continue }
			if next.down == (e.value == 1) { return false }
			next.down = e.value == 1
			if next.down {
				if mode == .Absolute && (!next.known[0] || !next.known[1]) { return false }
				if next.presses == max(u64) { return false }
				next.click = next.position
				next.presses += 1
			}
		}
	}
	aim^ = next
	r.count = 0
	return true
}

// Serial logging is confined to this functional test. Never time the path.
write :: proc "contextless" (port: int, text: string) {
	for i in 0..<len(text) {
		for rt.invoke(abi.SYS_IN, port, 5)&0x20 == 0 { rt.invoke(abi.SYS_SLEEP_TICK) }
		if rt.invoke(abi.SYS_OUT, port, 0, int(text[i])) != 0 { rt.exit(1) }
	}
}

word :: proc "contextless" (port: int, value: u64) {
	buf: [17]u8
	buf[0] = ' '
	digits := "0123456789abcdef"
	for i in 0..<16 { buf[16-i] = digits[(value>>uint(i*4))&15] }
	write(port, string(buf[:]))
}

// One independently timed consuming read per source. Wait on its
// completion in place of the level-triggered driver until it retires.
Device_Read :: struct { request, due: int }

read_watch :: proc "contextless" (read: Device_Read, endpoint: int) -> int {
	return read.request if read.request > 0 else endpoint
}

read_device :: proc "contextless" (read: ^Device_Read, endpoint: int, op: u64) -> int {
	if read.request == 0 {
		rt.message()^ = {op=op}
		h := rt.submit(endpoint, abi.REPLY_VALUE)
		if h <= 0 { return h }
		read^ = {h,rt.monotonic_ns()+100_000_000}
		return abi.WOULD_BLOCK
	}
	// A completed reply wins cancellation. Never retry an uncertain read.
	h := read.request
	result, err := rt.collect(h, rt.monotonic_ns() >= read.due)
	read^ = {}
	if err != 0 { rt.close(h); return err }
	if result.kind != .Replied { return abi.CANCELLED if result.value == abi.CANCELLED else abi.CLOSED }
	return result.value
}

// Compare device units and the projected screen pixel independently.
// Preserve the press location even if motion later in the report reverses.
show_aim :: proc "contextless" (port: int, aim: ^Aim, mode: Mode) {
	write(port, "aim")
	for value in aim.position { word(port, u64(value)) }
	for value in aim.click { word(port, u64(value)) }
	word(port, aim.presses)
	word(port, u64(aim.down))
	if mode == .Absolute && aim.known[0] && aim.known[1] {
		for sample in ([2][2]i64{aim.position, aim.click}) {
			pixel := aim_pixel(mode, sample)
			for value in pixel { word(port, u64(value)) }
		}
	}
	write(port, "\r\n")
}

// Treat a driver reply as untrusted at this boundary. Recheck each event
// and apply the whole report atomically before recording the new aim.
consume_pointer :: proc "contextless" (aim: ^Aim, mode: Mode, m: ^abi.Message) -> bool {
	if m.op != protocol.POINTER_READ || m.length == 0 || m.length > len(m.bytes) ||
	   m.length%size_of(v.Input_Event) != 0 { return false }
	packet: Report
	for offset := 0; offset < int(m.length); offset += size_of(v.Input_Event) {
		e: v.Input_Event
		copy((cast(^[size_of(e)]u8)&e)[:], m.bytes[offset:][:size_of(e)])
		if e.kind == 0 || append_event(&packet, mode, e) != .Pending { return false }
	}
	return apply_report(aim, mode, &packet)
}

observe_devices :: proc "contextless" () -> ! {
	port, keys := rt.handle(protocol.SERIAL), rt.handle(protocol.KEYBOARD)
	pointer, late := rt.handle(protocol.POINTER), rt.handle("late")
	if port <= 0 || keys <= 0 || rt.invoke(abi.SYS_DEVICE_IRQ) != abi.NOT_FOUND { rt.exit(1) }
	aim: Aim
	screen := rt.handle(protocol.DISPLAY)
	if screen > 0 { start_aim_display(screen) }
	mode: Mode
	announced := false
	if pointer <= 0 { write(port, "pointer absent\r\n") }
	key_read, pointer_read: Device_Read
	key_held, pointer_held := rt.handle("key-held"), rt.handle("ptr-held")
	prefer_keys := true
	for {
		watch: [5]int
		kw, pw := read_watch(key_read,keys), read_watch(pointer_read,pointer)
		n := 0
		for h in ([5]int{kw, pw, late, key_held, pointer_held}) {
			if h > 0 { watch[n] = h; n += 1 }
		}
		due := key_read.due
		if due == 0 || pointer_read.due > 0 && pointer_read.due < due { due = pointer_read.due }
		events: rt.Events
		rc: int
		if due == 0 { events, rc = rt.wait_events(watch[:n]) }
		else { events, rc = rt.wait_until(watch[:n],due) }
		if rc != 0 { rt.exit(1) }
		// Only fault fixtures publish these levels after acceptance.
		if rt.is_ready(&events,key_held) || rt.is_closed(&events,key_held) {
			if rt.is_ready(&events,key_held) { write(port,"keyboard stalled\r\n") }
			rt.close(key_held)
			key_held = 0
		}
		if rt.is_ready(&events,pointer_held) || rt.is_closed(&events,pointer_held) {
			if rt.is_ready(&events,pointer_held) { write(port,"pointer stalled\r\n") }
			rt.close(pointer_held)
			pointer_held = 0
		}
		if rt.is_closed(&events, late) { rt.close(late); late = 0 }
		if rt.is_ready(&events, late) {
			if pointer > 0 { rt.exit(1) }
			write(port, "late reply rejected\r\n")
			rt.close(late)
			late = 0
		}
		if rt.is_closed(&events, keys) { rt.close(keys); keys = 0; write(port, "keyboard lost\r\n") }
		if rt.is_closed(&events, pointer) {
			if screen > 0 { paint_aim(screen, mode, &aim, true) }
			aim = {}
			rt.close(pointer)
			pointer = 0
			write(port, "pointer lost\r\n")
			when #config(SUPERVISION_TEST, false) {
				h := rt.handle("recovered")
				events, rc := rt.wait_events([]int{h}, 2000)
				if rc != 0 || !rt.is_ready(&events, h) { rt.exit(1) }
				write(port, "coordinator recovered\r\n")
			}
		}
		now := rt.monotonic_ns()
		key_ready := rt.is_ready(&events,kw) || key_read.request > 0 && now >= key_read.due
		pointer_ready := rt.is_ready(&events,pw) || pointer_read.request > 0 && now >= pointer_read.due
		if key_ready && (prefer_keys || !pointer_ready) {
			prefer_keys = false
			submitting := key_read.request == 0
			code := read_device(&key_read,keys,protocol.KEY_EVENT)
			if submitting && code == abi.NO_SPACE && pointer_read.request > 0 {
				// Submission refused before delivery. Keep the keyboard
				// operational even when the extra request pool is full.
				rt.close(pointer_read.request)
				pointer_read = {}
				if screen > 0 { paint_aim(screen, mode, &aim, true) }
				aim = {}
				rt.close(pointer)
				pointer = 0
				write(port, "pointer cancelled\r\n")
				continue
			}
			if code == abi.WOULD_BLOCK { continue }
			batch: protocol.Key_Batch
			if code != 0 || protocol.decode_keys(rt.message(), false, &batch) != 1 {
				rt.close(keys)
				keys = 0
				write(port, "keyboard lost\r\n")
				continue
			}
			write(port, "key")
			word(port, u64(batch.keys[0].code))
			word(port, u64(batch.keys[0].value))
			write(port, "\r\n")
			when #config(SUPERVISION_TEST, false) {
				if batch.keys[0].code == 30 && batch.keys[0].value == 0 && aim.known[0] && aim.known[1] {
					if rt.set_ready(drivers.PROBE_PROGRESS, true) != 0 { rt.exit(1) }
				}
			}
		} else if pointer_ready {
			prefer_keys = true
			previous := aim
			code := read_device(&pointer_read,pointer,protocol.POINTER_READ)
			if code == abi.WOULD_BLOCK { continue }
			if !announced && (code == int(Mode.Absolute) || code == int(Mode.Relative)) &&
			   rt.message().length == 0 && rt.message().op == protocol.POINTER_READ {
				mode, announced = Mode(code), true
				write(port, "pointer absolute\r\n" if mode == .Absolute else "pointer relative\r\n")
			} else if announced && code == int(mode) && consume_pointer(&aim, mode, rt.message()) {
				if screen > 0 {
					paint_aim(screen, mode, &previous, true)
					paint_aim(screen, mode, &aim, false)
				}
				show_aim(port, &aim, mode)
			} else {
				if screen > 0 { paint_aim(screen, mode, &aim, true) }
				aim = {}
				rt.close(pointer)
				pointer = 0
				write(port, "pointer cancelled\r\n" if code == abi.CANCELLED else "pointer lost\r\n")
			}
		}
	}
}
