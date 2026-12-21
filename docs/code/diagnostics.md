# Test programs inside the guest

The image builder can substitute a test binary under an ordinary program's name. The trusted launch path determines the role. That is how `exercise` can have the shell's handles and how `fault` can test both recoverable and fatal failures.

## [user/probe/main.odin](../../user/probe/main.odin)

### [`probe.user_main`](../../user/probe/main.odin#L9)

Verify forbidden operations and both length limits. The kernel rejects a 513-byte payload. A 257-byte WRITE reaches the console and fails its service limit. Under the selector `argument probe`, check the four exact arguments after the message page has been reused. Both the interactive shell and the scheduler test launch this image. The isolation scenario also compares two probe builds with identical diagnostic labels and selectors that differ at byte 255.

```odin
user_main :: proc "c" () -> ! {
	output := rt.handle(protocol.OUTPUT)
	storage: rt.Args
	args := rt.args(&storage)
	if rt.program() == "probe" && len(args) == 255 {
		if output != abi.NOT_FOUND { rt.exit(1) }
		for arg, i in args {
			if i < 250 {
				if len(arg) != 1 || arg[0] != u8(i) { rt.exit(1) }
			} else if arg != "" { rt.exit(1) }
		}
		rt.exit(255)
	}
	if output < 0 || rt.handle(protocol.INPUT) != abi.NOT_FOUND ||
	   rt.handle(protocol.LAUNCHER) != abi.NOT_FOUND || rt.handle(protocol.SERIAL) != abi.NOT_FOUND ||
	   rt.request(output, protocol.READ, "") != abi.DENIED ||
	   rt.invoke(abi.SYS_CALL, -1) != abi.DENIED ||
	   rt.invoke(abi.SYS_CREATE, abi.FACTORY) != abi.DENIED ||
	   rt.invoke(abi.SYS_MAKE_WAIT, output) != abi.DENIED ||
	   rt.invoke(abi.SYS_STATS, output) != abi.DENIED ||
	   rt.invoke(abi.SYS_IN, abi.PORT, 0) != abi.DENIED ||
	   rt.invoke(abi.SYS_REPLY) != abi.INVALID ||
	   rt.invoke(999) != abi.INVALID {
		rt.exit(1)
	}
	rt.message()^ = abi.Message{op=protocol.WRITE, length=len(abi.Payload)+1}
	if rt.invoke(abi.SYS_CALL, output) != abi.INVALID { rt.exit(1) }
	// Console policy is narrower than the generic transport.
	rt.message()^ = abi.Message{op=protocol.WRITE, length=protocol.MAX_WRITE+1}
	if rt.invoke(abi.SYS_CALL, output) != abi.INVALID { rt.exit(1) }
	// The host compares every selector byte and the independently built target.
	if len(rt.program()) == 255 {
		start := rt.startup()
		if string(start.label[:start.label_len]) != "shell" || len(args) != 0 { rt.exit(1) }
		when #config(ALTERNATE_PROBE, false) {
			rt.write("second: ")
		} else {
			rt.write("first: ")
		}
		rt.write(rt.program())
		rt.write("\r\n")
		rt.exit(0)
	}
	if rt.program() == "argument probe" {
		if len(args) != 4 || args[0] != "" || args[1] != "a  b" ||
		   args[2] != "say \"hi\"" || args[3] != "" { rt.exit(1) }
		rt.write("arguments preserved\r\n")
		rt.exit(0)
	}
	if len(args) == 1 {
		switch args[0] {
		case "negative": rt.exit(-6)
		case "denied": rt.exit(abi.DENIED)
		case "minimum": rt.exit(min(int))
		case "maximum": rt.exit(max(int))
		}
	}
	if rt.program() != "probe" || len(args) != 0 { rt.exit(1) }
	rt.write("access checks passed\r\n")
	rt.exit(0)
}
```

### [`fault.user_main`](../../user/fault/main.odin#L9)

A single argument selects the read-only startup page, stack guard or an invalid instruction. The default targets a supervisor page. The test expects a fault before exit.

```odin
user_main :: proc "c" () -> ! {
	storage: rt.Args
	args := rt.args(&storage)
	if len(args) == 1 && args[0] == "instruction" { intrinsics.trap() }
	if len(args) == 1 && args[0] == "startup" {
		rt.startup().version = 0
	} else if len(args) == 1 && args[0] == "guard" {
		(cast(^u8)uintptr(abi.IMAGE_LIMIT))^ = 1
	} else {
		(cast(^u8)uintptr(abi.KERNEL_BASE))^ = 1
	}
	rt.exit(1)
}
```

### [`report`](../../user/spin/main.odin#L6)

Combine the name, worker argument and status into one write so the two workers cannot interleave within a line.

```odin
report :: proc "contextless" (suffix: string) {
	buf: [32]u8
	storage: rt.Args
	args := rt.args(&storage)
	name := rt.program()
	if len(args) != 1 || len(name)+1+len(args[0])+len(suffix) > len(buf) { rt.exit(1) }
	n := copy(buf[:], transmute([]u8)name)
	buf[n] = ' '
	n += 1
	n += copy(buf[n:], transmute([]u8)args[0])
	n += copy(buf[n:], transmute([]u8)suffix)
	rt.write(string(buf[:n]))
}
```

