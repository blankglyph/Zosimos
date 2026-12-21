package exercise

import "os:abi"
import rt "os:native"

// Supply the matching method and deliberately disclose a second method.
// Only the first has an accompanying endpoint. Both numbers are public.
object_client :: proc "contextless" (launcher: int, session: ^Object_Session, mode: string, other: u64) -> int {
	methods := transmute([16]u8)[2]u64{session.method, other}
	offers := []rt.Grant{{"session", session.root}, {"launch", launcher}}
	count := 2 if mode == "delegate A" else 1
	return rt.launch_on(launcher, offers[:count], "worker", mode, string(methods[:]))
}

object_worker :: proc "contextless" (mode, methods: string) -> ! {
	bytes: [16]u8
	if len(methods) != len(bytes) { rt.exit(1) }
	copy(bytes[:], transmute([]u8)methods)
	ops := transmute([2]u64)bytes
	op, other := ops[0], ops[1]
	h := rt.handle("session")
	if h < 0 || op == other { rt.exit(1) }
	if mode == "delegate A" {
		// Only this intermediate task receives a launcher. Forward A's
		// read grant and both method numbers, then drop our own copy.
		child := rt.launch_on(rt.handle("launch"), []rt.Grant{{"session", h}}, "worker", "read A", methods)
		if child < 0 || rt.close(h) != 0 || !exited(child) { rt.exit(1) }
		rt.exit(0)
	}
	for slot in abi.SELF+1..<abi.HANDLE_COUNT {
		grant := rt.invoke(abi.SYS_STARTUP_HANDLE, slot)
		if grant != abi.CLOSED && grant != h { rt.exit(1) }
	}
	alias := rt.duplicate(h)
	if alias < 0 { rt.exit(1) }
	switch mode {
	case "edit A":
		if rt.request(h, op, "rA") != 'a' || rt.request(alias, op, "wAx") != 0 ||
		   rt.request(h, op, "rA") != 'x' { rt.exit(1) }
		// B has a live writable session. Try both ways of selecting it.
		if rt.request(alias, op, "wB!") != abi.DENIED || rt.request(h, op, "rB") != abi.DENIED ||
		   rt.request(h, other, "wB!") != abi.DENIED || rt.request(alias, other, "rB") != abi.DENIED ||
		   rt.request(h, op, "rA") != 'x' { rt.exit(1) }
	case "read A":
		// Even a copy cannot upgrade by claiming A's writable method.
		if rt.request(h, op, "rA") != 'x' || rt.request(h, op, "wA!") != abi.DENIED ||
		   rt.request(alias, op, "wA!") != abi.DENIED ||
		   rt.request(h, other, "wA!") != abi.DENIED || rt.request(alias, op, "rA") != 'x' { rt.exit(1) }
	case "revoke A":
		if rt.request(alias, op, "wA!") != abi.CLOSED || rt.request(h, op, "rA") != abi.CLOSED ||
		   rt.duplicate(h) != abi.CLOSED { rt.exit(1) }
	case "edit B":
		if rt.request(h, op, "rB") != 'b' || rt.request(alias, op, "wBy") != 0 ||
		   rt.request(h, op, "rB") != 'y' { rt.exit(1) }
	case "fault A":
		if rt.request(alias, op, "rA") != 'x' { rt.exit(1) }
		rt.startup().version = 0 // Die with both handles open.
		rt.exit(1)
	case "reopen B":
		// Force the new copy into the original slot and use the stale token.
		stale := h
		if rt.close(stale) != 0 { rt.exit(1) }
		h = rt.duplicate(alias)
		if h < 0 || h == stale || abi.slot_of(u64(h)) != abi.slot_of(u64(stale)) ||
		   rt.request(stale, op, "wB!") != abi.DENIED || rt.request(h, other, "wB!") != abi.DENIED ||
		   rt.request(h, op, "rB") != 'y' { rt.exit(1) }
	case:
		rt.exit(1)
	}
	if rt.close(alias) != 0 || rt.close(h) != 0 { rt.exit(1) }
	rt.exit(0)
}

// The scheduler fixture is the service. Each worker runs in its own space.
// Stop on an early exit as well as on a stalled request.
serve_object_client :: proc "contextless" (service: ^Object_Service, child: int, expected: [2]u8, fault := false) {
	for {
		events := rt.wait_any([]int{abi.SELF, child}, 2000)
		if rt.ready(events, child) { break }
		if !rt.ready(events, abi.SELF) { rt.exit(1) }
		m := rt.receive()
		before := service.values
		result := object_request(service, m)
		if result < 0 && service.values != before { rt.exit(1) }
		m^ = {}
		rt.reply(result)
	}
	ok := page_faulted(child, abi.STARTUP) if fault else exited(child)
	if !ok || service.values != expected { rt.exit(1) }
}

exercise_objects :: proc "contextless" (launcher, stats, baseline: int) {
	service := Object_Service{values={'a', 'b'}, last_method=0x8000_0000_0000_0100}
	a := open_session(&service, 'A', true)
	reader := open_session(&service, 'A', false)
	b := open_session(&service, 'B', true)
	child := object_client(launcher, a, "edit A", b.method)
	serve_object_client(&service, child, {'x', 'b'})
	child = object_client(launcher, reader, "delegate A", a.method)
	serve_object_client(&service, child, {'x', 'b'})
	rt.write("object isolation and read-only access passed\r\n")

	// Revoke the queued write before accepting it. A live sibling grant
	// for B must survive even if its own request has already arrived.
	writer_method := a.method
	child = object_client(launcher, a, "revoke A", b.method)
	if !rt.ready(rt.wait_any([]int{abi.SELF, child}, 2000), abi.SELF) || retire_session(a) { rt.exit(1) }
	sibling := object_client(launcher, b, "edit B", a.method)
	if sibling < 0 || rt.revoke_descendants(a.root) != 0 || !exited(child) ||
	   service.values != ([2]u8{'x', 'b'}) || !retire_session(a) { rt.exit(1) }
	serve_object_client(&service, sibling, {'x', 'y'})
	// A's independent read-only session also survives writer revocation.
	child = object_client(launcher, reader, "read A", writer_method)
	serve_object_client(&service, child, {'x', 'y'})
	if !retire_session(b) || !retire_session(reader) { rt.exit(1) }
	rt.write("object delegation and revocation passed\r\n")

	// Exceed the task and handle table sizes. Reuse one session slot for
	// different objects without ever recycling the old method.
	for _ in 0..<20 {
		first := open_session(&service, 'A', false)
		old := first^
		child = object_client(launcher, first, "fault A", 0)
		serve_object_client(&service, child, {'x', 'y'}, fault=true)
		if !retire_session(first) { rt.exit(1) }
		next := open_session(&service, 'B', true)
		if next != first || next.method == old.method || next.root == old.root ||
		   abi.slot_of(u64(next.root)) != abi.slot_of(u64(old.root)) ||
		   rt.duplicate(old.root) != abi.DENIED { rt.exit(1) }
		child = object_client(launcher, next, "reopen B", old.method)
		serve_object_client(&service, child, {'x', 'y'})
		if !retire_session(next) || rt.invoke(abi.SYS_STATS, stats) != baseline { rt.exit(1) }
	}
	rt.write("object reuse and fault cleanup passed\r\n")
}
