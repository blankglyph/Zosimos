# 7 · System call reference

A **system call** is a request to the kernel. For example, when a program writes text, the [native library](../../shared/native/io.odin) sends a WRITE message using the CALL system call. The kernel checks and delivers the message. The receiving terminal or console implements WRITE.

Native ABI **22** defines 42 standard calls numbered 0–41. The tables below list the arguments, required authority and results. [Service methods](appendix-a-reference-tables.md#methods-by-service) use a separate numbering scheme.

Source: [`shared/abi/abi.odin`](../../shared/abi/abi.odin) (numbers and records), [`kernel/syscall.odin`](../../kernel/syscall.odin) (dispatch), [`kernel/capability.odin`](../../kernel/capability.odin), [`kernel/events.odin`](../../kernel/events.odin), [`kernel/device.odin`](../../kernel/device.odin).

## 7.1 Calling convention

```odin
foreign { invoke :: proc "c" (number: int, a: int = 0, b: int = 0, c: int = 0, d: int = 0) -> int --- }
```

[`invoke`](../../arch/x86_64/syscall.asm) places the number in RAX and the arguments in RDI, RSI, RDX and RCX, then executes `int 0x80`. The kernel returns one signed 64-bit word in RAX and restores every other register. Arguments are signed words. Pass 64-bit method numbers with `int(op)` to keep the bit pattern.

Some calls also read or write the caller's [private buffer page](04-memory.md#45-the-private-buffer-page):

| Region | Read by | Written by |
|---|---|---|
| Message (bytes 0–527) | CALL, SUBMIT, REPLY, START (as a startup record), MAP (whole page) | RECEIVE (on delivery), the reply to CALL, COLLECT on reply, ENDPOINT_INFO and ACCEPT_LOCAL (`op`) |
| Request result (3752–3767) | — | COLLECT |
| Wait result (3768–3791) | — | WAIT_ANY |
| Handle list (3792–4047) | CALL (offers), WAIT_ANY (watch list) | — |
| Completion (4048–4095) | — | WAIT |

## 7.2 Status codes

| Value | Name | Typical meaning |
|---:|---|---|
| ≥ 0 | success | Zero, a count, a byte value, a bit mask or a new handle, depending on the call |
| −1 | `INVALID` | Malformed argument, bad range, wrong state, unknown call number |
| −2 | `DENIED` | Missing or wrong authority, stale handle, method or contract mismatch |
| −3 | `BUSY` | Resource already in use (an unreplied call, an attached device) |
| −4 | `NO_SPACE` | No free handle slot, task record or frame, or a full table |
| −5 | `NOT_FOUND` | No such offer, device or interrupt capability |
| −6 | — | Retired. It was the fault sentinel before ABI 7. Programs may exit with −6 as an ordinary code. |
| −7 | `BAD_IMAGE` | START entry point not on an executable page |
| −8 | `CLOSED` | The endpoint was revoked or its target died |
| −9 | `WOULD_BLOCK` | Used by services and RECEIVE_POLL: try again after readiness |
| −10 | `DEADLOCK` | Refused an operation that would [complete a circular wait](../code/abi.md#circular-waits) |
| −11 | `ABANDONED` | REPLY consumed the obligation after caller death or detachment. The server keeps the offered handle. |
| −12 | `CANCELLED` | A request or its guard was cancelled. Check the disposition. |

`FOREVER` (−1) is the timeout value for an unbounded WAIT_ANY. Services define further negative codes in their own protocols, for example the [storage codes](14-storage.md#143-the-storage-protocol) −20 to −32. The [reference tables](appendix-a-reference-tables.md) list the rest.

## 7.3 Calls

### Information and lifetime

| # | Call | Authority | Result | Errors |
|---:|---|---|---|---|
| 0 | `VERSION()` | none | 22 | — |
| 1 | `EXIT(code)` | none | Never returns. The signed `code` becomes the child's completion. An essential task halts the system. | — |
| 13 | `SLEEP_TICK()` | none | 0 after the next global 10 ms boundary | — |
| 14 | `STATS(selector)` | Selector 0: none. Otherwise a Frame_Stats handle. | Own exhausted turn count, or the number of free frames | DENIED |
| 32 | `MONOTONIC_NS()` | none | Elapsed nanoseconds on the wait clock. PC resolution is 10 ms. | — |

### IPC

| # | Call | Authority | Result | Errors |
|---:|---|---|---|---|
| 2 | `CALL(endpoint, offer_count = 0, expected = 0)` | A live endpoint whose method equals `message.op` and whose target is another task. Offers must be live endpoints listed in the handle list. | Blocks. Returns the server's REPLY result, or the new local handle for a handle-contract endpoint. | INVALID for more than 8 offers, `expected` > 2 or `length` > 512. DENIED for wrong kind, self-call, method or contract mismatch, or bad offer. CLOSED for a revoked endpoint or offer, server death or queued call revocation. BUSY while a submission to the same server is pending. NO_SPACE without a slot for a handle reply. DEADLOCK if the target already depends on the caller. |
| 3 | `RECEIVE(self, mode = 0)` | Own receive capability (handle 1) | Number of offers (0–8) of the accepted call | DENIED, BUSY (previous call not replied), INVALID (mode > 1), WOULD_BLOCK (mode 1 and nothing pending) |
| 38 | [`SUBMIT(endpoint, expected, guard = 0)`](../code/abi.md#waitable-requests) | Matching endpoint and reply contract, optional guard endpoint. No offers. | Local request handle | INVALID, DENIED, CLOSED, CANCELLED, BUSY, NO_SPACE |
| 39 | `COLLECT(request, cancel = 0)` | Local request, cancel 0 or 1 | 0 and separate disposition. Reply restores the message. | INVALID, DENIED, WOULD_BLOCK |
| 4 | `REPLY(result, transfer = 0)` | An accepted, unreplied call | 0. A synchronous caller wakes with `result` or the moved handle. A submitted request saves the reply for COLLECT. | ABANDONED if the accepted caller died or detached. INVALID: no caller, message length > 512, non-zero result with a transfer, handle contract without a handle on success. DENIED: transfer to a value-contract caller, unsuitable or stale transfer, a wait handle sent to its own child. CLOSED: transferring a tombstone. |
| 40 | `ACCEPT_LOCAL(expected)` | A synchronous call with a live offer to this receiver and reply kind 1 or 2 | 0 and the offered method in `message.op`. Consumes the offer without allocating a handle. | INVALID, NOT_FOUND, DENIED, CLOSED. On failure the offer stays pending. |
| 22 | `ACCEPT_ENDPOINT(method = 0, expected = 0)` | An accepted call with pending offers | New handle: a copy of the next offer | INVALID: no caller, bad parameters (`expected` > 2, or a method without `expected`). NOT_FOUND: no offers left. DENIED: typed mismatch or unsuitable offer. CLOSED: offer revoked. NO_SPACE. A failure leaves the offer pending. |
| 27 | `ENDPOINT_INFO(endpoint)` | An endpoint | 1 (`REPLY_VALUE`) or 2 (`REPLY_HANDLE`). Also writes the endpoint's method into `message.op`. | DENIED, CLOSED |

### Capabilities

See [passing capabilities](06-capabilities-and-ipc.md#66-passing-capabilities) for the difference between accepting an offer and moving a handle. [Startup lookup](06-capabilities-and-ipc.md#611-startup-grants-and-names) explains why a revoked endpoint can still have a positive handle.

| # | Call | Authority | Result | Errors |
|---:|---|---|---|---|
| 19 | `CLOSE(handle)` | Any non-empty capability except Receive | 0 | DENIED |
| 20 | `DUPLICATE(endpoint)` | An endpoint | New handle, a child of the source | DENIED, CLOSED, NO_SPACE |
| 21 | `MINT_ENDPOINT(self, method, reply)` | Own receive capability. `reply` is 0 (value) or 1 (handle). | New root endpoint to yourself | DENIED, INVALID, NO_SPACE |
| 24 | `REVOKE(self, method)` | Own receive capability | 0. All endpoints to you with `method` become Closed, queued calls through them wake with CLOSED, readiness for `method` is cleared. | DENIED |
| 25 | `STARTUP_HANDLE(slot)` | none | The current handle of `slot`, if it still holds its original startup grant or that grant's tombstone | CLOSED otherwise |
| 26 | `REVOKE_DESCENDANTS(endpoint)` | An endpoint | 0. Every copy derived from it becomes Closed. | DENIED, CLOSED |

### Readiness

| # | Call | Authority | Result | Errors |
|---:|---|---|---|---|
| 17 | `WAIT_ANY(count, time, release_count = 0, mode = 0)` | All listed handles. The last `release_count` watch endpoint release. | 0 and a [private result](../code/abi.md#waitable-events). Mode 0 takes relative milliseconds, 0 polls, −1 waits indefinitely. Mode 1 takes absolute monotonic nanoseconds. | INVALID for bad counts, duplicate slots, invalid mode or time. DENIED for stale or unsuitable handles. BUSY for Receive with a reply outstanding. DEADLOCK for a circular indefinite wait on one child or one or two requests. |
| 18 | `SET_READY(self, method, level)` | Own receive capability. `level` is 0 or 1. | 0 | DENIED, INVALID, NO_SPACE (32 methods already asserted) |

### Child construction (init)

| # | Call | Authority | Result | Errors |
|---:|---|---|---|---|
| 33 | `CREATE_RESERVED(factory, key, pages)` | Factory | New control handle backed by one reserved task slot, control or wait slot and private frame allowance. Reuse the same nonzero key and size after collection. | DENIED, INVALID, BUSY, NO_SPACE |
| 34 | `RETIRE_RESERVATION(factory, key)` | Factory | 0 after releasing the idle role. | DENIED, INVALID, NOT_FOUND, BUSY |
| 35 | `TASK_ACCESS(control, rights)` | Control of a building task, mask 1 (inspect), 2 (terminate) or 3 (both) | A local task access handle | DENIED, INVALID, NO_SPACE |
| 36 | `INSPECT(access)` | Inspect right over a started nonessential task | 1 runnable or 2 blocked | DENIED, CLOSED |
| 37 | `TERMINATE(access)` | Termination right over another started nonessential task | 0 after teardown | DENIED, CLOSED |
| 5 | `CREATE(factory)` | Factory | New control handle. The child is Building. | DENIED, NO_SPACE (no slot, no task record, fewer than 4 frames) |
| 6 | `MAP(control, address, flags)` | Control of a Building child | 0. Copies the caller's entire buffer page into a new page at `address`. | DENIED, INVALID (address outside `[USER_BASE, IMAGE_LIMIT)`, unaligned, already mapped, flags not R/RW/RX), NO_SPACE |
| 7 | `GRANT(control, slot, source, method)` | Control of a Building child. Source: own Receive (endpoint to caller), Control of a started child (endpoint to it), Delegate_Port (method 0: Port, method 4: Interrupt) or Frame_Stats (method 0). | 0. Installs the capability in `slot`. | DENIED, INVALID (slot ≤ 1, ≥ 32 or occupied; source child Building or Exited) |
| 15 | `GRANT_WITH_REPLY_CAP(control, slot, source, method)` | As GRANT, endpoints only | 0. The endpoint has a handle contract. | As GRANT |
| 23 | `GRANT_COPY(control, slot, endpoint)` | Control of a Building child and an endpoint | 0. A copy, child of the source. | DENIED, INVALID, CLOSED |
| 41 | `POWER(factory, action, version, 0)` | Init with the factory, ABI 22 and [Q35 hardware](../design/hardware-profiles.md#processor-and-platform-requirements) | Power off (1) or restart (2). No reply on success. | DENIED, INVALID, NOT_FOUND |
| 28 | `ATTACH(control, slot, driver, lifetime)` | **Init only.** The [boot claim](10-devices-and-drivers.md#101-the-device-model), Control of a Building child and the observed function lifetime. | 0. [Role numbers](10-devices-and-drivers.md#102-device-grants) select the boot display (4), storage (5–7), GPU (8), primary keyboard (9), pointer (11) or paired standby keyboard (2) and pointer (3). Pass zero for `driver` except when mapping only a storage driver’s exchange page. Then pass that driver’s Control and add the [page index](10-devices-and-drivers.md#102-device-grants) shifted left by 8 to `slot`. | DENIED, INVALID, BUSY, NOT_FOUND, NO_SPACE |
| 8 | `START(control, entry, essential, private_pages)` | Control of a Building child. Startup staged at BUFFER. Only init can request private pages. | 0. The child is Ready. | DENIED, INVALID (entry, startup or count over 1,024), BAD_IMAGE (entry absent or non-executable), BUSY (overlap), NO_SPACE |
| 9 | `ABORT(control)` | Control of a Building child | 0. Frees the child and consumes the handle. | DENIED |

### Children after start

| # | Call | Authority | Result | Errors |
|---:|---|---|---|---|
| 16 | `MAKE_WAIT(control)` | Control of a started, non-essential child (also after it exited) | The new wait handle, in the same slot with a new generation. The control handle is consumed. | DENIED, NO_SPACE (slot generation exhausted; control kept) |
| 10 | `WAIT(wait)` | A wait handle | 0 with a completion record at `BUFFER + 4048`. Blocks until the child exits. Consumes the handle. | DENIED or DEADLOCK. Both clear the record. DEADLOCK preserves the handle. |
| 29 | `CONTROL_ENDPOINT(control, method, returns_handle)` | Control of a started child. `returns_handle` is 0 or 1. | New local root endpoint to the child | DENIED, NO_SPACE, INVALID (child Building or Exited) |

### Devices

| # | Call | Authority | Result | Errors |
|---:|---|---|---|---|
| 11 | `IN(port, offset)` | Port | The byte read from COM1 register `0x3f8 + offset` | DENIED (offset ≥ 8) |
| 12 | `OUT(port, offset, value)` | Port | 0 after writing the low byte | DENIED |
| 30 | `REARM_SERIAL(interrupt)` | Interrupt | 0. Clears the pending COM1 event and unmasks IRQ4. | DENIED |
| 31 | `DEVICE_IRQ(handle = 0)` | With 0: an activated Q35 driver reopening its reserved route. With a handle: Device_IRQ. | With 0: a new Device_IRQ handle for the device's MSI or MSI-X vector. With a handle: 0 after clearing the pending flag. | NOT_FOUND (no active routed grant or changed device), BUSY (already acquired), INVALID, NO_SPACE, DENIED |

### Private memory extension

The optional [private region call](../../shared/abi/region.odin) uses number `0x4d5201` with four zero arguments on ABI 22. [The runtime wrapper](../../shared/native/region.odin) preserves the message prefix it uses. Pass a `Region_Request` at the start of BUFFER. Read the signed status from RAX and the `Region_Result` there on success. A kernel without the extension returns INVALID. No call takes an application pointer, another owner or a launch ticket. See [current internal limits](04-memory.md#growth-and-memory-pressure).

| Operation | Request and outcome |
|---|---|
| RESERVE | Supply positive page-multiple bytes and power-of-two alignment from one page to 1 GiB. Zero other inputs. Returns an opaque lifetime, revision, address, extent and account. |
| COMMIT | Supply the ID and captured revision with a page-aligned byte offset and nonempty page-multiple length. All pages must be holes. Success supplies zeroes and writable, non-executable memory. |
| QUERY | Use the same range fields. Get separate counts of committed, readable and writable pages. |
| DECOMMIT | Use the same range fields. Retain the addresses, skip existing holes and report the number of newly withdrawn data pages. |
| RELEASE | Supply the ID and revision only. Retire all backing and give up the addresses. The returned identity is expired. |

Set unused fields to zero. The response counts the account's record frames, directories, leaves and data pages after settlement. All active reservations in one application share a single bookkeeping frame. Runtime growth draws only on ordinary spare capacity. On failure, distinguish INVALID, unsupported options, lack of a gap, exhausted records, the policy limit, insufficient backing, overlapping commitment and stale work using the [status constants](../../shared/abi/region.odin).

Capture the revision before queuing work and keep the affected pages out of local reuse. STALE changes nothing in this submission. It can report the current revision of a still-owned reservation. Re-evaluate ownership and intent before issuing a new request. Never blindly resubmit an old trim. [The ordering rule](../design/decisions.md#freshness-within-a-private-reservation) explains when a sequence may carry forward the previous result.

### Private build extensions

**Host window notices.** On paired Q35, init can use GRANT from Factory with `HOST_READER` for the input service or `HOST_RETRY` for the keyboard driver. These private [Host_Notice handles](../../kernel/host_notice.odin) support WAIT_ANY, IN and OUT. Only the current owner may use them. Offset and unused arguments must be zero. IN returns the pending byte, WOULD_BLOCK if none is pending or CLOSED on link failure. OUT must answer a notice already read, preserving the request identity. An invalid answer returns DENIED. A busy transmitter returns WOULD_BLOCK. The handle grants no access to other UART registers.

During recovery init uses `HOST_ROUTE(factory, keyboard_control, enable, 1)` (`0x484903`) to give the verified active keyboard temporary ownership or release it. A missing link returns NOT_FOUND. A replacement can acknowledge an outstanding cancellation but cannot approve a stale capture request. See the [ownership tests](../../kernel/host_notice_test.odin) and [recovery prompts](12-terminal-and-input.md#full-screen-recovery-messages).

**Supervised shells.** Init can call [`TASK_ACCESS(control, RETAIN_SHELL_STOP)`](../../kernel/process.odin) during construction in a reserved shell slot. Success returns zero and preserves termination authority when the control becomes a wait. The retained right permits TERMINATE on that shell, without INSPECT. An ordinary wait cannot acquire this right.

Paired direct `ATTACH` reads [`Paired_Attachment`](../../shared/abi/pci.odin) at offset 2048 of init’s buffer. The [paired policy](../../shared/abi/pci.odin) carries a generation-bearing coordinator control, build key and keyboard eligibility mask. `SELECT_AGAIN` is reserved for a clean pre-issue loss. The provider exchange path still needs the driver control instead. Rebuild the whole paired kit on a private format change.

[BOOT_STATUS(factory, stage, display, keyboard)](../../kernel/boot_status.odin) at `0x425301` is private to paired Q35. BA requires two distinct nonzero Control handles. The kernel validates both live drivers and their current grants before emitting BA. If either fails validation it returns positive B7 or B9 without emitting a stage or consuming the report. Init cleans up before reporting the refusal. All other stages require zero for both handles. Only init with the factory can report display refusal, display deadline, keyboard refusal or device admission (B7–BA), selection refusal (C8) or a startup memory shortage (CE). Only BA permits one more report, for a confirmed prompt (BD), display loss (BE), keyboard loss (BF) or desktop stop (C0). Invalid fields and out-of-phase codes on an open operation return INVALID. A wrong caller, wrong authority or report after the final outcome returns DENIED. Valid reports return zero except that an initial refusal without a verified UART returns NOT_FOUND. The second report never probes COM1. Reporting grants no port access. Rebuild the paired loader, kernel, init and launcher together. Application ABI 22 is unchanged. C3, C4 and C9–CD report advisory status independently of admission. C5–C7 are kernel-only startup failures.

Three further stages serve [disk selection](14-storage.md#choosing-an-unrecognized-disk) and are independent of admission. Only init with the factory can use them.

| Stage | Operands | Effect |
|---|---|---|
| D0 | Disk role slot, then `place << 32 \| token` with a nonzero token | Clears the answer port and emits D8 and three encoded 32-bit words on 0xe9 containing the PCI address from the kernel’s own live claim, the drive’s [place behind its controller](../code/storage.md#selecting-an-unrecognized-drive), and the token |
| D1 | Both zero | Returns the next answer byte or WOULD_BLOCK. Never emitted |
| D2 | As D0, with a verb in bits 8 to 15 of the slot: 1 asks, 2 [keeps](14-storage.md#keeping-a-chosen-disk), 3 cancels | Emits D9 with the same fields and the verb as a fourth word |

D0 and D2 select kernel operations. On the wire, D8 takes 24 bytes and D9 takes 32. Send each word low nibble first, one byte per nibble in the range 0–15. Any control code interrupts an incomplete request. The launcher refuses the old raw D0 and D2 format. Rebuild both sides together.

The launcher answers on a second serial port at 0x2e8 with six bytes: D1, the token and a result. Without that port, or for a role without a live driver, all three return NOT_FOUND. An application cannot use either port.

| Result | After D0 | After D2 |
|---:|---|---|
| 1 | The drive is writable | The wish was noted or dropped |
| 2 | Its file changed | Its file was moved, replaced or resized |
| 3 | Refused | Refused, for example because the drive is not in use |
| 4 | The outcome is unknown | — |
| 5 to 8 | — | It is the recorded disk after an unclean end, the recorded disk changed outside, a replacement, or the first one |
| 9 | — | It will be recorded after a clean shutdown or reboot |
| 10 | — | The launcher cannot record it |

D3 and D4 announce a deliberate power-off or reset. The kernel emits them itself during [POWER](../code/abi.md). D5 reports display retirement, D6 a kernel panic and D7 a fatal kernel exception. BOOT_STATUS refuses D3 through D9 as caller-supplied stages.

[`PCI_ACTIVATE(bar, bytes, dma_pages, vectors)`](../../shared/abi/pci.odin) at `0x504302` accepts the exact version 1 offer for the caller's [prepared device](10-devices-and-drivers.md#102-device-grants). Supply the register BAR index, mapped register size, total DMA page count and zero or one vector. It returns zero for polling or a positive Device_IRQ handle. A wrong caller or mode returns DENIED, repeated activation returns BUSY and a changed function or route returns NOT_FOUND. No operation accepts a driver-selected physical address.

[`PCI_CHECK_LOCAL_RESET`](../../shared/abi/pci.odin) is the version 1 private driver check at `0x504301`. All four operands must be zero. It returns 0 for a current eligible direct grant, DENIED for an ineligible caller, NOT_FOUND on a changed path or lifetime and INVALID for nonzero operands. It executes no reset and accepts no target. See [local recovery](10-devices-and-drivers.md#local-recovery-before-exit).

[`PCI_GRANT_STATE(control, slot, lifetime, 0)`](../../shared/abi/pci.odin) at `0x504303` is a private version 1 query for the claim owner. Supply the exact driver Control for a live DMA grant. The kernel rechecks the function and interrupt route and returns 1 (prepared) or 2 (active). After exit, zero control can report 3 (quarantined) for that lifetime without touching hardware. A wrong owner or control returns DENIED. An invalid slot, zero lifetime or nonzero fourth argument returns INVALID. A missing or stale grant returns NOT_FOUND. No result authorizes access, proves that DMA stopped or permits reuse. See [driver supervision](10-devices-and-drivers.md#driver-supervision).

[`PCI_HOLD_KEYBOARD(factory, primary_control, spare_lifetime, policy)`](../../kernel/paired_budget.odin) at `0x504305` is private to the paired claim owner. During startup, after the primary pointer launch attempt, protect eleven pages for a verified standby keyboard. Return zero on success or NO_SPACE on a shortage. Repeating with the same pair rechecks eligibility without charging twice. A zero control and lifetime release the hold. Consuming the hold still requires independent selection and attachment. No driver receives this operation.

The paired factory can prepare one separate non-executable private region with [PRIVATE_INIT](../../kernel/memory_object.odin) (0x425508). Supply the control of a building child, page count and zero for a new ticket. Repeat with the exact ticket until success, continuing on WOULD_BLOCK. START with a zero private count only after completion. Aborting the child returns both partial and unspent capacity. This private construction path supplies no application method or transferable image.

The [paired grid](../../shared/abi/bulk.odin) also uses BUFFER_INIT, BUFFER_SELF, BUFFER_READ and BUFFER_SUBMIT for [protected CPU images](04-memory.md#protected-cpu-objects). For BUFFER_INIT, init supplies the child, page count and zero to obtain a ticket. It repeats the call with that ticket while the result is WOULD_BLOCK. Zero completes the mapping. ABORT cancels child construction. CALL_BUFFER is a flag in the fourth argument of CALL. Only authorized roles can offer or borrow these images. Object probes and presentation traces have separate build flags. The [dispatcher](../../kernel/syscall.odin) returns INVALID for unknown numbers.

## 7.4 Records shared with the kernel

| Record | Size | Location | Defined in |
|---|---|---|---|
| `Boot` | ≤ 4 KiB | Loader page, pointer in RDI at kernel entry | [`abi.odin`](../../shared/abi/abi.odin) |
| `Message` | 528 bytes | `BUFFER + 0` | `abi.odin` |
| `Startup` | 1,624 bytes | `STARTUP` (read-only), staged at `BUFFER + 0` for START | `abi.odin` |
| `Request_Result` | 16 bytes | `BUFFER + 3752` | `abi.odin` |
| `Wait_Result` | 24 bytes | `BUFFER + 3768` | `abi.odin` |
| `Handle_List` | 256 bytes | `BUFFER + 3792` | `abi.odin` |
| `Completion` | 48 bytes | `BUFFER + 4048` | `abi.odin` |
| `Device_Info` | 336 bytes | `DEVICE_INFO` = `0x48020000` (read-only) | `abi.odin` |
| `GPU_Info` | ≤ 4 KiB | `DEVICE_INFO` for the Virtio-GPU owner | [`virtio_gpu.odin`](../../shared/abi/virtio_gpu.odin) |
| `Framebuffer`, `Display_Layout` | 32 and 16 bytes | In `Boot` and `Startup` | [`framebuffer.odin`](../../shared/abi/framebuffer.odin) |

`Completion` layout: `kind` (0 None, 1 Exited, 2 Faulted, 3 Terminated), `exit_code`, `vector`, `error_code`, `instruction_pointer`, `address`. Unused fields are zero.

## 7.5 ABI versions

The startup record and system calls use `abi.VERSION`. The [boot handoff](03-boot.md#35-the-boot-handoff) also checks a private loader layout version. Rebuild the loader, kernel and init together.

| Version | Change |
|---|---|
| 8 | Handles gained generations. CALL offers and WAIT_ANY inputs moved to the full-handle list. MAKE_WAIT returns the new handle. |
| 9 | The startup record preserves the complete launch vector. |
| 10 | The full one-byte argument count (up to 255 arguments). |
| 11 | Output became opt-in at launch. ACCEPT_ENDPOINT gained typed acceptance. |
| 12 | RECEIVE gained a polling mode. The console setup exchange. |
| 13 | Extended boot record (ACPI fields), handle table changes, startup grants and device services (ATTACH, CONTROL_ENDPOINT, REARM_SERIAL, DEVICE_IRQ). |
| 14 | Optional boot display metadata in the boot record. |
| 15 | Display geometry in the startup record. ATTACH accepts display, Virtio-GPU and keyboard slots. |
| 16 | MONOTONIC_NS, absolute deadlines and a separate WAIT_ANY result with readiness, closure and expiry. |
| 17 | Factory-only role admission and retirement. |
| 18 | DEADLOCK for CALL, WAIT and indefinite child-only WAIT_ANY. No change to call numbers or layouts. |
| 19 | START takes a private page count in argument four. Startup appends the approved count. |
| 20 | Task access, inspection and termination. Completion gains Terminated. REPLY handles abandoned calls. |
| 21 | SUBMIT and COLLECT, request results at offset 3752, cancellation and guarded submission. |
| 22 | ACCEPT_LOCAL authenticates an offered endpoint to its own receiver. POWER lets init request Q35 power-off or reset. |

See the [migration guide](../guides/abi-migration.md) for earlier ABI changes. The Virtio-GPU grant record has its own version (`GPU_GRANT_VERSION` is 1 for the serial diagnostic and 2 for the paired grid, with version 3 reserved for [optional timing pages](10-devices-and-drivers.md#104-the-virtio-gpu-grant)) so it can change without changing the native ABI.

Service protocols (methods, message layouts) are not part of the kernel ABI. They carry their own version bytes where they need them, for example the storage header, the line-edit message and the snapshot header.
