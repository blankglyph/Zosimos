package exercise

import "os:abi"
import "os:protocol"
import rt "os:native"

when ODIN_OS == .Freestanding {
	foreign {
		@(link_name="__wrap_memcpy")
		copy_bytes :: proc "c" (dst, src: rawptr, count: int) -> rawptr ---
	}

	exercise_copy :: proc "contextless" () {
		// The writable buffer ends at the read-only startup page. The
		// startup page itself ends at an unmapped address in this guest.
		buf := cast(^[abi.PAGE]u8)uintptr(abi.BUFFER)
		src := cast(^[abi.PAGE]u8)uintptr(abi.STARTUP)
		if copy_bytes(src, src, 1) != src || copy_bytes(buf, nil, 0) != buf { rt.exit(1) }
		lengths := [?]int{1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 176, 512, 528, abi.PAGE}
		for n in lengths {
			at := len(buf^)-n
			for &b in buf^ { b = 0xa5 }
			if copy_bytes(&buf[at], src, n) != &buf[at] { rt.exit(1) }
			for b, i in buf^ {
				if b != (u8(0xa5) if i < at else src[i-at]) { rt.exit(1) }
			}
			if copy_bytes(buf, &src[at], n) != buf { rt.exit(1) }
			for b, i in buf[:n] { if b != src[at+i] { rt.exit(1) } }
		}
		buf^ = {}
	}
}

exercise_reports :: proc "contextless" () {
	input, scene := rt.handle("input_exit"), rt.handle("scene_exit")
	if rt.wait_any([]int{input}, 2000) <= 0 || rt.wait_any([]int{scene}, 2000) <= 0 ||
	   rt.request(input, protocol.SCENE_EXIT, "") != abi.DENIED { rt.exit(1) }
	// The log reader is stalled. A child without output must still run
	// and return its own result while both monitor reports are pending.
	if !exited(rt.launch("worker", "silent"), abi.NOT_FOUND) { rt.exit(1) }
	if !page_faulted(rt.launch("fault"), abi.KERNEL_BASE) { rt.exit(1) }
	for handle, i in ([2]int{input, scene}) {
		op: u64 = protocol.INPUT_EXIT if i == 0 else protocol.SCENE_EXIT
		report: protocol.Exit_Report
		if rt.request(handle, op, "") != 0 || rt.message().length != size_of(report) { rt.exit(1) }
		copy((cast(^[size_of(report)]u8)&report)[:], rt.message().bytes[:size_of(report)])
		wrong := transmute([8]u8)(report.instance+1)
		id := transmute([8]u8)report.instance
		if report.instance != 1 || report.result.kind != .Faulted ||
		   rt.request(handle, op, string(wrong[:])) != abi.DENIED ||
		   rt.wait_any([]int{handle}, 0) <= 0 ||
		   rt.request(handle, op, string(id[:])) != 0 ||
		   rt.wait_any([]int{handle}, 0) != 0 ||
		   rt.request(handle, op, "") != abi.WOULD_BLOCK ||
		   rt.request(handle, op, string(id[:])) != abi.WOULD_BLOCK || rt.close(handle) != 0 { rt.exit(1) }
	}
	rt.write("full diagnostic queue and retained service exits passed\r\n")
}