### [`spin.user_main`](../../user/spin/main.odin#L21)

The workers compute until five preemptions have elapsed. Reading the counter does not yield. The host requires both workers to start before either finishes.

```odin
user_main :: proc "c" () -> ! {
	report(" started\r\n")
	// A stats syscall returns to the same task. Only a timer interrupt can
	// schedule another process inside this loop. Do actual work between reads.
	start := rt.invoke(abi.SYS_STATS)
	value := u64(start)+1
	for rt.invoke(abi.SYS_STATS) < start+5 {
		for i in 0..<100_000 { value = (value * 1664525 + 1013904223) ~ (value>>16) }
	}
	if value == 0 { rt.exit(1) }
	report(" finished\r\n")
	rt.exit(0)
}
```

### [`exercise.user_main`](../../user/exercise/main.odin#L31)

The scheduler image grants frame accounting in place of input. Test mismatched methods, malformed vectors, reserved names and direct launch of the argument probe without any shell parsing. Fill all 11 wait slots and check that ordinary console writes still work. Across 64 more launches, each result is collectable once and the frame count returns to baseline. The [completion checks](../../user/exercise/completion.odin) verify signed exit codes, wait failure and CPU exception metadata. The [capability tests](../../user/exercise/capabilities.odin) then run the same image as a worker with an explicitly delegated endpoint. The [lifetime exercise](../../user/exercise/lifetime.odin) cancels one worker's queued call, accepts a sibling's call to the same method and checks release on fault and stale handles after slot reuse.

```odin
user_main :: proc "c" () -> ! {
	if rt.program() == "worker" { worker() }
	stats := rt.handle(protocol.STATS)
	launcher := rt.handle(protocol.LAUNCHER)
	output := rt.handle(protocol.OUTPUT)
	if stats < 0 || launcher < 0 || output < 0 || rt.handle(protocol.INPUT) != abi.NOT_FOUND { rt.exit(1) }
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
	handles: [11]int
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
```

### [`exercise_arguments`](../../user/exercise/main.odin#L101)

Launch `probe` directly. A 513-byte request fails in the native wrapper. A forged count of 255 with no lengths reaches init and fails validation. The following 512-byte request contains 250 one-byte arguments, starting with NUL, and five empty strings. The child verifies that it has no output, compares each value and exits with code 255. The parent checks that result, prints the marker and checks the free frame count.

```odin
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
```

### [`exercise_output`](../../user/exercise/output.odin)

[`output_worker`](../../user/exercise/output.odin#L11) checks every startup slot above SELF. With no grants it reports a failed write through its exit code. With one delegated output it verifies READ denial, sends binary data and attempts another write. The parent revokes the delegation while this call is still queued. The child reports CLOSED on that call and a retry.

The [full launch](../../user/exercise/output.odin) gives echo seven named READ copies and puts output last. The tags and labels use 15 bytes. The selector, counts and two argument lengths use eight more. The sink has to receive 489 binary argument bytes, the separating space and CRLF. A 490th argument byte must fail at launch. Both retained endpoints must report all copies released after exit.

The [sink](../../user/exercise/output.odin#L37) waits for either incoming work or child exit. It compares the exact data before acknowledging a write. The same parent retains a usable endpoint after revoking descendants and runs `echo` with it. The host checks the serial transcript for unexpected output throughout the exercise.

The [circular wait checks](../../kernel/deadlock_test.odin) refuse a callback to an accepted client, preserve the reply and refuse both forms of premature child wait. The runtime then captures `echo` output on the same wait handle and checks a second launch with a three-byte destination.

### [`exercise_objects`](../../user/exercise/object_clients.odin#L92)

The scheduler fixture hosts a [two-byte service](../../user/exercise/objects.odin) with three simultaneous bindings. The writer and reader for A and the writer for B each have a distinct method and retained root. Each client gets just its session endpoint. An intermediate task also receives launch authority and passes the read-only session on to a separate client, dropping its own copy. A counted argument carries two 64-bit method numbers, including one for which the worker lacks an endpoint. The worker checks the full startup table and duplicates its grant.

[`object_request`](../../user/exercise/objects.odin) matches the complete method, checks the claimed target, validates the request shape and checks write permission before modifying state. [Host tests](../../user/exercise/objects_test.odin) also try methods with identical low words, malformed operations and an old method after reuse.

The service compares both bytes before and after each rejected request. The [guest checks](../../user/exercise/object_clients.odin) also compare both final values after calls rejected by the kernel. The fixture refuses to retire A's writer while a write is queued. It revokes the writer's descendants and checks that B's writer and A's reader survive.

For 20 rounds the client faults with two handles still open. After observing release, the service closes its root, clears the binding and assigns the same slot to B with a fresh method. The next client forces local handle reuse, checks stale access and closes both handles. Each round must return to the original free-frame count.

[Back to the function index](README.md)

### [`exercise_order`](../../user/exercise/order.odin#L23)

Two workers wait on a gate while a third queues a single request. The service opens the gate only after it sees receive readiness. It checks readiness five times before each polling receive. The single request must arrive first and all three workers must finish. [Guest test](../../user/exercise/order.odin).
