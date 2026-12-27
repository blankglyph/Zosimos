// Q35 pointer driver. The session alone interprets the ordered device stream.
package pointer

import "os:abi"
import "os:drivers"
import "base:intrinsics"
import rt "os:native"
import "os:protocol"
import v "os:virtio"

Mode :: enum { Relative, Absolute }
LEFT :: protocol.POINTER_LEFT
REL :: 2
ABS :: 3

detect :: proc "contextless" (config: uintptr) -> (Mode, bool) {
	if !v.has_input_codes(config, 1, []u16{LEFT}) { return {}, false }
	when abi.OFFLINE_KIT {
		if !v.has_input_codes(config, 1, []u16{LEFT+1,LEFT+2}) ||
		   !v.has_input_codes(config, REL, []u16{protocol.POINTER_WHEEL}) { return {}, false }
	}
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
	buttons: u8,
}

Status :: enum { Pending, Complete, Invalid }

// A ring snapshot can end in the middle of a device report. Only expose
// a complete packet and preserve the order of changes inside it. Any loss
// or unexpected device data stops this fixture before another publication.
append_event :: proc "contextless" (r: ^Report, mode: Mode, e: v.Input_Event) -> Status {
	if e.kind == 0 {
		if e.code != 0 { return .Invalid }
		return .Complete
	}
	// Q35 reports a detent as REL_WHEEL and may send a separate
	// BTN_GEAR_DOWN/UP release. It carries no additional movement.
	if e.kind == 1 && (e.code == 0x150 || e.code == 0x151) && e.value == 0 { return .Pending }
	if !protocol.valid_change(mode == .Absolute, {e.kind,e.code,e.value}) { return .Invalid }
	if r.count == len(r.events) { return .Invalid }
	protocol.note_button(&r.buttons,{e.kind,e.code,e.value})
	r.events[r.count] = e
	r.count += 1
	return .Pending
}

// Include the prefetched report and the exact current ring snapshot.
// A partial trailing packet is not evidence of neutral controls.
discard_to_boundary :: proc "contextless" (ring: ^v.Input_Ring, mode: Mode, packet: ^Report, ready: bool) -> bool {
	if ready { packet.count = 0 }
	n := v.input_pending(ring)
	if n < 0 { return false }
	for _ in 0..<n {
		event, ok := v.take_input(ring)
		if !ok { return false }
		switch append_event(packet,mode,event) {
		case .Invalid: return false
		case .Complete: packet.count = 0
		case .Pending:
		}
	}
	return packet.count == 0
}

Barrier_Stage :: enum { Available, Interrupted, Paused, Recovered, Failed }

lost_report :: proc "contextless" (stage: ^Barrier_Stage) {
	// Only the original reader can finish the pause protocol. A
	// replacement must not miss the fact that a read was abandoned.
	stage^ = .Interrupted if stage^ == .Available else .Failed
}

barrier_step :: proc "contextless" (stage: ^Barrier_Stage, action: protocol.Point_Barrier) -> bool {
	// Rebinding a reader must not replenish a recovery budget, or
	// complete an interrupted pause on behalf of the previous reader.
	if action == .Start { return stage^ == .Available || stage^ == .Recovered }
	if action == .Flush { return stage^ == .Available || stage^ == .Recovered || stage^ == .Paused }
	if action == .Pause && stage^ == .Interrupted { stage^ = .Paused; return true }
	if action == .Resume && stage^ == .Paused { stage^ = .Recovered; return true }
	return false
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
	if (info.config[2]>>16 == 0x0980) != (mode == .Absolute) { rt.exit(1) }
	when #config(POINTER_START_STALL, false) {
		// Simulate an activation that touched hardware but never became ready.
		for { rt.invoke(abi.SYS_SLEEP_TICK) }
	}
	if !found || !v.enable_input(regs, &ring) { rt.exit(1) }
	// The first empty report announces the validated device mode.
	packet: Report
	ready := true
	when abi.OFFLINE_KIT { stage: Barrier_Stage }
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
		when abi.OFFLINE_KIT {
			#assert(v.INPUT_COUNT >= protocol.WINDOW_POINTS)
			if count == 0 && m.op == protocol.POINTER_READ && m.length == len(protocol.INPUT_ROOM) &&
			   protocol.room_request(m.bytes[:m.length]) {
				// The prefetched report has already returned its descriptors.
				// Sample after receiving the query, without draining the ring.
				n := v.input_pending(&ring)
				if n < 0 { rt.exit(1) }
				m.length = 0
				// A positive answer is a descriptor deficit, never credit.
				rt.reply(max(0,n+protocol.WINDOW_POINTS-v.INPUT_COUNT))
				continue
			}
			if count == 0 && m.op == protocol.POINTER_READ && m.length == 2 &&
			   m.bytes[0] == protocol.POINT_BARRIER_VERSION {
				action := protocol.Point_Barrier(m.bytes[1])
				m.length = 0
				if !barrier_step(&stage,action) { rt.reply(abi.DENIED); continue }
				if !discard_to_boundary(&ring,mode,&packet,ready) ||
				   (action == .Start || action == .Resume) && packet.buttons != 0 {
					stage = .Failed
					rt.reply(abi.INVALID)
					continue
				}
				ready = false
				if rt.set_ready(protocol.POINTER_READ,false) != 0 { rt.exit(1) }
				state := protocol.Point_State{protocol.POINT_BARRIER_VERSION,action,packet.buttons,u8(mode),
				                              u8(stage != .Available)}
				m.length = size_of(state)
				copy(m.bytes[:],(cast(^[size_of(state)]u8)&state)[:])
				rc := rt.try_reply(0)
				if rc == abi.ABANDONED { stage = .Failed }
				else if rc != 0 { rt.exit(1) }
				continue
			}
		}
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
		when abi.OFFLINE_KIT {
			rc := rt.try_reply(int(mode))
			if rc == abi.ABANDONED { lost_report(&stage) }
			else if rc != 0 { rt.exit(1) }
		} else { rt.reply(int(mode)) }
	}
}
