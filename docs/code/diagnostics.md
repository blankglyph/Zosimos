# Test programs inside the guest

The image builder can substitute a test binary under an ordinary program's name. The trusted launch path determines the role. That is how `exercise` can have the shell's handles and how `fault` can test both recoverable and fatal failures.

## [user/probe/main.odin](../../user/probe/main.odin)

### [`probe.user_main`](../../user/probe/main.odin#L9)

Both the interactive shell and the scheduler test launch this program. The [full argument vector](../../user/probe/main.odin#L9-L21) leaves no room for an output offer. The child checks all 255 arguments and signals success through its exit code. See [how the parent constructs the vector](#exercise_arguments).

The [`fault-reader` case](../../user/probe/main.odin#L22-L36) receives a keyboard and a line editor without foreground control. It accepts one character and deliberately writes to the read-only startup page while more input is in flight.

For an ordinary launch, the [access checks](../../user/probe/main.odin#L37-L71) verify that an output grant gives no input, process control, display or device access. **[Lines 72–76](../../user/probe/main.odin#L72-L76)** then test two independent limits. The kernel rejects a 513-byte payload. A 257-byte WRITE reaches the console and fails its service limit.

```odin
rt.message()^ = abi.Message{op=protocol.WRITE, length=len(abi.Payload)+1}
if rt.invoke(abi.SYS_CALL, output) != abi.INVALID { rt.exit(1) }
// Console policy is narrower than the generic transport.
rt.message()^ = abi.Message{op=protocol.WRITE, length=protocol.MAX_WRITE+1}
if rt.invoke(abi.SYS_CALL, output) != abi.INVALID { rt.exit(1) }
```

**[Lines 77–95](../../user/probe/main.odin#L77-L95)** distinguish two binaries with the same diagnostic label and selectors that differ at byte 255. Under `argument probe`, they check that empty arguments, spaces and quotes survived reuse of the message page.

```odin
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
```

The [remaining cases](../../user/probe/main.odin#L96-L107) return signed exit codes or print the success marker. The [host harness](host.md) checks the exact transcript.

## [user/fault/main.odin](../../user/fault/main.odin)

### [`fault.user_main`](../../user/fault/main.odin#L10)

With ordinary mappings the test attempts a forbidden write to the startup page, stack guard, private region, device, display or kernel. The `instruction` case triggers an invalid instruction. With a private grid allocation the test first checks zeroing and writes every byte. `fill` then exits successfully, `nx` tries to execute the data and `end` writes just past the mapping. The last two must fault.

```odin
user_main :: proc "c" () -> ! {
	storage: rt.Args
	args := rt.args(&storage)
	if rt.startup().private_pages != 0 {
		if rt.startup().private_pages != protocol.GRID_PAGES || len(args) != 1 { rt.exit(1) }
		mem := cast(^[protocol.GRID_PAGES*abi.PAGE]u8)uintptr(abi.PRIVATE_BASE)
		for &value, i in mem[:] {
			if value != 0 { rt.exit(1) }
			value = u8(i%255+1)
		}
		for value, i in mem[:] { if value != u8(i%255+1) { rt.exit(1) } }
		switch args[0] {
		case "fill": rt.exit(0)
		case "nx":
			intrinsics.volatile_store(&mem[0], u8(0xc3)) // RET if execution were incorrectly allowed.
			run := cast(proc "c" ())rawptr(mem)
			run()
		case "end":
			intrinsics.volatile_store(cast(^u8)uintptr(abi.PRIVATE_BASE+len(mem)), u8(1))
		}
		rt.exit(1)
	}
	if len(args) == 1 && args[0] == "instruction" { intrinsics.trap() }
	if len(args) == 1 && args[0] == "fill" {
		intrinsics.volatile_store(cast(^u8)uintptr(abi.PRIVATE_BASE), u8(1))
	} else if len(args) == 1 && args[0] == "startup" {
		rt.startup().version = 0
	} else if len(args) == 1 && args[0] == "guard" {
		(cast(^u8)uintptr(abi.IMAGE_LIMIT))^ = 1
	} else if len(args) == 1 && args[0] == "device" {
		intrinsics.volatile_store(cast(^u32)uintptr(abi.DEVICE_BASE), u32(0))
	} else if len(args) == 1 && args[0] == "display" {
		intrinsics.volatile_store(cast(^u32)uintptr(abi.DISPLAY_BASE), u32(0))
	} else {
		(cast(^u8)uintptr(abi.KERNEL_BASE))^ = 1
	}
	rt.exit(1)
}
```

## [user/spin/main.odin](../../user/spin/main.odin)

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
	// Do actual work between reads. A turn can now end on a timer
	// interrupt or when syscall time exhausts the remaining budget.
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

## [user/exercise](../../user/exercise/)

### [`exercise.user_main`](../../user/exercise/main.odin#L61)

The scheduler image grants frame accounting in place of input. Test mismatched methods, malformed vectors, reserved names and direct launch of the argument probe without any shell parsing. Fill all 11 wait slots and check that ordinary console writes still work. Across 64 more launches, each result is collectable once and the frame count returns to baseline. The [completion checks](../../user/exercise/completion.odin) verify signed exit codes, wait failure and CPU exception metadata. The [capability tests](../../user/exercise/capabilities.odin) then run the same image as a worker with an explicitly delegated endpoint. The [lifetime exercise](../../user/exercise/lifetime.odin) cancels one worker's queued call, accepts a sibling's call to the same method and checks release on fault and stale handles after slot reuse.

```odin
user_main :: proc "c" () -> ! {
	if rt.program() == "worker" { worker() }
	when ODIN_OS == .Freestanding { exercise_copy() }
	stats := rt.handle(protocol.STATS)
	launcher := rt.handle(protocol.LAUNCHER)
	output := rt.handle(protocol.OUTPUT)
	if stats < 0 || launcher < 0 || output < 0 || rt.handle(protocol.INPUT) != abi.NOT_FOUND { rt.exit(1) }
	exercise_reports()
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
```

### [`exercise_arguments`](../../user/exercise/main.odin#L138)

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

### [`exercise_order`](../../user/exercise/order.odin#L23)

Two workers wait on a gate while a third queues a single request. The service opens the gate only after it sees receive readiness. It checks readiness five times before each polling receive. The single request must arrive first and all three workers must finish. [Guest test](../../user/exercise/order.odin).

[Back to the function index](README.md)
