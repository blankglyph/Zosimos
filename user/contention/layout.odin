package contention

import "base:intrinsics"
import "os:abi"
import rt "os:native"
import "os:protocol"
import fs "os:storage"

// Bundled diagnostic only. The worker pulls one immutable snapshot per
// reply. The owner can keep its single outgoing submission for storage.
// Each subsequent pull echoes the exact job and one byte of row count.
layout_worker :: proc "contextless" () -> ! {
	link := rt.handle("layout")
	if link <= 0 || rt.handle("document") > 0 || rt.handle(protocol.LAUNCHER) > 0 ||
	   rt.handle(protocol.INPUT) > 0 || rt.handle(protocol.OUTPUT) > 0 { rt.exit(1) }
	args: rt.Args
	options := rt.args(&args)
	fault := len(options) == 1 && options[0] == "fault"
	m := rt.message()
	m^ = {op=protocol.LAYOUT_PULL}
	for job := 1; ; job += 1 {
		rc := rt.invoke(abi.SYS_CALL, link, 0, abi.REPLY_VALUE)
		if rc == 0 { rt.exit(0) }
		N :: size_of(protocol.Layout_Job)
		if rc != 1 || m.length <= N || m.length > N+255 { rt.exit(1) }
		spec: protocol.Layout_Job
		copy((cast(^[N]u8)&spec)[:], m.bytes[:N])
		if spec.columns == 0 || spec.columns > 255 { rt.exit(1) }
		if fault && job == 3 { intrinsics.trap() }
		// Count wrapped rows of the fixture's single ASCII line. Keep
		// the first result back until the user has edited and resized.
		rows := 1+(int(m.length)-N-1)/int(spec.columns)
		if fault && job == 1 && !rt.ready(rt.wait_any([]int{link}), link) { rt.exit(1) }
		m.op, m.length, m.bytes[N] = protocol.LAYOUT_PULL, N+1, u8(rows)
	}
}

// Only this separate fixture holds the prepared creation grant. Relay
// the normal replacement protocol to RAM, holding Commit until release.
// The layout worker never receives this endpoint or a directory.
hold_commit :: proc "contextless" (gate: int) -> ! {
	doc := rt.handle("document")
	service := rt.mint_endpoint(2)
	if doc <= 0 || service <= 0 || rt.request(gate, 1, "", service) != 0 { rt.exit(1) }
	for action in ([?]fs.Action{.Begin, .Write, .Commit}) {
		m := rt.receive()
		h, _, ok := fs.decode(m)
		if !ok || m.op != 2 || h.action != action { rt.exit(1) }
		if action == .Commit {
			if rt.set_ready(2, true) != 0 || !rt.ready(rt.wait_any([]int{gate}), gate) { rt.exit(1) }
		}
		// ENDPOINT_INFO replaces the method while preserving the packet.
		if rt.invoke(abi.SYS_ENDPOINT_INFO, doc) != abi.REPLY_VALUE ||
		   rt.invoke(abi.SYS_CALL, doc, 0, abi.REPLY_VALUE) != 0 { rt.exit(1) }
		rt.reply(0)
	}
	rt.exit(0)
}
