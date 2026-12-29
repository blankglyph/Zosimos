# Serial diagnostics and bundled commands

## Serial logs

On the [serial boot](../../README.md#serial-shell), the prompt and the characters you type come from the [shell](../../user/shell/main.odin). The shell handles `help` itself. The reply to `echo hello` comes from [a separate process](../../user/echo/main.odin). A log that ends after the typed line tells you that input worked, but leaves launch and output unconfirmed.

`make test` runs the [host checks](../manual/16-testing.md#162-host-tests) and 15 QEMU scenarios. The [harness](../../tools/test.py) compares serial output under deadlines and builds separate images for scenarios that replace programs. The following logs help locate the last successful operation.

| Log under `build/` | What to look for |
|---|---|
| `normal.log` | The typed command, exactly one output line, a new prompt, editing, whitespace, input limits and unknown names. |
| `isolation.log` | A full 256-byte command uses all 128 shell word slots. Two probes report distinct 255-byte selectors despite sharing the label `shell`. A write-only app cannot read, open ports or create tasks. The shell prints signed exit codes including −6 and −2. Three protected writes and one invalid instruction produce faults. The next echo still works. |
| `scheduler.log` | Look for `255 arguments preserved` from the direct launch of a full 512-byte request. Workers overlap. Ordinary replies succeed with 27 waits outstanding. The table recovers and 64 alternating successful and faulting children return the frame count to its baseline. Check the eight markers below. |
| `events.log` | A [test shell](../../user/events/main.odin) observes child exit before any key arrives. A second writer prints during a blocking read. The host sends one byte only after seeing both writes. |
| `recovery.log` | The [test shell](../../user/shell/recovery.odin) checks its startup grants on every start. A clean exit, a page fault and an ordinary exit with code −6 each lead to a fresh prompt and a successful echo. The final page fault exhausts the budget. The worker first calls the live shell, waits for CLOSED, delays 20 ms and then launches and collects echo before the next prompt. After the final fault the host triggers another worker launch only after the disabled message. |
| `crash-loop.log` and `missing-shell.log` | Four faults or four failed starts, one disabled message and no more attempts during the observation window. |
| `shell-reclaim.log` | A test build expands the budget to 20 attempts. With no other clients, each fault must restore the free-frame baseline and leave the consumed wait unusable. |
| `recovery-capacity-live.log` and `recovery-capacity-exits.log` | Other tasks occupy ordinary slots or leave exits waiting for collection. A replacement shell still accepts a command. |
| `unread-reports.log` | Shell replacements and independent commands continue while the console leaves diagnostics unread. |
| `fatal-console.log` and `fatal-init.log` | A page fault and the essential service's name, followed by a halted guest. |
| `missing.log` and `corrupt.log` | The firmware application reports the missing kernel or invalid archive checksum before the handoff. |

This filter selects the scheduler markers without printing the 700-byte output test.

```sh
grep -E '^(structured completion|capability transfer and cleanup|named grants and fallible I/O|branch revocation and lifetime|explicit output|object .*) passed' build/scheduler.log
```

| Marker | Evidence |
|---|---|
| `structured completion passed` | [Completion](../../user/exercise/completion.odin) checks fault details and rejects a stale fault address on another exception. |
| `capability transfer and cleanup passed` | [Transfer](../../user/exercise/capabilities.odin) exercises revocation, close and owner death with both exit orders. |
| `named grants and fallible I/O passed` | [I/O](../../user/exercise/io.odin) checks three named grants, a short write, retry after backpressure and failure with the accepted count intact. The host checks all 700 output bytes. |
| `branch revocation and lifetime passed` | [Lifetime](../../user/exercise/lifetime.odin) checks sibling isolation, release after a fault and rejection of stale handles after slot reuse. |
| `explicit output passed` | Silent launch, redirected writes, revocation and failure rollback. A redirected echo uses all eight offers and all 512 bytes. One additional argument byte fails. |
| `object isolation and read-only access passed` | An A-only worker writes A, fails to redirect a read or write to B even with B's method, and a separate A reader cannot write even after delegation through an intermediate task. |
| `object delegation and revocation passed` | Revoking A's writer cancels a queued write from a duplicate. B's writer and A's reader still work. |
| `object reuse and fault cleanup passed` | Twenty rounds alternate a worker fault with explicit close. The service reuses the slot for B, rejects stale authority and checks both bytes and the free-frame baseline. |

The [output test](../../user/exercise/output.odin) checks completion codes for missing and revoked output. Its private sink checks every byte, including a NUL. The host requires the serial stream between the lifetime and output markers to be empty.

The scheduler image runs [exercise](../../user/exercise/main.odin) as the shell. A test build of init grants it frame statistics in place of input. Two [workers](../../user/spin/main.odin) compute between reads of their preemption counts. A timer interrupt or a system call that exhausts the current turn can advance the count. The [host check](../../tools/test.py) requires both workers to start before either finishes. For timer evidence, check `events.log` for `wait snapshots and deadlines passed` and `idle clock advanced`. On `make test-q35`, also look for `Zosimos kernel: Q35 local timer` at startup.

If a test times out, look at the last complete serial line. A firmware error points to the image or loader. A kernel exception points to the CPU or memory setup. A prompt that stops after a request often means the client is waiting for a missing reply.

## Firmware handoff in GDB

Start the VM in one terminal.

```sh
make debug
```

In a second terminal in the project directory, run the following commands. Use a hardware breakpoint so the loader cannot overwrite the breakpoint when it copies the kernel into RAM.

```sh
gdb -nx build/kernel.elf
```

```text
target remote build/gdb.sock
hbreak *kernel_main
continue
info registers rip rdi rsp
x/9gx $rdi
detach
quit
```

Before `continue`, the virtual CPU is at the firmware reset vector. At kernel entry RDI points to the boot structure. The first seven words are magic, version, memory-map address, map byte size, descriptor stride, archive address and archive byte size. The next two are the kernel entry and segment count. Match them with [the Boot and Image declarations](../../shared/abi/abi.odin). The compiler builds optimized code with debug symbols, so a source breakpoint may appear in an inlined function.

For a fault instruction address in a serial log, use `addr2line -f -e build/kernel.elf ADDRESS` or `objdump -d build/kernel.elf`. For a user fault, substitute that program's ELF. Multiple user programs share the same virtual addresses, so choose the image for the process that faulted. GDB requires permission to use a local Unix socket. Normal tests communicate through pipes.

## Bundled commands

A bundled command is part of the boot archive. Its public selector and its private archive key serve different purposes. The shell uses the selector. Init looks up the corresponding key in the validated application index. [Installed commands](local-applications.md) have a separate registration path.

For example, this implementation of `user/hello/main.odin` prints the selector and brackets each argument.

```odin
package hello

import "os:protocol"
import rt "os:native"

emit :: proc "contextless" (output: int, text: string) {
	_, status := rt.write_all(output, text)
	if status != 0 { rt.exit(1) }
}

@(export)
user_main :: proc "c" () -> ! {
	output := rt.handle(protocol.OUTPUT)
	if output < 0 { rt.exit(1) }
	emit(output, rt.program())
	storage: rt.Args
	for arg in rt.args(&storage) {
		emit(output, "[")
		emit(output, arg)
		emit(output, "]")
	}
	emit(output, "\r\n")
	rt.exit(0)
}
```

Adding `hello` to `PROGRAMS` in the [Makefile](../../Makefile) includes it in the next `make run` image. The shell supplies its output grant. Other launchers can use `rt.launch_with_output(sink, "hello")` to choose a destination. A plain `rt.launch("hello")` supplies no output, so this implementation exits with code 1. Changes to the shell’s built-in help also need a corresponding [transcript update](../../tools/test.py).

In this example the empty brackets show that the shell preserved the second argument.

```text
zosimos> hello "one  two" ""
hello[one  two][]
```

The exact selector and arguments live on the read-only startup page, so repeated writes leave them intact. Each WRITE carries up to 256 bytes. `rt.write_all` retries an unacknowledged suffix on backpressure. This example exits on failure. A program that can recover should also keep the returned byte count to avoid repeating an accepted prefix.
