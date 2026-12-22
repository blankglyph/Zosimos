// Q35 pointer driver. The session alone interprets the ordered device stream.
package pointer

import "os:abi"
import "os:drivers"
import "base:intrinsics"
import rt "os:native"
import "os:protocol"
import v "os:virtio"

Mode :: enum { Relative, Absolute }
LEFT :: 0x110
REL :: 2
ABS :: 3

detect :: proc "contextless" (config: uintptr) -> (Mode, bool) {
	if !v.has_input_codes(config, 1, []u16{LEFT}) { return {}, false }
	relative := v.has_input_codes(config, REL, []u16{0,1})
	absolute := v.has_input_codes(config, ABS, []u16{0,1})
	if relative == absolute { return {}, false }
	if relative { return .Relative, true }
	// Limit this probe to QEMU's full 15-bit tablet axes.
	for axis in 0..<2 {
		v.put(config, u8(0x12)) // VIRTIO_INPUT_CFG_ABS_INFO
		v.put(config+1, u8(axis))
		if v.get(config+2,u8) != 20 || v.get(config+8,u32) != 0 ||
		   v.get(config+12,u32) != 32767 { return {}, false }
	}
	return .Absolute, true
}

Report :: struct {
	events: [v.INPUT_COUNT]v.Input_Event,
	count: int,
}

Status :: enum { Pending, Complete, Invalid }

// A ring snapshot can end in the middle of a device report. Only expose
// a complete packet and preserve the order of changes inside it. Any loss
// or unexpected device data stops this fixture before another publication.
append_event :: proc "contextless" (r: ^Report, mode: Mode, e: v.Input_Event) -> Status {
	switch e.kind {
	case 0:
		if e.code != 0 { return .Invalid }
		return .Complete
	case 1:
		if e.code != LEFT || e.value > 1 { return .Invalid }
	case REL:
		if mode != .Relative || e.code > 1 { return .Invalid }
	case ABS:
		if mode != .Absolute || e.code > 1 || e.value > 32767 { return .Invalid }
	case:
		return .Invalid
	}
	if r.count == len(r.events) { return .Invalid }
	r.events[r.count] = e
	r.count += 1
	return .Pending
}

// Once a complete report is available, retain it until the authorized
// reader asks. A read can consume at most one packet, never a prefix.
#assert(v.INPUT_COUNT*size_of(v.Input_Event) <= size_of(abi.Payload))
next_report :: proc "contextless" (ring: ^v.Input_Ring, mode: Mode, packet: ^Report) -> bool {
	n := v.input_pending(ring)
	if n < 0 { rt.exit(1) }
	for _ in 0..<n {
		event, valid := v.take_input(ring)
		if !valid { rt.exit(1) }
		switch append_event(packet, mode, event) {
		case .Invalid: rt.exit(1)
		case .Pending:
		case .Complete:
			if packet.count > 0 { return true }
		}
	}
	return false
}

@(export=ODIN_OS == .Freestanding)
user_main :: proc "c" () -> ! {
	if rt.program() == "input" { observe_devices() }
	info := cast(^abi.Device_Info)uintptr(abi.DEVICE_INFO)
	if !drivers.accepts(info, drivers.pointer[:]) { rt.exit(1) }
	when #config(POINTER_PLAN_TEST, false) {
		// Neither a route request nor an oversized DMA request may
		// consume this prepared grant. The exact request still works.
		if rt.invoke(abi.SYS_DEVICE_IRQ) != abi.NOT_FOUND ||
		   rt.invoke(abi.PCI_ACTIVATE, 4, 16384, 9, 1) != abi.DENIED { rt.exit(1) }
	}
	irq := drivers.activate(info)
	when #config(POINTER_PLAN_TEST, false) {
		if drivers.activate(info) != abi.BUSY || rt.invoke(abi.SYS_DEVICE_IRQ) != abi.BUSY { rt.exit(1) }
		rt.close(irq)
		reopened := rt.invoke(abi.SYS_DEVICE_IRQ)
		if reopened <= 0 || reopened == irq || rt.invoke(abi.SYS_DEVICE_IRQ, irq) != abi.DENIED { rt.exit(1) }
		irq = reopened
	}
	if irq <= 0 || rt.handle(protocol.SERIAL) > 0 || rt.handle(protocol.KEYBOARD) > 0 ||
	   rt.handle(protocol.DISPLAY) > 0 { rt.exit(1) }
	regs, ring, ok := v.prepare_input()
	if !ok { rt.exit(1) }
	mode, found := detect(regs.config)
	when #config(POINTER_START_STALL, false) {
		// Simulate an activation that touched hardware but never became ready.
		for { rt.invoke(abi.SYS_SLEEP_TICK) }
	}
	if !found || !v.enable_input(regs, &ring) { rt.exit(1) }
	// The first empty report announces the validated device mode.
	packet: Report
	ready := true
	when #config(POINTER_FAILURE_TEST, false) { reports := 0 }
	for {
		if !ready { ready = next_report(&ring, mode, &packet) }
		if rt.set_ready(protocol.POINTER_READ, ready) != 0 { rt.exit(1) }
		events := rt.wait_any([]int{abi.SELF, irq})
		if events < 0 { rt.exit(1) }
		if rt.ready(events, irq) && rt.invoke(abi.SYS_DEVICE_IRQ, irq) != 0 { rt.exit(1) }
		if !rt.ready(events, abi.SELF) { continue }
		m, count := rt.receive_offers(poll=true)
		if m == nil { continue }
		if m.op != protocol.POINTER_READ || m.length != 0 || count != 0 { rt.reply(abi.INVALID); continue }
		if !ready { rt.reply(abi.WOULD_BLOCK); continue }
		if rt.set_ready(protocol.POINTER_READ, false) != 0 { rt.exit(1) }
		m.length = u64(packet.count*size_of(v.Input_Event))
		copy(m.bytes[:], (cast(^abi.Payload)&packet.events)[:m.length])
		ready, packet.count = false, 0
		when #config(POINTER_FAILURE_TEST, false) {
			if m.length != 0 { reports += 1 }
			if reports == 3 {
				if mode == .Relative { intrinsics.trap() }
				if rt.set_ready(protocol.PROBE_READ_HELD, true) != 0 { rt.exit(1) }
				// Withhold the accepted read until the host sends a release.
				// The session must time out and process keys independently.
				for !next_report(&ring, mode, &packet) {
					if rt.wait_any([]int{irq}) <= 0 || rt.invoke(abi.SYS_DEVICE_IRQ, irq) != 0 { rt.exit(1) }
				}
				if rt.try_reply(int(mode)) != abi.ABANDONED ||
				   rt.set_ready(protocol.POINTER_LATE, true) != 0 { rt.exit(1) }
				for {
					if rt.wait_any([]int{irq}) <= 0 || rt.invoke(abi.SYS_DEVICE_IRQ, irq) != 0 { rt.exit(1) }
				}
			}
		}
		rt.reply(int(mode))
	}
}
