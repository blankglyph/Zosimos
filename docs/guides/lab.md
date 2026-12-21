# Three experiments with Zosimos

## 1. Trace a command

Run `make run` in a terminal. Wait for `zosimos> `, type `echo hello`, then type `help`. Ctrl+C stops the emulator. Compare [the shell's run procedure](../../user/shell/main.odin) with [the echo entry point](../../user/echo/main.odin). Only one of those commands needs a new address space.

Run `make test` from the project root. It runs [312 host tests in 18 packages](../manual/16-testing.md#162-host-tests), then boots 15 QEMU scenarios. The [harness](../../tools/test.py) checks serial transcripts under deadlines. It uses a separate disk for modified images, so test programs stay out of the ordinary boot archive.

| Selected host tests | What they check |
|---|---|
| [3 GOP tests](../../loader/graphics_test.odin) and [2 kernel handoff tests](../../kernel/boot_test.odin) | Padded rows, pixel formats, address bounds, headless startup, version checks and scanout page reservation |
| [1 display grant test](../../kernel/boot_test.odin), [5 display service tests](../../user/display/display_test.odin) and [4 terminal display tests](../../shared/terminal/display_test.odin) | Pixel BAR bounds, invalid rectangles, tile limits, padding, channel order, editing, wrap, scrolling, service loss and same-mode repaint |
| [1 DMA range test](../../kernel/virtio_gpu_test.odin) and [9 Virtio-GPU tests](../../user/display/virtio_test.odin) | Physical range limits, PCI capabilities, mode bounds, matching fences, split backing and alternating damage |
| [1 device slot test](../../kernel/boot_test.odin) and [3 keyboard tests](../../user/compositor/keymap_test.odin) | Keyboard and block device separation, modifier keys, repeat events and shortcuts |
| [5 grid editing tests](../../shared/terminal/line_test.odin) | Prompt protection, soft wraps, caret movement, invalid requests and overflow. Run `make test-grid` to check the [normal Q35 image and recovery fixture](../../tools/test_grid.py#L294) using virtual key events and screenshots. |
| [4 compositor tests](../../user/compositor/recovery_test.odin) | Atomic layout updates, stale generations, changed outputs, first-frame validation and overlapping surfaces. Run `make test-display` for the [guest restart test](../../tools/test_display.py#L280). |
| [5 terminal protocol tests](../../shared/terminal/session_test.odin) | UTF-8 boundaries, inert control characters, malformed input, packet limits and typed edits |
| [5 terminal text tests](../../shared/terminal/text_test.odin) | Multi-write graphemes, byte-exact rows, soft wraps, size limits and snapshot validation |
| [3 text shaping tests](../../shared/shape/shape_test.odin) | Whole-run fallback, sequence handling, capacity errors and UTF-8 source boundaries. See [the optional guest test](../../tools/test_terminal_shaping.py) for HarfBuzz. |
| [5 flow and session type tests](../../shared/terminal/flow_test.odin) | Read-only discovery, splits across writes, paragraph bounds, word wrapping and typed snapshots. Run `make test-terminal-session` for [switching and reflow](../../tools/test_display.py#L394). |
| [4 terminal snapshot tests](../../shared/terminal/snapshot_test.odin) | Consistent multi-message screens, stale and malformed replies, cancellation by a new read and visible cells only. Run `make test-terminal-session` for [detachment and reattachment](../../tools/test_display.py#L394). |
| [10 frame tests](../../user/compositor/frame_test.odin) and [3 input tests](../../user/compositor/input_test.odin) | Complete-frame publication, cancellation, stale release, hit testing, focus changes, held keys and queue limits. The [guest input test](../../tools/test_display.py#L280) uses synthetic keys. |
| [3 image tests](../../shared/image/image_test.odin) | ELF and archive boundaries, truncation and overlap |
| [3 catalog tests](../../shared/catalog/catalog_test.odin) | Exact selection, malformed entries, duplicates and reserved boot roles |
| [3 launch tests](../../shared/protocol/launch_test.odin) and [7 grant tests](../../shared/protocol/grants_test.odin) | Counted strings, 255 versus 256 arguments, exact payload fit with grant labels, malformed vectors and full-width offers |
| [6 IPC tests](../../kernel/ipc_test.odin) | Method matching, reply capacity and wait transfer |
| [8 capability tests](../../kernel/capability_test.odin) and [3 lifetime tests](../../kernel/lifetime_test.odin) | Copy, move, checked acceptance, offer order, owner loss, stale handles and revocation scope |
| [6 event tests](../../kernel/events_test.odin) and [1 completion test](../../kernel/completion_test.odin) | Simultaneous receive and exit, revoked queued calls, invalid watches, closure and both wait orders |
| [2 object tests](../../user/exercise/objects_test.odin) | Full-width session lookup, read-only and forged target denials, malformed requests and retired methods |
| [2 queue tests](../../shared/terminal/queue_test.odin) | Empty reads, backpressure and wraparound |
| [1 storage protocol test](../../shared/storage/protocol_test.odin) and [9 volume tests](../../shared/store/volume_test.odin) | Names, wire validation, conflicts and recovery |
| [10 v2 codec tests](../../shared/store_v2/record_test.odin) | Record layouts, validation and inline capacity limits |

| Log under `build/` | What to look for |
|---|---|
| `normal.log` | The typed command, exactly one output line, a new prompt, editing, whitespace, input limits and unknown names. |
| `isolation.log` | A full 256-byte command uses all 128 shell word slots. Two probes report distinct 255-byte selectors despite sharing the label `shell`. A write-only app cannot read, open ports or create tasks. The shell prints signed exit codes including −6 and −2. Three protected writes and one invalid instruction produce faults. The next echo still works. |
| `scheduler.log` | Look for `255 arguments preserved` from the direct launch of a full 512-byte request. Workers overlap. Ordinary replies succeed with 27 waits outstanding. The table recovers and 64 alternating successful and faulting children return the frame count to its baseline. Check the eight markers below. |
| `events.log` | A [test shell](../../user/events/main.odin) observes child exit before any key arrives. A second writer prints during a blocking read. The host sends one byte only after seeing both writes. |
| `recovery.log` | The [test shell](../../user/shell/recovery.odin) checks its startup grants on every start. A clean exit, a page fault and an ordinary exit with code −6 each lead to a fresh prompt and a successful echo. The final page fault exhausts the budget. The worker first calls the live shell, waits for CLOSED, delays 20 ms and then launches and collects echo before the next prompt. After the final fault the host triggers another worker launch only after the disabled message. |
| `crash-loop.log` and `missing-shell.log` | Four faults or four failed starts, one disabled message and no more attempts during the observation window. |
| `shell-reclaim.log` | A test build expands the budget to 20 attempts. With no other clients, each fault must restore the free-frame baseline and leave the consumed wait unusable. |
| `fatal-console.log` and `fatal-init.log` | A page fault and the essential service's name, followed by a halted guest. |
| `missing.log` and `corrupt.log` | The firmware application reports the missing kernel or invalid archive checksum before the handoff. |

After a successful run, inspect the end of the scheduler scenario. The following command selects the markers without printing the 700-byte output test.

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

The [output exercise](../../user/exercise/output.odin) checks completion codes for missing and revoked output. Its private sink checks every byte, including a NUL. The host requires the serial stream between the lifetime and output markers to be empty.

The scheduler image runs [exercise](../../user/exercise/main.odin) as the shell. A test build of init grants it frame statistics in place of input. Two [workers](../../user/spin/main.odin) compute between reads of their preemption counts. Their stats calls return to the same task. The timer makes the counts advance.

If a test times out, look at the last complete serial line. A firmware error points to the image or loader. A kernel exception points to the CPU or memory setup. A prompt that stops after a request often means the client is waiting for a missing reply.

## 2. Stop at the firmware handoff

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

## 3. Add a native command

Create `user/hello/main.odin` with the following content.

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

Append `hello` to `PROGRAMS` in the Makefile. Run `make run` and type `hello`. The generic rule links the executable. The builder indexes `hello` under a private archive key. Init resolves the exact selector and the shell delegates its own output handle. From another launcher, use `rt.launch_with_output(sink, "hello")` to select a destination. A plain `rt.launch("hello")` supplies no output, so this example exits with code 1. The built-in help text is maintained by the shell. If keeping this command, update that text and its expected transcript in the normal test.

Try the following transcript. The empty brackets show that the shell preserved the second argument.

```text
zosimos> hello "one  two" ""
hello[one  two][]
```

The exact selector and arguments live on the read-only startup page, so repeated writes leave them intact. Each WRITE carries up to 256 bytes. `rt.write_all` retries an unacknowledged suffix on backpressure. This example exits on failure. A program that can recover should also keep the returned byte count to avoid repeating an accepted prefix.
