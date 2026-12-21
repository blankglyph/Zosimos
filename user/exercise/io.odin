package exercise

import "os:abi"
import "os:protocol"
import rt "os:native"

io_worker :: proc "contextless" () -> ! {
	sink := rt.handle("sink")
	log := rt.handle("log")
	if log < 0 || sink < 0 || sink == log || rt.handle(protocol.OUTPUT) != abi.NOT_FOUND ||
	   rt.handle(protocol.LAUNCHER) != abi.NOT_FOUND { rt.exit(1) }
	n, rc := rt.try_write(rt.handle("wrong-contract"), "x")
	if n != 0 || rc != abi.DENIED { rt.exit(1) }
	n, rc = rt.write_all(sink, "abcdef")
	if n != 3 || rc != abi.NO_SPACE { rt.exit(1) }
	if rt.close(sink) != 0 { rt.exit(1) }
	reused := rt.duplicate(log)
	if reused < 0 || reused == sink || abi.slot_of(u64(reused)) != abi.slot_of(u64(sink)) ||
	   rt.handle("sink") != abi.CLOSED || rt.close(sink) != abi.DENIED ||
	   rt.request(sink, protocol.WRITE, "stale") != abi.DENIED ||
	   rt.wait_any([]int{sink}, 0) != abi.DENIED || rt.close(reused) != 0 { rt.exit(1) }
	buf: [700]u8
	for &c in buf { c = 'z' }
	n, rc = rt.write_all(log, string(buf[:]))
	if n != len(buf) || rc != 0 { rt.exit(1) }
	rt.exit(0)
}

exercise_io :: proc "contextless" (launcher, output: int) {
	sink := rt.mint_endpoint(protocol.WRITE)
	wrong := rt.mint_endpoint(protocol.WRITE, reply_cap=true)
	grants := []rt.Grant{{"sink", sink}, {"log", output}, {"wrong-contract", wrong}}
	child := rt.launch_on(launcher, grants, "worker", "io")
	if child < 0 { rt.exit(1) }
	// Force a short write, a retry after backpressure, then a terminal error.
	for status, i in ([3]int{3, abi.WOULD_BLOCK, abi.NO_SPACE}) {
		m := rt.receive()
		want := "abcdef" if i == 0 else "def"
		if m.op != protocol.WRITE || string(m.bytes[:m.length]) != want { rt.exit(1) }
		if status == abi.WOULD_BLOCK && rt.set_ready(protocol.WRITE, true) != 0 { rt.exit(1) }
		m^ = {}
		rt.reply(status)
	}
	if !exited(child) || rt.revoke(protocol.WRITE) != 0 ||
	   rt.close(sink) != 0 || rt.close(wrong) != 0 { rt.exit(1) }
	rt.write("\r\nnamed grants and fallible I/O passed\r\n")
}
