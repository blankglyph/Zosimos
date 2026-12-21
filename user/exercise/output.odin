package exercise

import "os:abi"
import "os:protocol"
import rt "os:native"

PRIVATE_BYTES :: "private\x00bytes"

// Check actual startup slots as well as names. An unlabelled console grant
// would still give the child authority.
output_worker :: proc "contextless" (silent: bool) -> ! {
	output := rt.handle(protocol.OUTPUT)
	for slot in abi.SELF+1..<abi.HANDLE_COUNT {
		h := rt.invoke(abi.SYS_STARTUP_HANDLE, slot)
		if h != abi.CLOSED && (silent || h != output) { rt.exit(1) }
	}
	if silent {
		if output != abi.NOT_FOUND { rt.exit(1) }
		n, status := rt.write("")
		if n != 0 || status != 0 { rt.exit(1) }
		n, status = rt.write(PRIVATE_BYTES)
		if n != 0 || status != abi.NOT_FOUND { rt.exit(1) }
		rt.exit(status)
	}
	if output < 0 || rt.request(output, protocol.READ, "") != abi.DENIED { rt.exit(1) }
	n, status := rt.write(PRIVATE_BYTES)
	if n != len(PRIVATE_BYTES) || status != 0 { rt.exit(1) }
	// The parent revokes this branch while the next write is queued.
	n, status = rt.write("cancel")
	if n != 0 || status != abi.CLOSED { rt.exit(1) }
	n, status = rt.write("retry")
	if n != 0 || status != abi.CLOSED { rt.exit(1) }
	rt.exit(status)
}

// A writer blocks in CALL until we reply. Watch for early exit too.
capture :: proc "contextless" (child: int, want: string) {
	events := rt.wait_any([]int{abi.SELF, child}, 2000)
	if !rt.ready(events, abi.SELF) { rt.exit(1) }
	m, count := rt.receive_offers()
	if count != 0 || m.op != protocol.WRITE || string(m.bytes[:m.length]) != want { rt.exit(1) }
	m^ = {}
	rt.reply(len(want))
}

exercise_output :: proc "contextless" (launcher, stats, baseline: int) {
	if !exited(rt.launch("worker", "silent"), abi.NOT_FOUND) ||
	   !exited(rt.launch("echo", "hidden"), 1) { rt.exit(1) }
	sink := rt.mint_endpoint(protocol.WRITE)
	read := rt.mint_endpoint(protocol.READ)
	wrong := rt.mint_endpoint(protocol.WRITE, reply_cap=true)
	if sink < 0 || read < 0 || wrong < 0 { rt.exit(1) }
	// Missing, forged and duplicate output offers never supply authority.
	if rt.request(launcher, protocol.LAUNCH, "\x00\x04echo\x00") != abi.INVALID ||
	   rt.request(launcher, protocol.LAUNCH, "\x09os.output\x04echo\x00", sink) != abi.INVALID ||
	   rt.launch_on(launcher, []rt.Grant{{protocol.OUTPUT, sink}, {protocol.OUTPUT, sink}}, "echo") != abi.INVALID ||
	   rt.launch_with_output(read, "echo") != abi.DENIED { rt.exit(1) }

	// Seven private offers and output last use 15 bytes. With "echo"
	// and two length fields, exactly 489 argument bytes remain.
	full := []rt.Grant{
		{"a", read}, {"b", read}, {"c", read}, {"d", read},
		{"e", read}, {"f", read}, {"g", read}, {protocol.OUTPUT, sink},
	}
	bytes: [255]u8
	for &c, i in bytes { c = u8(i) }
	if rt.launch_on(launcher, full, "echo", string(bytes[:]), string(bytes[:235])) != abi.INVALID { rt.exit(1) }
	at_limit := rt.launch_on(launcher, full, "echo", string(bytes[:]), string(bytes[:234]))
	if at_limit < 0 { rt.exit(1) }
	capture(at_limit, string(bytes[:]))
	capture(at_limit, " ")
	capture(at_limit, string(bytes[:234]))
	capture(at_limit, "\r\n")
	released := []int{sink, read}
	if !exited(at_limit) { rt.exit(1) }
	events := rt.wait_any(nil, 0, released)
	if !rt.ready(events, sink) || !rt.ready(events, read) ||
	   rt.invoke(abi.SYS_STATS, stats) != baseline { rt.exit(1) }

	// The first grant is already installed when the second fails. Exceed
	// table capacity over repeated attempts to expose leaked copies or tasks.
	bad := []rt.Grant{{"first", sink}, {protocol.OUTPUT, wrong}}
	for i in 0..<20 {
		if rt.launch_on(launcher, bad, "echo") != abi.DENIED ||
		   !rt.ready(rt.wait_any(nil, 0, []int{sink}), sink) ||
		   rt.invoke(abi.SYS_STATS, stats) != baseline { rt.exit(1) }
	}
	if rt.close(read) != 0 || rt.close(wrong) != 0 { rt.exit(1) }

	alias := rt.duplicate(sink)
	child := rt.launch_with_output(alias, "worker", "redirect")
	if alias < 0 || child < 0 { rt.exit(1) }
	capture(child, PRIVATE_BYTES)
	if !rt.ready(rt.wait_any([]int{abi.SELF, child}, 2000), abi.SELF) ||
	   rt.revoke_descendants(sink) != 0 || rt.wait_any([]int{abi.SELF}, 0) != 0 ||
	   !rt.ready(rt.wait_any([]int{abi.SELF, child}, 2000), child) ||
	   !exited(child, abi.CLOSED) || rt.launch_with_output(alias, "echo") != abi.CLOSED ||
	   rt.close(alias) != 0 { rt.exit(1) }

	// Wait only after servicing the child's output. Both premature waits
	// must leave the same handle and the queued write available.
	child = rt.launch_with_output(sink, "echo", "captured")
	if child < 0 || !rt.ready(rt.wait_any([]int{abi.SELF, child}, 2000), abi.SELF) { rt.exit(1) }
	early, err := rt.wait(child)
	if err != abi.DEADLOCK || early != {} || rt.wait_any([]int{child}) != abi.DEADLOCK ||
	   rt.wait_any([]int{child}, 0) != 0 { rt.exit(1) }
	buf: [10]u8
	n, result, rc := rt.capture_output(child, buf[:])
	if rc != 0 || result != (abi.Completion{kind=.Exited}) || string(buf[:n]) != "captured\r\n" ||
	   !wait_denied(child) { rt.exit(1) }
	child = rt.launch_with_output(sink, "echo", "overflow")
	n, result, rc = rt.capture_output(child, buf[:3])
	if rc != abi.NO_SPACE || result != (abi.Completion{kind=.Exited, exit_code=1}) ||
	   string(buf[:n]) != "ove" || !wait_denied(child) ||
	   !rt.ready(rt.wait_any(nil, 0, []int{sink}), sink) || rt.close(sink) != 0 ||
	   rt.invoke(abi.SYS_STATS, stats) != baseline { rt.exit(1) }
	rt.write("explicit output passed\r\n")
}