@(export=ODIN_OS == .Freestanding)
user_main :: proc "c" () -> ! {
	if rt.program() == "worker" { worker() }
	when ODIN_OS == .Freestanding { exercise_copy() }
	stats := rt.handle(protocol.STATS)
	launcher := rt.handle(protocol.LAUNCHER)
	output := rt.handle(protocol.OUTPUT)
	if stats < 0 || launcher < 0 || output < 0 || rt.handle(protocol.INPUT) != abi.NOT_FOUND { rt.exit(1) }
	exercise_reports()
	when RETIREMENT_TEST { exercise_retirement(stats) }
	if rt.invoke(abi.SYS_POWER, abi.FACTORY, abi.POWER_OFF, abi.VERSION) != abi.DENIED ||
	   rt.startup().private_pages != 0 ||
	   rt.invoke(abi.SYS_START, launcher, abi.USER_BASE, 0, 1) != abi.DENIED ||
	   rt.launch("scene") != abi.NOT_FOUND ||
	   !page_faulted(rt.launch("fault", "fill"), abi.PRIVATE_BASE) { rt.exit(1) }
	rt.write("private launch memory passed\r\n")
	baseline := rt.invoke(abi.SYS_STATS, stats)
	if baseline <= 0 ||
	   rt.invoke(abi.SYS_STATS, launcher) != abi.DENIED ||
	   rt.invoke(abi.SYS_STATS, output) != abi.DENIED ||
	   rt.request(launcher, protocol.WRITE, "") != abi.DENIED ||
	   rt.request(output, protocol.LAUNCH, "") != abi.DENIED ||
	   rt.launch("missing") != abi.NOT_FOUND { rt.exit(1) }
	// A malformed vector must fail before task creation and leave init usable.
	if rt.request(launcher, protocol.LAUNCH, "\x04echo\x01\x02x") != abi.INVALID ||
	   rt.request(launcher, protocol.LAUNCH, "\x05init\x00\x00") != abi.INVALID ||
	   rt.launch("console", "ignored") != abi.NOT_FOUND ||
	   rt.launch("shell") != abi.NOT_FOUND { rt.exit(1) }
	probe := rt.launch_with_output(output, "argument probe", "", "a  b", "say \"hi\"", "")
	if probe < 0 || !exited(probe) || rt.invoke(abi.SYS_STATS, stats) != baseline { rt.exit(1) }
	exercise_arguments(launcher)
	if rt.invoke(abi.SYS_STATS, stats) != baseline { rt.exit(1) }
	a := rt.launch_with_output(output, "spin", "A")
	b := rt.launch_with_output(output, "spin", "B")
	if a < 0 || b < 0 || a == b || !exited(a) || !exited(b) { rt.exit(1) }
	rt.write("preemption passed\r\n")
	// Fill every available wait slot. The next launch must fail before
	// creating an uncollectable child or terminating the launcher.
	handles: [abi.HANDLE_COUNT-5]int
	for &handle in handles {
		handle = rt.launch("fault")
		if handle < 0 { rt.exit(1) }
	}
	if rt.launch_with_output(output, "echo", "overflow") != abi.NO_SPACE { rt.exit(1) }
	// A value-only call still works at full capacity.
	rt.write("ordinary reply at capacity\r\n")
	for handle in handles {
		if !page_faulted(handle, abi.KERNEL_BASE) { rt.exit(1) }
	}
	rt.write("capacity recovered\r\n")
	for i in 0..<64 {
		child: int
		if i%2 == 0 {
			child = rt.launch_with_output(output, "echo", "cycle")
		} else {
			child = rt.launch("fault")
		}
		if child < 0 { rt.exit(1) }
		if i%4 == 0 {
			for j in 0..<3 { rt.invoke(abi.SYS_SLEEP_TICK) }
		}
		ok := exited(child) if i%2 == 0 else page_faulted(child, abi.KERNEL_BASE)
		if !ok || !wait_denied(child) ||
		   rt.invoke(abi.SYS_STATS, stats) != baseline { rt.exit(1) }
	}
	rt.write("64 cycles: frames and handles reclaimed\r\n")
	exercise_completion()
	exercise_capabilities(baseline, launcher, stats)
	exercise_io(launcher, output)
	exercise_lifetime(launcher)
	exercise_output(launcher, stats, baseline)
	rt.write("circular waits rejected\r\n")
	exercise_objects(launcher, stats, baseline)
	exercise_order(launcher)
	for { rt.invoke(abi.SYS_SLEEP_TICK) }
}

// A direct launch fills the message exactly. The selector and two counts
// use seven bytes, leaving 255 lengths and 250 distinct bytes of content.
exercise_arguments :: proc "contextless" (launcher: int) {
	bytes: [250]u8
	values: [255]string
	for &c, i in bytes {
		c = u8(i)
		values[i] = string(bytes[i:i+1])
	}
	// Check the wrapper's byte budget and init's independent count validation.
	values[254] = "!"
	if rt.launch("probe", ..values[:]) != abi.INVALID ||
	   rt.request(launcher, protocol.LAUNCH, "\x05probe\xff") != abi.INVALID { rt.exit(1) }
	values[254] = ""
	child := rt.launch("probe", ..values[:])
	if child < 0 || !exited(child, 255) { rt.exit(1) }
	rt.write("255 arguments preserved\r\n")
}
