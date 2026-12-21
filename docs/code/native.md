# Native calls from user space

User programs import `os:native` as `rt`. The wrappers use two fixed addresses in the calling task. The startup page stays read-only for the task's lifetime. Incoming and outgoing messages reuse the same writable page.

## [shared/native/native.odin](../../shared/native/native.odin)

### [`invoke`](../../shared/native/native.odin#L7)

Enters the kernel with a syscall number and up to four machine-word arguments. Omitted arguments default to zero. The return word can hold a value, a handle or a negative error code.

In `arch/x86_64/syscall.asm` [lines 4–9](../../arch/x86_64/syscall.asm#L4-L9), the System V arguments start in `RDI, RSI, RDX, RCX, R8`. The stub saves the number in `RAX` and shifts the four remaining values into `RDI, RSI, RDX, RCX` in that order. This preserves each value before overwriting its register.

```nasm
invoke:
    mov rax, rdi
    mov rdi, rsi
    mov rsi, rdx
    mov rdx, rcx
    mov rcx, r8
```

On **[lines 10–11](../../arch/x86_64/syscall.asm#L10-L11)**, `int 0x80` enters vector 128. When the kernel eventually resumes this task, `RAX` holds the result and `ret` returns it to the Odin caller. EXIT never reaches that return.

```nasm
int 0x80
ret
```

[Assembly implementation](../../arch/x86_64/syscall.asm#L4)

### [`startup`](../../shared/native/native.odin#L10)

Returns a typed view of the current task's startup record at `abi.STARTUP` (`0x401ff000`). The cast converts a fixed address to a pointer. The kernel filled this page during `prepare_stack` and mapped it read-only, so assigning through the pointer faults even though its Odin type permits a write.

```odin
startup :: proc "contextless" () -> ^abi.Startup {
	return cast(^abi.Startup)uintptr(abi.STARTUP)
}
```

### [`message`](../../shared/native/native.odin#L14)

Returns a pointer to this task's writable message page at `abi.BUFFER` (`0x401fe000`). Only the leading `abi.Message` is visible through this type. Requests, replies and receives reuse these bytes. Copy anything you need to keep before the next operation overwrites them.

```odin
message :: proc "contextless" () -> ^abi.Message {
	return cast(^abi.Message)uintptr(abi.BUFFER)
}
```

### [`launch_data`](../../shared/native/native.odin#L25)

The kernel bootstraps init without a launch vector. For every other task the runtime decodes a counted selector and arguments from the read-only startup data. Only the caller of `args` supplies descriptor storage.

```odin
launch_data :: proc "contextless" (storage: ^Args = nil) -> (string, int) {
	start := startup()
	if start.bundle_size != 0 { return "init", 0 }
	selector, args, ok := protocol.decode_launch(start.data[:start.data_len], storage)
	if !ok { exit(1) }
	return selector, int(args[0])
}
```

### [`program`](../../shared/native/native.odin#L33)

Returns the exact selector, including spaces. Changing the diagnostic label has no effect on this value.

```odin
program :: proc "contextless" () -> string {
	selector, _ := launch_data()
	return selector
}
```

### [`args`](../../shared/native/native.odin#L38)

Provide a local `rt.Args` array for up to 255 descriptors. This uses 4,080 bytes on x86-64. Each argument points into the startup page. An empty argument still occupies a descriptor.

```odin
args :: proc "contextless" (storage: ^Args) -> []string {
	_, count := launch_data(storage)
	return storage[:count]
}
```

### [`exit`](../../shared/native/native.odin#L43)

Ends the current task with the supplied status. `SYS_EXIT` transfers control to `finish`, which reports an ordinary child's status or stops the session for an essential task. The empty loop ensures that even an unexpected syscall return cannot fall through from a `-> !` procedure.

```odin
exit :: proc "contextless" (code: int) -> ! {
	invoke(abi.SYS_EXIT, code)
	for {}
}
```

### [`receive_offers`](../../shared/native/native.odin#L48)

Receive the message and the kernel-verified count of offered endpoints. The receiver can accept them in order or ignore them. With `poll=true` a nil message means there was no caller. A real message can have zero offers.

```odin
receive_offers :: proc "contextless" (poll := false) -> (^abi.Message, int) {
	count := invoke(abi.SYS_RECEIVE, abi.SELF, abi.RECEIVE_POLL if poll else 0)
	if poll && count == abi.WOULD_BLOCK { return nil, 0 }
	if count < 0 || count > abi.MAX_OFFERS { exit(1) }
	return message(), count
}
```

### [`receive`](../../shared/native/native.odin#L55)

Waits on this task's own receive handle (`SELF`). A successful return means the kernel has placed a request in the message page. The returned pointer aliases that page until it is reused. The server must reply before accepting another call. A failed receive terminates the task with code 1.

```odin
receive :: proc "contextless" () -> ^abi.Message {
	m, _ := receive_offers()
	return m
}
```

### [`reply`](../../shared/native/native.odin#L60)

Answers the current caller using the message page and `status`. Omitting `transfer` sends an ordinary result or a service error. A nonzero transfer moves an endpoint or wait handle on a capability reply.

```odin
reply :: proc "contextless" (status: int, transfer: int = 0) {
	rc := try_reply(status, transfer)
	// An accepted client may have been terminated. Nothing moved.
	if rc == abi.ABANDONED && transfer > 0 { close(transfer) }
	if rc != 0 && rc != abi.ABANDONED { exit(1) }
}
```

A negative service status can be a successful reply. If the client disappeared, the kernel returns `ABANDONED` without moving the handle. This wrapper closes any proposed transfer. Other failures of `try_reply` cause exit with code 1.

### [`request`](../../shared/native/native.odin#L67)

Builds an outgoing message and blocks for the endpoint's reply. Returns the result supplied by the kernel or service, including a wait handle for a successful launch.

**[Lines 68–71](../../shared/native/native.odin#L68-L71)** reject text longer than 512 bytes before touching the page. Assigning a fresh `abi.Message` sets the operation and length and clears the payload. Then `copy` transfers the string's bytes. The source must survive that assignment, so do not pass a string backed by this same page.

```odin
m := message()
if offer < 0 || len(text) > len(m.bytes) { return abi.INVALID }
m^ = abi.Message{op=op, length=u64(len(text))}
copy(m.bytes[:], transmute([]u8)text)
```

**[Lines 72–74](../../shared/native/native.odin#L72-L74)** invoke CALL on `handle`. An optional offer goes in the [handle list](../../shared/native/native.odin#L18) and the syscall receives its count. The reply replaces the request in the page. A caller expecting data reads it with `message()` after checking the result.

```odin
if offer == 0 { return invoke(abi.SYS_CALL, handle) }
handle_list()[0] = u64(offer)
return invoke(abi.SYS_CALL, handle, 1)
```

### [`handle`](../../shared/native/native.odin#L77)

Look up an exact startup label and confirm the original slot has not been released or moved. A slot retained after revocation can still be closed.

```odin
handle :: proc "contextless" (name: string) -> int {
	slot := protocol.find_grant(startup(), name)
	if slot < 0 { return slot }
	return invoke(abi.SYS_STARTUP_HANDLE, slot)
}
```

### [`launch`](../../shared/native/native.odin#L85)

[`launch_on`](../../shared/native/native.odin#L95) selects the launcher handle and optionally offers up to eight named endpoints. Plain `launch` uses the default launcher with no offers. [`launch_with_output`](../../shared/native/native.odin#L90) offers a specific write endpoint. It costs one offer slot and one payload byte. Pass the executable selector and arguments separately. The [launch encoder](../../shared/protocol/grants.odin) checks the limits before writing a local message. This keeps input backed by the IPC page valid during encoding. Success returns a one-use wait handle. A negative result describes a failed request.

```odin
launch :: proc "contextless" (name: string, arguments: ..string) -> int {
	return launch_on(handle(protocol.LAUNCHER), nil, name, ..arguments)
}

// Delegate exactly the supplied endpoint. Plain launch offers nothing.
launch_with_output :: proc "contextless" (output: int, name: string, arguments: ..string) -> int {
	if output < 0 { return output }
	return launch_on(handle(protocol.LAUNCHER), []Grant{{protocol.OUTPUT, output}}, name, ..arguments)
}

launch_on :: proc "contextless" (launcher: int, grants: []Grant, name: string, arguments: ..string) -> int {
	return launch_request(launcher, protocol.LAUNCH, grants, name, arguments)
}

launch_request :: proc "contextless" (launcher: int, method: u64, grants: []Grant, name: string, arguments: []string) -> int {
	if launcher < 0 { return launcher }
	request: abi.Message
	offers, ok := protocol.encode_request(&request, grants, name, arguments)
	if !ok { return abi.INVALID }
	request.op = method
	message()^ = request
	handle_list()^ = offers
	return invoke(abi.SYS_CALL, launcher, len(grants), abi.REPLY_HANDLE)
}

```

### [`capture_output`](../../shared/native/io.odin)

[Collect a child’s output and completion](abi.md#choosing-output) on a dedicated receiver. The helper watches SELF and the child, uses a polling receive after readiness, rejects unexpected methods and offers, acknowledges only copied bytes and collects the exit even after buffer exhaustion. Use a separate application buffer. Multiplexed services must dispatch other methods themselves.

### [`wait`](../../shared/native/native.odin#L111)

An admitted wait consumes the wait handle returned by `launch`. A [circular wait](abi.md#circular-waits) returns DEADLOCK and keeps the handle usable. A failed WAIT returns a cleared record and a negative status. On success copy the [tagged result](abi.md#structured-process-completion) from the private buffer before any subsequent wait or staging operation. A second wait on the now-empty slot returns `abi.DENIED`.

```odin
// Copy the result before the next WAIT or use of the staging page.
wait :: proc "contextless" (handle: int) -> (abi.Completion, int) {
	rc := invoke(abi.SYS_WAIT, handle)
	if rc != 0 { return {}, rc }
	result := cast(^abi.Completion)uintptr(abi.BUFFER + abi.COMPLETION_OFFSET)
	return result^, 0
}
```

### [`grant_endpoint`](../../shared/native/native.odin#L119)

Installs an endpoint in a building task. The grantor selects a target, a full-width method and whether a successful reply must move a capability. The conversion to a signed syscall argument preserves every bit of the method.

```odin
grant_endpoint :: proc "contextless" (child, slot, source: int, op: u64, reply_cap := false) -> int {
	number := abi.SYS_GRANT
	if reply_cap { number = abi.SYS_GRANT_WITH_REPLY_CAP }
	return invoke(number, child, slot, source, int(op))
}
```

## [shared/native/io.odin](../../shared/native/io.odin)

### [`write`](../../shared/native/io.odin#L38)

Resolve the named output and return both the byte count and status. A nonempty write without output returns `(0, abi.NOT_FOUND)`. [Write retries](abi.md#fallible-console-io) preserve the acknowledged prefix across multiple requests.

```odin
write :: proc "contextless" (text: string) -> (int, int) {
	return write_all(handle(protocol.OUTPUT), text)
}
```

### [`terminal_edit`](../../shared/native/io.odin#L75)

Send a typed operation using the [graphical terminal's editing grant](abi.md#graphical-terminal-io). Require a value reply and reject unexpected data. The shell keeps this grant when launching an output-only command.

### [`terminal_layout`](../../shared/native/io.odin#L84)

Query a [terminal discovery grant](abi.md#graphical-terminal-io). Check the returned status before using the layout. The diagnostic supervisor verifies the type when the session starts. The query cannot read the session text.

### [`read`](../../shared/native/io.odin#L123)

Return the available prefix as soon as data arrives. When the queue is empty, wait for readiness outside the request. A competing reader can consume the data before the retry.

```odin
read :: proc "contextless" (input: int, dst: []u8) -> (int, int) {
	for {
		n, rc := try_read(input, dst)
		if rc != abi.WOULD_BLOCK { return n, rc }
		if status := wait_any([]int{input}); status < 0 { return 0, status }
	}
}
```

### Partial progress

[`try_write`](../../shared/native/io.odin#L9) sends a single prefix of up to 256 bytes. [Packet sizing](../../shared/protocol/terminal.odin) preserves scalar boundaries for valid UTF-8 without transforming redirected bytes. [`write_all`](../../shared/native/io.odin#L24) advances by the acknowledged count and waits on WOULD_BLOCK. A later error preserves the earlier count. [`try_read`](../../shared/native/io.odin#L109) requests up to 256 bytes and checks the reply length before copying it. [`read_byte`](../../shared/native/io.odin#L131) uses a one-byte destination. Check its status before using the byte.

## Waiting for events

[`wait_events` and `wait_until`](../../shared/native/events.odin) write ordinary handles followed by release watches to the handle list. They return a copied [wait result](abi.md#waitable-events) and status. Check `is_closed` and `is_ready` with full handles and inspect `expired` independently. Use `monotonic_ns` to form an absolute deadline once. The older `wait_any` convenience wrapper returns a negative error for any closure and otherwise a ready mask. Use `ready` only on handles from that wait before reusing slots.

A server uses [`set_ready`](../../shared/native/events.odin#L75) to publish a level for one method. All live endpoints for that service and method observe it. A release watch instead observes the descendants of a particular handle. See [how the reader and writer interact](../guides/architecture.md#why-waiting-for-a-key-leaves-the-console-available).

## Managing capabilities

Start with [the output and document examples](../guides/capabilities.md) for complete launch and cleanup paths. These wrappers live in [`shared/native/capability.odin`](../../shared/native/capability.odin).

| Wrapper | Effect on ownership |
|---|---|
| `mint_endpoint(op, reply_cap=false)` | Create an independent root to the caller's own service. |
| `duplicate(endpoint)` | Create a local child of a held endpoint. |
| `accept_endpoint(op=0, expected=0)` | Copy the next offered endpoint. Optional method and reply arguments reject mismatches without consuming the offer. On NO_SPACE, free a slot and retry the same offer. |
| `accept_local(expected)` | Verify an offer to this receiver, obtain its method and consume the offer without creating a copy. On failure the offer remains pending. |
| `grant_copy(child, slot, endpoint)` | Put a copy in a building child's destination slot. |
| `try_reply(status, transfer=0)` | Move an endpoint or wait handle on a successful handle reply. ABANDONED consumes the reply right and leaves the handle with the server. |
| `close(handle)` | Drop one local handle or release an invalidated slot. Delegated copies survive closing an intermediate endpoint. |
| `revoke_descendants(handle)` | Invalidate all copies below a retained endpoint. The holder can grant from it again. |
| `revoke(op)` | Invalidate every endpoint to this method on the caller's own service and clear its readiness. |

[Back to the function index](README.md)
