# Native interface version 22

An application binary interface (ABI) specifies how separately compiled pieces agree on bytes, registers and results. [The shared declarations](../../shared/abi/abi.odin) define the constants and memory layouts. [The native library](../../shared/native/native.odin) wraps [the trap instruction](../../arch/x86_64/syscall.asm). [The kernel dispatcher](../../kernel/syscall.odin) implements the rules below.

For changes since the first shell and help updating existing programs, see the [ABI 22 migration guide](../guides/abi-migration.md#updating-a-native-program).

## Program entry

Link a static ELF64 executable with [the user linker script](../../arch/x86_64/user.ld). Export `user_main :: proc "c" () -> !`. The entry address goes into RIP. RSP is the top of the stack minus eight bytes for System V entry alignment. The initial flags enable interrupts. Registers start cleared apart from required control state. Use `rt.exit` to finish because the entry has no caller to return to.

[The startup page](../../shared/abi/abi.odin#L47) at `0x401ff000` is read-only. Four little-endian 64-bit words give the version, archive length, diagnostic label length and startup data length. A 32-byte diagnostic label field, a 512-byte data field and 32 grant labels follow. Each grant label has a one-byte length and 31 bytes of storage. Zero length means unused. START checks both lengths. The kernel copies the label for diagnostics and treats the data as opaque. Only init receives the archive mapping and a nonzero archive length. Its bootstrap data holds a versioned [PCI view](../../shared/abi/pci.odin).

The [private kernel-to-init payload](../../shared/abi/pci.odin) includes [boot origin evidence](../manual/03-boot.md#boot-origin-evidence). ATTACH still requires the observed lifetime as its fourth argument. Rebuild the loader, kernel and init together. Missing, truncated or incompatible views yield no observation. A zero lifetime cannot authorize attachment. This leaves the startup layout and the application interface at ABI 22 unchanged.

The [private activation call](../manual/07-system-call-reference.md#private-build-extensions) binds the accepted resource mode to a prepared device and returns the initial interrupt handle or zero for polling. The [private recovery check](../manual/07-system-call-reference.md#private-build-extensions) verifies an existing direct Virtio grant before and after a local recovery reset. A kernel without this operation returns INVALID. The driver stops recovery on any error. Rebuild the trusted drivers with the kernel. The application call table is unchanged.

For [driver supervision](../manual/10-devices-and-drivers.md#driver-supervision), rebuild the kernel and diagnostic init together. The [private grant query](../manual/07-system-call-reference.md#private-build-extensions) checks one driver under the caller’s claim. Hold the transition on an error or an unknown state. Never infer service readiness or safe replacement from this result alone.

For a trusted boot driver, declare each supported combination in [the resource templates](../../shared/drivers/resources.odin). Order complete modes by preference and include polling only when the driver can make progress without interrupts. Check compatibility and the exact read-only offer before touching device registers. Use [the host tests](../../shared/drivers/resources_test.odin) to cover the preferred mode, the smallest usable mode and a refusal. Run `make test-pci` to exercise the kernel boundary. The current boot set uses fixed roles and supports at most one vector per function.

At offset 1600, START supplies four 32-bit fields for the optional [diagnostic console](../../tools/test_display.py#L120). They give width, height, stride in pixels and format. These are zero without a display attachment. The kernel overwrites any caller-supplied values. The boot display owner receives a writable, non-executable pixel mapping at `abi.DISPLAY_BASE` (0x60000000). The separate slot 8 diagnostic uses this same virtual region for DMA backing. It queries geometry from Virtio-GPU and leaves the startup layout zero.

At offset 1616, START supplies `private_pages`, a 64-bit count of zeroed, writable, non-executable 4 KiB pages at `abi.PRIVATE_BASE` (`0x40400000`). This brings the record to 1,624 bytes. Zero means START supplied no private region. The [paired graphics roles](../../user/init/main.odin#L397-L412) can instead receive a protected buffer prepared before START. Only init with control of a building child may request a nonzero count, up to 1,024. The [kernel](../../kernel/memory.odin) checks bounds, overlap and the full frame cost before allocation and overwrites any count in the staged record. Applications need no new grants or launch arguments.

## Structured launch

The examples import `rt "os:native"`, `"os:abi"` and `"os:protocol"` as needed. Pass the exact public selector followed by the arguments. To run a command with your own output, supply the endpoint first. The default `rt.launch` wrapper looks up `os.launcher`. A caller with a differently named launch grant can pass its handle to `rt.launch_on`.

```odin
child := rt.launch_with_output(rt.handle(protocol.OUTPUT), "echo", "two  spaces", "", "last")
if child >= 0 { _, _ = rt.wait(child) }
```

The child reads `rt.program()` for its complete selector. Declare `storage: rt.Args` and call `args := rt.args(&storage)` to get a slice containing just the arguments. The descriptors live in the caller's storage. The bytes stay valid on the startup page across IPC calls. The example yields three arguments, including an empty second argument.

[The launch protocol](../../shared/protocol/launch.odin) uses unsigned one-byte counts. After any offer tags and labels, a request contains the selector length, selector bytes, argument count, then a length and bytes for each argument. Selectors occupy 1–255 bytes and exclude NUL. Comparisons use exact bytes. Each argument can contain 0–255 bytes, including NUL. Missing or extra bytes and invalid counts return INVALID before creating a task. Reserved or unknown names return NOT_FOUND on the boot path. The main graphical shell can then use a [separate preparation grant](storage.md#installed-command-selection) on persistent boots. Installed startup uses the same argument representation and accepts only an output offer.

Two limits apply together. The count byte permits **up to 255 arguments**. The complete request must also fit in `abi.Payload` (512 bytes). Count all lengths in bytes.

| Part | Space used |
| --- | --- |
| Output or read-document offer | 1 byte each |
| Each other offered grant label | 1 + label length |
| Selector | 1 + selector length |
| Argument count | 1 |
| Each argument, including an empty one | 1 + argument length |

For example, a direct launch of `probe` takes seven bytes before the arguments. With 255 argument lengths there are 250 bytes left for content. Adding grant labels `doc` and `log` consumes eight of those bytes. The [host test](../../shared/protocol/grants_test.odin) checks that 242 bytes of content fit with those grants and 243 fail.

On x86-64, `rt.Args` holds 255 string descriptors of 16 bytes each (4,080 bytes total). Only a caller requesting argument views needs that array. The [shell](../../user/shell/main.odin) has its own 256-byte line buffer and 128 word slots including the selector. Direct launches bypass those interactive limits.

Init looks up the selector in the [boot application index](../guides/boot-and-memory.md#boot-application-index). The result gives it the declared action, a private archive key for loading the ELF and a short label for diagnostics. Multiple applications may share a label. Init copies the original counted selector and argument vector into `Startup.data` after removing the offer tags and labels. `rt.program()` therefore preserves all selector bytes even if the package key or label changes. The kernel never parses this vector. Only the shell interprets quoting and escapes.

Boot services bypass public lookup. Init has no launch vector and the runtime identifies this bootstrap task as `init`. Init supplies fixed selectors for `console` and `shell`. Only the trusted launch path chooses the role and startup privileges. An app labeled `shell` receives only the endpoints offered by its caller.

### Opening a document

The [read-document v1 action](../design/decisions.md#067--bind-declared-actions-to-caller-selected-resources) uses tag 0 for output followed by tag 255 for `os.document.read.v1`. The argument count is zero. Text cannot encode reserved roles. The caller must first open a read-only document through its provider. `rt.read_document_command(launcher, output, document, app)` uses the same command lifetime as other tools. A mismatched declaration or role set returns UNSUPPORTED_ACTION (−40). Init checks the value reply kind and the immutable catalog entry before starting the task. The provider enforces write denial. Do not infer access rights from a label. The [reader](../../user/checknote/main.odin) obtains the grant with `rt.read_document()`.

### Choosing output

A plain `rt.launch("worker", "silent")` gives the child no external endpoints. A nonempty `rt.write` then returns `(0, abi.NOT_FOUND)`. Programs that require output, including `echo`, can choose to exit on that error. The [shell](../../user/shell/main.odin) explicitly passes a [command-scoped output grant](../design/decisions.md#062--scope-terminal-output-to-the-command).

| Caller intent | Native call |
| --- | --- |
| No output | `rt.launch("worker", "silent")` |
| Delegate an existing sink | `rt.launch_with_output(sink, "echo", "hello")` |
| Include other grants | `rt.launch_on(launcher, []rt.Grant{{"doc", doc}, {protocol.OUTPUT, sink}}, "editor")` |

The calls above return a wait handle on success. For temporary terminal output, use [`rt.launch_command(launcher, grants, name, ..args)`](../../shared/native/command.odin) with one `protocol.OUTPUT` entry. Check `command.child` for a negative launch error. On success call `result, status := rt.wait_command(command)` once. This collects the child and withdraws all copies of its output branch. Launch failure releases the temporary branch immediately. Ordinary `launch_on` and `launch_with_output` preserve the supplied grant's lifetime.

A parent hosting the output sink must answer writes while the child runs. On a receiver dedicated to one child’s value-reply WRITE grant, use [`rt.capture_output`](../../shared/native/io.odin) with caller-owned space outside the IPC page.

```odin
sink := rt.mint_endpoint(protocol.WRITE)
child := rt.launch_with_output(sink, "echo", "hello")
buf: [256]u8
n, completion, status := rt.capture_output(child, buf[:])
if sink > 0 { rt.close(sink) }
if status == 0 && completion.kind == .Exited && completion.exit_code == 0 {
    output := buf[:n]
    _ = output // Use the bytes captured from echo.
}
```

Read the accepted prefix from `buf[:n]`. Inspect `completion` separately from `status`. The helper services writes until exit and collects the child once. On overflow it reports NO_SPACE, preserves the accepted bytes and still collects the completion. A negative launch result passes through. The helper never grants output or redirects failures to another sink.

SELF observes every call to this receiver. A service handling other clients must watch SELF and the child together, poll RECEIVE, dispatch its own methods and collect the child on exit. A premature child-only wait can return [DEADLOCK](#circular-waits). See the [guest checks](../../user/exercise/output.odin).

Output consumes **one of eight offers**. Its tag is a single zero byte in offer order. The [document offer](#opening-a-document) uses tag 255. Private offers start with a nonzero label length followed by the label. The kernel supplies the actual offer count separately. The encoder translates the `protocol.OUTPUT` API key to the zero tag. Init alone assigns `os.output`. Duplicate tags and literal `os.*` labels are invalid. A tag cannot create authority.

Init requires a WRITE endpoint with a value reply. A mismatched method or reply kind returns DENIED. A revoked endpoint returns CLOSED. Init aborts an unfinished child on failure and closes temporary copies. A successful launch keeps the original endpoint's target and delegation ancestry. The check covers the method and reply contract only. The caller chooses which service to trust with the bytes. Revocation and write errors never redirect traffic to the console.

## Authority at startup

Start with [Using capabilities in Zosimos](../guides/capabilities.md) for a worked example of grant lookup, delegated output and document access.

A handle is a positive task-local integer. Its low five bits select one of 32 slots. The remaining 58 value bits identify the slot's generation. Closing, consuming or moving a handle advances that generation. A stale number cannot refer to a replacement, even of the same kind. The kernel retires a slot before the generation would wrap. Slot 0 stays empty. Slot 1 lets a task receive on its own endpoint. A handle value copied as ordinary data carries no authority in another task.

Init assigns a name to each grant in the [read-only startup table](../../shared/protocol/grants.odin). Call `rt.handle(protocol.OUTPUT)`, `rt.handle(protocol.INPUT)` or `rt.handle(protocol.LAUNCHER)` and check for a negative result. Only bootstrap assignments, startup label positions and destination slots for grants use bare slot numbers.

| State of a named endpoint | Lookup by label | Using a previously saved handle |
|---|---|---|
| Never granted | NOT_FOUND | No handle was issued. |
| Live | Original handle | Calls must match the endpoint's method and reply contract. |
| Revoked or disconnected | Original handle | Calls return CLOSED. Use CLOSE to release the slot. |
| Closed locally or moved away | CLOSED, even after slot reuse | Calls and CLOSE return DENIED. |

The diagram shows a serial boot. The [grid startup path](services.md#normal-grid-startup) gives the supervised shell a private binding to the session. It obtains a fresh input and editing pair through that binding.

```mermaid
flowchart TD
    K["Kernel"] -->|"factory 2, port delegation 3, frame stats 4"| I["init"]
    I -->|"os.serial, temporary os.console_setup"| C["console"]
    I -.->|"optional pixel mapping"| D["display"]
    C -.->|"os.boot_display"| D
    I -->|"diagnostics (INIT_LOG)"| C
    I -->|"os.input, os.output, os.launcher, os.collections"| S["shell"]
    S -->|"delegated os.output via init"| E["echo"]
    I -.->|"one-use wait handle per launch"| S
```

| Capability | Permitted operation |
|---|---|
| Receive | Receive calls for the holder. The holder can mint or revoke endpoints to itself. |
| Factory | Create ordinary or reserved suspended tasks and retire idle reservations. |
| Delegate_Port | Grant a child COM1 register access or the COM1 interrupt. |
| Port | Access the eight COM1 registers through kernel-checked operations. |
| Interrupt | Wait for COM1 delivery and rearm the interrupt. |
| Device_IRQ | Wait for and acknowledge the assigned PCI function’s interrupt. |
| Host_Notice | Paired Q35 only. The current [link owner](../../kernel/host_notice.odin) may read and acknowledge a pending notice. It has no access to UART registers through this grant. |
| Frame_Stats | Read the free-frame count. Init holds this capability until graphical startup releases it. Only the scheduler test build grants a copy to its client. |
| Control | Build, start or abort a child. After start it can provide an endpoint to that child. |
| Endpoint | Call or submit to one method of one target with a fixed reply contract. |
| Request | Observe and collect one submitted operation, or discard its result. |
| Task_Access | Inspect or terminate a particular started nonessential task according to the granted rights. |
| Wait | Collect one child's status exactly once. |
| Implicit reply | A server which received a call can reply once to that exact caller. |

Init keeps control of the serial console or graphical terminal session. It converts shell and application control handles to one-use wait handles with MAKE_WAIT. Init owns the shell wait and transfers each application wait to the requesting launcher via REPLY. Only the initial factory can retain a stop right on a reserved graphical shell during construction. MAKE_WAIT preserves that right on a private watch. It allows termination only for the same live nonessential task. It cannot be inspected, copied, upgraded or moved. An early exit leaves the same single completion to collect.

**Reply contracts.** An endpoint created by GRANT returns ordinary results. GRANT_WITH_REPLY_CAP creates one that must return a handle on success. CALL reserves a free slot before delivering a request on the latter. The blocked single-threaded caller cannot reuse that slot. Available capacity depends on the task's startup grants and current holdings. An error reply or peer loss releases the reservation. An invalid reply leaves the caller blocked and the server able to retry.

## Capability transfer and cleanup

The [native capability wrappers](../../shared/native/capability.odin) implement two ways to pass authority. A synchronous CALL can offer up to eight endpoints. SUBMIT takes no offers. A successful handle reply to either can move one handle. The handles travel separately from the message bytes.

* **Offer a copy with a request.** Pass an endpoint as the fourth argument to `rt.request(handle, op, text, offer)`. For multiple offers, `rt.receive_offers()` returns the message and the kernel-validated count. Call `rt.accept_endpoint()` once per desired offer in order. Use `rt.accept_endpoint(op, abi.REPLY_VALUE)` or `rt.accept_endpoint(op, abi.REPLY_HANDLE)` to require a particular method and reply type before accepting. An ignored offer allocates nothing. A full receiver can free a slot and retry. The sender always keeps its original. A successful acceptance stands even if the service later returns an error.
* **Move a handle with a reply.** Use `rt.try_reply(0, handle)` on a call that reserved a slot. Success consumes the server's handle. An invalid transfer can be corrected and retried. ABANDONED ends the call and leaves the handle with the server. To keep an endpoint on success, move a duplicate. Wait handles have a single owner and cannot move to the child they watch. Only endpoints and wait handles can move in a reply.

A service can mint a handle to one of its own methods with `rt.mint_endpoint(op, reply_cap=true)`. The default is an ordinary reply. Copies preserve all 64 method bits, the target and the reply contract. An endpoint holder can delegate that same authority again. Copies can be revoked separately even when they share a method. A server receives the method and message without any branch identifier.

For example, a launcher can pass an already selected endpoint to an application.

```odin
launcher := rt.handle(protocol.LAUNCHER)
grants := []rt.Grant{{"document", selected}, {"preview", preview}}
child := rt.launch_on(launcher, grants, "editor", "draft")
if child >= 0 { _, _ = rt.wait(child) }
```

This example assumes an editor in the image. The editor obtains the selected endpoint with `rt.handle("document")`. Each private offer adds a length byte followed by 1–31 bytes of label before the ordinary launch vector, all within 512 bytes. Labels compare byte for byte. Init rejects duplicate, empty or NUL-containing labels and reserves the `os.` prefix for its own grants. It accepts and copies one endpoint at a time, closes the temporary copy and aborts the entire child on failure. Callers retain the original endpoints. Plain `rt.launch` offers nothing. Extra authority must come from an actual handle. No argument string selects privileges.

**Close and exit.** Use `rt.close(handle)` to release one local slot. Closing a wait or started control handle abandons the status and allows a running child to finish independently. The kernel immediately frees an already exited child's record. Closing building control aborts construction. Normal exit and faults release all owned handles, including uncollected waits. A blocked WAIT has already consumed the handle and receives the completion directly. Discard a handle number after close, move or consumption because the slot can be reused.

## Capability lifetime and revocation

Each mint or direct grant from receive or control authority starts a separate tree. DUPLICATE, ACCEPT_ENDPOINT and GRANT_COPY create a descendant of the source. A move preserves that position in the tree. Closing an endpoint, including on holder exit or fault, attaches its children to its nearest surviving ancestor. With no ancestor they become independent roots. This lets init drop a temporary copy without breaking the original grantor's control.

**Selective revocation.** Keep an endpoint for each delegation you want to control. Pass copies to clients. Calling `rt.revoke_descendants(branch)` invalidates every copy derived from that branch, including local copies and further delegations. The branch itself remains usable for a new grant. Siblings, independently minted endpoints and method readiness are unchanged. Only queued calls through invalidated endpoints are canceled. A server must still finish requests it already accepted.

**Independently minted results.** A successful call can return a fresh endpoint even after revocation of the caller's branch if the server already accepted the call. The returned grant follows its own ancestry. [ADR 055](../design/decisions.md#055--let-providers-group-scoped-grants-for-revocation) assigns any shared lifetime across these grants to the provider. ABI 22 has no group revocation operation.

**Last release.** Watch a retained endpoint with the third argument of `rt.wait_any`. This condition holds whenever there are no live descendants, including before the first grant. Local copies count too. For example, after delegating a copy of `root`, a service can wait for either new calls or release.

```odin
events := rt.wait_any([]int{abi.SELF}, abi.FOREVER, []int{root})
if events < 0 { rt.exit(1) }
if rt.ready(events, root) {
    // No delegated copies remain under root.
}
if rt.ready(events, abi.SELF) {
    // Receive the next request.
}
```

**Storage ownership.** The [filesystem](../../user/filesystem/main.odin) assigns a distinct method to each open session, keeps one root for it and delegates copies. Once all descendants are gone and accepted work is complete, the service can release the session and close the root. Closing or revoking access cannot delete a document or undo a published save. See [session lifetimes](../manual/14-storage.md#144-sessions) for shared state and scoped withdrawal.

**Method revocation.** `rt.revoke(op)` invalidates all existing endpoints to this service and method across all tables, including duplicates and grants to children. It clears readiness and cancels queued calls. The server still owes a reply for an accepted call. New grants are possible immediately. Server exit invalidates every method and ends all outstanding calls. Invalidated slots hold no task reference. CALL, copy and acceptance of a pending offer report CLOSED until the holder closes the slot. WAIT_ANY sets the corresponding closed bit. This prevents accidental reuse after asynchronous revocation.

### One grant for one object

The [test-only service](../../user/exercise/objects.odin) in the scheduler image keeps two bytes, A and B, in memory. It mints a fresh 64-bit method for each session and records its object, write permission and retained endpoint. A worker gets a copy named `session` and the method number as launch data. The test also discloses another method number to the worker.

For example, the worker with write access to A can send `wAx` to set A to `x`. Two independent checks protect B.

| Attempt using the A endpoint | Result |
|---|---|
| Send `wB!` with A's method | CALL delivers it. The service rejects the target mismatch before accessing either value. |
| Send `wB!` with B's live write method | CALL rejects the method mismatch before delivery. |

The service indexes its bytes using the stored binding. A separate read-only session for A has a different method. The test passes this grant through another task to a reader. Neither the received handle nor a local duplicate can write. Copies share the original rights. The server still cannot distinguish holders of the same method by branch.

The [guest regression](../../user/exercise/object_clients.odin) revokes a queued write and verifies the other sessions remain usable. After replying to accepted calls, the service checks for the last descendant, closes its root and clears the binding. Reopening reuses the table slot with a fresh method. This fixture defines no public document operations or persistence semantics.

## Managed commands

[Task access](../../kernel/process.odin) expires at abort or exit. The handle becomes CLOSED and retains no completion. The wait right remains independently collectible. If a client dies before delivery its call disappears. After delivery, accepting remaining offers returns CLOSED. The server must issue one REPLY before receiving another call. `rt.reply` handles ABANDONED and closes an unsent transfer. A raw `rt.try_reply` caller retains ownership of it. A dying server wakes its clients with CLOSED.

The [desktop protocol](../../shared/protocol/process.odin) uses version 2. Init holds a revocable preparation root, then retains both task rights for the launched command. The two shell slots use distinct methods. Messages use little-endian integers and the control requests take no offers.

| Method | Request | Success |
|---|---|---|
| COMMAND_FIRST + slot (50, 51) | Version byte and 1–255 name bytes on `os.commands`, no offers | Launch ticket plus one version byte and a nonzero 64-bit ID unique within this boot |
| EXECUTE_FIRST + slot (57, 58) | Standard launch payload and offers on the ticket | Wait handle. Acceptance consumes the ticket even if construction fails. |
| CANCEL_FIRST + slot (52, 53) | Version byte and ID on the terminal’s private endpoint | Stop only that slot’s matching command |
| INSPECT_COMMANDS (54) | Version byte on `os.inspect` | Version byte and two packed rows. Each row holds a 64-bit ID, one state byte, one length byte and 32 selector bytes. ID zero means empty. |
| STOP_COMMAND (55) | Version byte and ID on `os.stop` | Stop the matching command in either slot |

`rt.begin_command` returns the ticket and ID. Track the ID before preparing resources. Use the ticket as a guard and then as the launcher for `rt.launch_command`. Closing the final unused ticket releases preparation. State 3 means preparing. After launch the same ID has a task state of runnable (1) or blocked (2). An unknown or retired ID returns NOT_FOUND or CLOSED. See [authority and failure handling](../design/decisions.md#063--limit-process-control-to-authorized-commands).

## Calls into the kernel

The System V wrapper moves the number to RAX and up to four arguments to RDI, RSI, RDX and RCX. `int 0x80` enters the ring 0 interrupt gate. RAX returns a signed machine word. Other registers are restored from the saved frame. Unless a row specifies a result, success is zero. A failed call returns a negative code.

| Number | Operation and arguments | Result and authority |
|---|---|---|
| 0 | VERSION() | Returns 22. |
| 1 | EXIT(status) | Terminates the caller. Essential exits halt the session. |
| 2 | CALL(endpoint, offer_count = 0, expected = 0) | Pass up to eight full endpoint handles in the handle list. The kernel checks them before delivery and again on acceptance. Expected reply 0 accepts either contract, 1 requires a value, 2 requires a handle. A mismatch returns DENIED. Self-calls and unsuitable or stale offers return DENIED. Revoked endpoints return CLOSED. Excess offers or an invalid reply selector return INVALID. Sends the message page's request and waits for the service's result. Wrong operation or handle returns DENIED. A required slot that cannot be reserved returns NO_SPACE before delivery. A circular call returns [DEADLOCK](#circular-waits). |
| 3 | RECEIVE(self, mode=0) | Returns the number of offers. Mode 0 blocks for a call. RECEIVE_POLL (1) returns WOULD_BLOCK if none is pending. Other modes return INVALID. Receiving again before a reply returns BUSY. |
| 4 | REPLY(result, transfer) | With transfer zero, return an ordinary result or a negative service error. For a capability reply, send (0, handle) to move an endpoint or ordinary wait handle into the reserved slot. The caller receives a new local handle. A terminated caller or detached request leaves one reply obligation. REPLY consumes it with ABANDONED and moves nothing. Any other missing caller or malformed result returns INVALID. Unauthorized transfer returns DENIED. |
| 5 | CREATE(factory) | Returns a control handle or NO_SPACE. |
| 6 | MAP(control, address, flags) | Copies one full staging page into a new private page of a building task. Requires aligned, unused image space and R, RX or RW permissions. |
| 7 | GRANT(control, slot, source, operation) | In an empty child slot above 1, install an ordinary endpoint from receive or control authority. Use a port delegation with operation zero for COM1 or four for its interrupt. Frame statistics use operation zero. The paired factory can also grant [host notice access](syscalls.md#grant). |
| 8 | START(control, entry, essential, private_pages) | Requires control of a building child. Checks entry and startup data. Allocates the stack, buffer, startup and optional [private region](#program-entry) before making the child runnable. Pass zero for ordinary launches. |
| 9 | ABORT(control) | Releases the unfinished child and consumes its control handle. |
| 10 | WAIT(handle) | Consume one wait capability and return zero with a [completion record](#structured-process-completion). May block until exit. Invalid authority returns DENIED. [DEADLOCK](#circular-waits) keeps the wait handle valid. |
| 11 | IN(port, offset) | Read one byte from COM1 offset 0 through 7. The paired Host_Notice owner uses offset zero to read a pending notice. |
| 12 | OUT(port, offset, value) | Write the low byte to the selected COM1 register. The paired Host_Notice owner uses offset zero for a checked reply to the notice it read. |
| 13 | SLEEP_TICK() | Suspends the caller until the next timer interrupt. |
| 14 | STATS(selector) | Zero counts the caller's exhausted turns. A Frame_Stats capability reads the free-frame count. |
| 15 | GRANT_WITH_REPLY_CAP(control, slot, source, operation) | Like GRANT for endpoints only. A successful reply must move one capability. |
| 16 | MAKE_WAIT(control) | Consume control and return a new one-use wait handle in the same slot. At the generation limit return NO_SPACE without consuming control. Requires a started, nonessential task. An exited task with retained status qualifies. |
| 17 | WAIT_ANY(count, time, release_count = 0, mode = 0) | Return 0 and write a [private result](#waitable-events), or a negative error. Mode 0 uses relative milliseconds. Mode 1 takes an absolute monotonic nanosecond deadline. An indefinite wait on one child or request can return [DEADLOCK](#circular-waits). |
| 18 | SET_READY(self, operation, level) | Set (1) or clear (0) readiness for a method on the caller’s own service. The caller must supply its Receive capability. Up to 32 methods can be asserted at once. |
| 19 | CLOSE(handle) | Drop a local capability or release an invalidated slot. Empty slots and SELF return DENIED. |
| 20 | DUPLICATE(endpoint) | Return an exact local copy or NO_SPACE. Other live kinds return DENIED. |
| 21 | MINT_ENDPOINT(self, operation, reply_cap) | Return a local endpoint to the caller's own receive capability or NO_SPACE. The reply flag must be 0 or 1. |
| 22 | ACCEPT_ENDPOINT(op = 0, expected = 0) | Copy the next offered endpoint. Both zero accept any contract. With expected 1 (value) or 2 (handle), check the full method and reply kind. DENIED on mismatch, CLOSED after revocation, INVALID for bad parameters or no caller, NOT_FOUND without an offer, NO_SPACE if full. Failure leaves the offer pending. |
| 23 | GRANT_COPY(control, slot, endpoint) | Install an exact copy in an empty slot above 1 of a building task. |
| 24 | REVOKE(self, operation) | Invalidate existing copies of one method on the caller's own service. |
| 25 | STARTUP_HANDLE(slot) | Return the handle if the slot still holds an original startup grant or its revoked entry. Otherwise return CLOSED. |
| 26 | REVOKE_DESCENDANTS(endpoint) | Invalidate all descendants of a held endpoint. Return CLOSED for a revoked endpoint and DENIED for stale or unsuitable handles. |
| 27 | ENDPOINT_INFO(endpoint) | Return REPLY_VALUE or REPLY_HANDLE and set the caller’s message operation to the granted method. |
| 28 | ATTACH(child, slot, driver, lifetime) | Only init holds the [trusted boot claim](kernel.md#diagnostic-pci-claim). It may attach one direct role per building task. Use the original boot lifetime and pass zero for driver unless mapping a storage exchange page. Slot 4 with driver zero requests the diagnostic pixel mapping. Slots 5–7 assign storage devices. These are [logical role indices](../manual/10-devices-and-drivers.md#102-device-grants) in the paired image, where a direct grant also requires a live coordinator selection. Supplying the storage driver control maps one of its exchange pages into a building peer. The slot’s bits 8 and up then select page 0, 1 or 2, one for each volume the driver can serve. They must be zero without a driver. Slot 8 with driver zero requests the [trusted Virtio-GPU grant](../manual/10-devices-and-drivers.md#104-the-virtio-gpu-grant). Slots 9 and 11 assign the [primary keyboard and pointer](services.md#normal-grid-startup). In the paired image, [standby roles](../../shared/abi/pci.odin) 2 and 3 identify their respective spares. All four input roles require driver zero. |
| 29 | CONTROL_ENDPOINT(control, method, returns_handle) | Derive a local endpoint from held child control. The final argument must be 0 or 1. |
| 30 | REARM_SERIAL(interrupt) | Clear the pending UART event and allow IRQ4 delivery again. |
| 31 | DEVICE_IRQ(handle=0) | Reopen the activated driver’s reserved MSI or MSI-X route on Q35. Pass that handle to clear pending state. |
| 32 | MONOTONIC_NS() | Elapsed nanoseconds on the wait clock. PC has 10 ms resolution. No handle required. |
| 33 | CREATE_RESERVED(factory, key, pages) | Admit or reuse one private role. Return a new control handle. A zero key, fewer than 22 pages, more than the physical frame table or a changed page budget returns INVALID. An occupied role returns BUSY. Insufficient task, frame or handle capacity returns NO_SPACE. |
| 34 | RETIRE_RESERVATION(factory, key) | Release an idle role. Zero returns INVALID, an unknown key returns NOT_FOUND and a live or uncollected instance returns BUSY. |
| 35 | TASK_ACCESS(control, rights) | Derive a local grant during construction. Use a nonempty subset of INSPECT (1) and TERMINATE (2). The grant cannot be copied or moved. The separate private operation RETAIN_SHELL_STOP (0x534801) marks the initial factory’s exact shell construction slot once and returns zero. |
| 36 | INSPECT(access) | With INSPECT, return RUNNABLE (1) or BLOCKED (2). Only started, nonessential targets qualify. |
| 37 | TERMINATE(access) | With TERMINATE, stop another started nonessential task and return zero. The wait owner receives a Terminated result. |
| 38 | SUBMIT(endpoint, expected, guard = 0) | Snapshot the message and return a local [request handle](#waitable-requests). Require REPLY_VALUE or REPLY_HANDLE. No offers. |
| 39 | COLLECT(request, cancel = 0) | Return WOULD_BLOCK if pending or zero and a separate result. Use 1 to cancel and collect atomically. |
| 40 | ACCEPT_LOCAL(expected) | Consume the next live offer only if it targets this receiver and matches the reply kind (1 value, 2 handle). Return zero and its full method in `message.op`. INVALID for a missing caller or bad kind, NOT_FOUND for no offer, CLOSED on revocation or abandonment, DENIED on mismatch. Failure consumes nothing. |
| 41 | POWER(factory, action, version, 0) | Init only. Version must match ABI 22. Q35 power-off (1) or reset (2). A successful transition has no reply. See [ADR 078](../design/decisions.md#078--require-a-live-storage-barrier-before-guest-power-changes). |

[Local acceptance](../../kernel/capability.odin) authenticates a service’s own endpoint without allocating a handle or calling the offered endpoint. The server must save the incoming method before the call. The client keeps its handle. A successful check proves authority at that instant. Interpret the returned method against the service’s live bindings and enforce the operation’s rights there. See [two-grant moves](../design/decisions.md#070--move-documents-atomically-within-a-volume).

Unknown numbers return INVALID. The status values are INVALID (−1), DENIED (−2), BUSY (−3), NO_SPACE (−4), NOT_FOUND (−5), BAD_IMAGE (−7), CLOSED (−8), WOULD_BLOCK (−9), DEADLOCK (−10), ABANDONED (−11) and CANCELLED (−12). ABI 7 retires the former fault sentinel −6. Init aborts a partially constructed child if any setup step fails.

## Waitable requests

Use [`rt.submit` and `rt.collect`](../../shared/native/request.odin) for work that must coexist with input or cancellation. Set the method and payload as for CALL. [SUBMIT](../../kernel/request.odin) checks the endpoint, method, reply type and length. A guard is an optional, separately checked local endpoint. It grants no authority to the server. A closed guard returns CANCELLED. Loss of that exact guard while pending cancels the request, even after delivery.

A task can have up to two outstanding submissions to different servers. Each has a protected message and result, a local Request handle and a hidden destination for a possible handle reply. The first record is local to the task. The kernel keeps enough secondary records for every task to hold one, including services and owners in cleanup. No other task can take that capacity. Both submissions still require local handles. These are current implementation limits. Missing request or handle capacity returns NO_SPACE before delivery. Collect or close a request before submitting again to the same live server, including through a different endpoint. A duplicate submission returns BUSY. A synchronous call to the same server while pending also returns BUSY. Calls and submissions share the receiver's oldest-first order. RECEIVE returns zero offers. Reuse the private message page freely after submission.

WAIT_ANY observes each completion separately until collection or close. Completions may arrive in either order. Collect by the original request handle and consume each restored message before reusing the page. A successful COLLECT consumes the request and writes a 16-byte `Request_Result` at `BUFFER + 3752` with a 64-bit kind and signed value. Check the syscall status first. The result has three possible kinds.

| Kind | Meaning |
|---|---|
| Replied (1) | The reply already arrived. COLLECT restores the message and exposes the value, service error or transferred handle. A concurrent cancellation leaves this result intact. |
| Rejected (2) | The server never accepted this request. The value reports CANCELLED or CLOSED. |
| Unknown (3) | The server accepted work before cancellation or loss of the peer. The value reports CANCELLED or CLOSED. Check for effects before retrying. |

CLOSE discards the request, including an uncollected transfer. A detached server owes one reply which returns ABANDONED without moving the transfer. Revoking the source alone withdraws queued work. To detach after acceptance, use a guard or explicitly cancel. A timed wait alone leaves the request live.

## Circular waits

Before blocking a task, the kernel follows pending or accepted CALLs, WAIT and indefinite WAIT_ANY on one child or one or two requests. Either request may unblock a pair. If the dependency returns to the initiating task with no independent path, [ADR 058](../design/decisions.md#058--reject-the-operation-that-would-close-a-circular-wait) requires DEADLOCK (−10). This also covers the opposite arrival order, where a child calls the parent already waiting for it. Self-calls remain DENIED. Ordinary validation errors and lack of space for a reply take precedence.

A refused operation exposes no offers, takes no place in the queue, retains the wait handle and leaves an existing reply obligation intact. A failed WAIT or WAIT_ANY clears its own result. Service errors can also be forwarded, so the status alone cannot establish whether an earlier operation took effect. Resolve the dependency before retrying. Polls, deadlines, mixed wake sources and service readiness do not form edges. A peer can still stall or never reply.

## Structured process completion

`rt.wait(child)` returns a copy of the child's completion and a separate status for WAIT. Check the status first. The [shell](../../user/shell/main.odin) uses this distinction to distinguish signed exit codes, faults and authorized stops.

```odin
result, rc := rt.wait(child)
if rc != 0 {
    // The wait failed. No child result is available.
} else if result.kind == .Exited {
    // All signed exit codes are valid, including -6 and -2.
    code := result.exit_code
    _ = code
} else if result.kind == .Terminated {
    // An authorized stop. Check any side effects before retrying.
} else if result.kind == .Faulted {
    fault := result.fault
    // Only page faults supply an address.
    if fault.vector == abi.PAGE_FAULT { _ = fault.address }
}
```

| Outcome | WAIT status in RAX | Completion |
|---|---|---|
| Child called EXIT | 0 | `.Exited` with the exact signed 64-bit exit code |
| Authorized stop | 0 | `.Terminated` with zero exit and fault fields |
| Child took a CPU exception | 0 | `.Faulted` with vector, error code, instruction pointer and page-fault address |
| Wrong, closed or consumed wait handle | DENIED | Zero record with kind `.None` |

The kernel writes [`abi.Completion`](../../shared/abi/abi.odin#L130) to the final 48 bytes of the waiter's private buffer page at `abi.BUFFER + abi.COMPLETION_OFFSET`. Six 64-bit words hold the tag (0 None, 1 Exited, 2 Faulted or 3 Terminated), exit code, exception vector, CPU error code, saved RIP and fault address. Unused fields are zero. The address is CR2 only for x86 page faults (vector 14). A vector without a hardware error code has error code zero.

An admitted WAIT consumes one wait right. If the child finishes first, the kernel retains the record until collection or abandonment. Otherwise the kernel writes the same record before waking the waiter. WAIT leaves the IPC message intact. Another WAIT or reuse of the full staging page can overwrite the record. The runtime copies it immediately. WAIT_ANY only observes readiness.

## Waitable events

A factory may watch a started nonessential child’s Control handle directly. Its ready bit indicates retained exit, just like a Wait. It still requires MAKE_WAIT and WAIT for collection. Building and critical children are denied. Single-child cycle detection applies to both kinds. The [grid supervisor](../../user/init/supervisor.odin) uses this extension to issue grants until exit without a second lifetime handle. The ABI 22 record layouts and system call numbers are unchanged.

ABI 22 returns status in RAX. The kernel clears the private 24-byte `Wait_Result` at `BUFFER + 3768` on entry. Both immediate and parked completions return three `u64` fields. Bits in `ready` and `closed` correspond to the caller’s slots. Bit 0 of `flags` indicates expiry. A valid wait can report all three together. Closure includes a revoked endpoint in a release watch. The last release of a live endpoint sets readiness. No result survives a failed wait in the page.

Use `events, rc := rt.wait_until(handles, due_ns)` with a nonnegative absolute time from the same clock as `rt.monotonic_ns()`. Keep the deadline across retries. For a relative timeout use `rt.wait_events(handles, timeout_ms)`. Zero polls without expiry, −1 waits indefinitely and positive milliseconds round up to a number of global 10 ms boundaries. The first boundary can be imminent. Both wrappers take an optional final list of release watches. Check `rc` first, then `rt.is_closed(&events, handle)`, `rt.is_ready(&events, handle)` and `events.expired` independently. The runtime copies the result and matches full handle generations, so subsequent calls and slot reuse leave the saved observation intact.

The simpler `rt.wait_any` helper returns a ready mask, zero for a quiet poll or timeout, and `CLOSED` for any closed endpoint. Use it when a single closure ends the operation.

[The native wrappers](../../shared/native/events.odin) take a list of local handles. Use `rt.ready(events, handle)` only with handles from that wait. Bit `1 << abi.slot_of(u64(handle))` reports readiness for the corresponding slot. Check errors before interpreting the bits. For example, a shell with input and a live child wait handle can do the following in its event loop.

```odin
input := rt.handle(protocol.INPUT)
events := rt.wait_any([]int{input, child}, 1000)
if events < 0 { rt.exit(1) }
if rt.ready(events, child) {
    result, rc := rt.wait(child)
    // Remove child from future waits. Check rc before inspecting result.kind.
    _, _ = result, rc
}
if rt.ready(events, input) {
    buf: [64]u8
    n, status := rt.try_read(input, buf[:])
    // Use buf[:n] on success. Retry on WOULD_BLOCK.
    _, _ = n, status
}
```

Readiness remains asserted while the condition holds. Waiting does not consume any resource. A Wait handle reports a completed child until WAIT collects it. A [request](#waitable-requests) reports a retained result until COLLECT or CLOSE. A [release watch](#capability-lifetime-and-revocation) reports an endpoint with no descendants. Receive reports a pending call until RECEIVE accepts it. Watching Receive with a reply outstanding returns BUSY. An endpoint reflects the level published by its target for exactly its granted method. Multiple handles can be ready together. Another client may take the available data before a retry.

The kernel checks all handles before sleeping. An empty list, duplicate slot, invalid count or mode, negative absolute deadline or relative timeout below −1 returns INVALID. A stale, unowned or unsupported capability returns DENIED. Only endpoints support release watches.

## Messages and services

The [user-space protocols](../../shared/protocol/protocol.odin) define method numbers and grant names. Endpoint grants admit any 64-bit method, including zero. CALL checks all 64 bits for equality. An operation number alone carries no extra rights.

CALL and WAIT_ANY read [a list of 32 unsigned 64-bit handles](../../shared/abi/abi.odin#L144) at `abi.BUFFER + abi.HANDLES_OFFSET` (offset 3792), immediately before the completion record. CALL snapshots the first `offer_count` handles. WAIT_ANY takes `count` total handles with the last `release_count` entries reserved for release watches. Neither operation sends this list as message bytes.

The fixed page at `0x401fe000` is private to each task. Its first 528 bytes contain a 64-bit operation, a 64-bit length and 512 payload bytes. The length is checked before delivery. The kernel copies the fixed structure between physical frames it already owns. A server should read only the declared payload. Each new request replaces the previous contents. MAP and START reuse this page with their own layouts.

| Service | Request | Reply |
|---|---|---|
| Console READ (1) | One byte giving the requested capacity minus one | Zero with 1–256 buffered bytes up to that limit, or WOULD_BLOCK |
| Console READ (1) | Two bytes `01 01` | Discard queued input. Zero with no bytes. |
| Console WRITE (2) | Up to 256 bytes on a write endpoint | Number of bytes queued, possibly a short prefix, or WOULD_BLOCK for a full queue |
| Init LAUNCH (3) | Offer tags and private labels, selector and argument vector | Positive wait handle, or a negative status for an unknown, malformed or unavailable program |
| Init CONSOLE_READY (4) | Empty payload from the console, no offers | Zero on setup |
| Init INIT_LOG (35) or SECOND_LOG (38) | Empty payload on the private diagnostic grant | Consume one queued line, at most 64 bytes, or WOULD_BLOCK |
| Init INPUT_EXIT (36) and SCENE_EXIT (37) | Empty payload reads a retained [Exit_Report](../../shared/protocol/supervision.odin). | Reads preserve readiness. Absent reports return WOULD_BLOCK. Only the serial monitor diagnostic allows an eight-byte acknowledgement here. |
| Init REPLACE_INPUT (41) and REPLACE_SCENE (42) | Private desktop methods. One eight-byte instance, no offers. Zero creates the initial scene only. | New action or scene control endpoint. Installation acknowledges that exact exit. BUSY while live, DENIED for stale requests, NO_SPACE at the automatic retry limit unless init is handling an explicit desktop retry. |
| Init SCENE_FOCUS (43) | Only the compositor gets this endpoint. Empty payload, no offers. | Fresh INPUT_FOCUS grant or CLOSED if unavailable. |
| Init RESOLVE (5) | A collection label without `@` on the namespace grant | A fresh root endpoint or an error |

[Storage v1](storage.md) specifies provider methods, sessions, the block exchange and durability. Device IRQ handles are waitable alongside IPC and child completion.

Console READ and WRITE operate on separate 512-byte queues. READ readiness means at least one byte. WRITE readiness means at least one byte fits at observation time. The [console](../../user/console/main.odin) waits on COM1 interrupts and requests, masks delivery while draining the UART and rearms IRQ4. If its input queue fills, the driver stops draining the UART until a client reads. Sustained input can overrun the hardware FIFO.

## Factory reservations

Only init holds the factory. A private nonzero key names one reservation for this boot. The page budget includes four address-space tables, sixteen stack pages, startup, buffer, mapped image pages, role-specific mappings and any extra private pages plus one table for every 512 of those pages, rounded up. Use the same budget when retrying. A successful CREATE_RESERVED protects the task record and the init handle slot before mapping the image. Control becomes a wait in that slot with a fresh generation. ABORT returns construction resources to the same reservation. Collect a retained completion before retry or retirement. Ordinary CREATE cannot consume protected capacity. Frame statistics still report all physically free frames, including held frames.

On the normal grid [init](../../user/init/main.odin) uses the same mechanism for [one foreground command per terminal](../design/decisions.md#066--protect-one-foreground-command-per-terminal). EXECUTE_FIRST + slot identifies the reservation after validation. A public LAUNCH request never selects it. A command that needs more than 30 frames uses ordinary capacity. The construction slot stays reserved in init after transfer of the wait to the shell.

## Shell supervision

Init and the console remain essential on serial boots. The console receives `os.serial`, `os.com1_irq`, `diagnostics` and a temporary `os.console_setup` grant. It sends CONSOLE_READY with no offers and closes setup after the reply. Each graphical terminal has its own diagnostic grant on grid boots. The second terminal gets SECOND_LOG (38). Shells and applications receive neither setup nor diagnostic access.

The optional [boot display service](../../user/display/main.odin) is a separate nonessential task. Only it receives the diagnostic scanout mapping. Init grants the console a value-reply endpoint named `os.boot_display` for [PRESENT](../../shared/protocol/display.odin), method 5. A zero-length request returns two 32-bit dimensions. To update pixels, send four 32-bit fields for x, y, width and height followed by one RGB triple for a fill or exactly one RGB triple per pixel in row order. Up to 165 triples fit. No offers are accepted. The service validates the entire rectangle before writing, uses the device pitch and returns an empty reply. This copied diagnostic protocol exposes no GPU commands. Both backends use it. The [slot 8 grant](../../shared/abi/virtio_gpu.odin) uses version 1 for one backing and version 2 for the [paired grid](../manual/11-graphics-and-display.md#paired-scanout). The fixed paired grid uses a two-byte PRESENT query and commit command with [protected CPU image offers](../manual/11-graphics-and-display.md#bulk-composition). The [floating path](desktop.md#showing-a-frame-and-recovering-it) uses `Final_Image` to arm and switch an output. Only the separately granted worker can supply STAGE_PIXELS. Ordinary applications gain no image or device rights.

Only init derives [DISPLAY_STOPPED](../../shared/protocol/display.odin) on the grid display and [KEY_RECOVERY](../../shared/protocol/supervision.odin) on the keyboard. Both take exactly three bytes (version 3, action, reason), no offers and a value reply. Reasons 1–3 identify the input service, scene and desktop. Reason 4 identifies final driver loss and is valid only with Disable. Reason 5 freezes the display during standby admission. Only after parking the new keyboard can init offer F12. Neither PRESENT nor KEY_EVENT authorizes recovery.

* Park (0) revokes KEY_EVENT and KEY_RESET. Freeze (1) revokes PRESENT and paints a fixed [warning](../../user/display/stopped.odin). Offer (2) requires the same frozen reason and adds the F12 instruction after collection.
* Retry (3) asks the parked driver for one fresh F12 press and release. Its asynchronous caller remains free to supervise other work. Resume (4) requires the matching offer and permits fresh PRESENT grants. Disable (5) closes presentation for the boot after keyboard driver loss.
* A paired launch without the host notice link uses Offer_Local (6) on the display and Ask (7) on the keyboard in place of Offer and Retry. F12 requests a second prompt. Confirm (8) paints it for the same frozen reason. Only after that reply does Accept (9) wait for a fresh F11 press on the parked keyboard. Consume the gesture before Resume. A failure on a configured link cannot select this sequence.
* Init gives only the rebuilding desktop GRID_READY (47, value reply, version byte 3, no offers). It confirms attachment with live service monitors and completes the [explicit attempt](../design/decisions.md#082--retry-a-stopped-desktop-through-the-boot-devices). Init revokes the method on desktop withdrawal.

Only a replacement Bochs display receives `os.display_setup` for DISPLAY_READY (method 6). It calls the console with an empty payload and one value-reply PRESENT offer. The console checks that any previous endpoint is closed, accepts the typed offer and replies before querying the replacement. A matching boot mode permits a [full repaint](../manual/11-graphics-and-display.md#113-console-mirroring-and-display-recovery). Init permits up to three replacements per boot. The paired Virtio-GPU service can reset the device once per boot. On exit its DMA pages remain quarantined.

[Init](../../user/init/supervisor.odin) starts the fixed `shell` boot role without the essential flag. Each instance receives fresh `os.output` and `os.launcher` endpoints. Serial shells also receive `os.input`. Storage images also grant the supervised shell `os.collections` for on-demand resolution. The scheduler fixture substitutes `os.frame_stats` for input and receives two test-only report grants. The replacement starts with a fresh command buffer. The serial console or graphical session survives. The graphical shell exchanges `os.shell.start` for a foreground controller and receives the [managed launcher, inspection and stop grants](#managed-commands).

* Init watches its own Receive handle, all supervised shell waits and service exits together. It collects every ready completion once before servicing a pending launch. A queued call can be revoked after WAIT_ANY. `rt.receive_offers(poll=true)` then returns `(nil, 0)` so the loop can watch again. An accepted call with zero offers still has a message.
* A clean exit, error exit, fault or failed start counts toward **four automatic attempts per terminal per boot**. A successful start never resets the budget. Between automatic attempts init waits for 100 ms of idle time or eight receive wakeups, whichever comes first. It handles launches as they arrive. The wakeup bound prevents a busy launcher from postponing a retry indefinitely.
* Serial exhaustion ends with `init: shell restarts disabled`. Grid exhaustion preserves the per-role reservation. If MAKE_WAIT fails after START, init disables replacement immediately because a reader may already be running.
* Only the current desktop holds [SHELL_RECOVERY](../../shared/protocol/supervision.odin) (46, value reply, version 2, no offers). A version byte requests four u64s, the two stopped shell attempts followed by the two session offers. Zero means no offer. Reading clears readiness but keeps the offers, including across desktop replacement. A packed version byte, zero-based slot byte and exact u64 attempt number consume one offer. Init publishes the next offer only after the owning session drains its diagnostics.
* [SESSION_RENEW](../design/decisions.md#083--contain-session-loss-to-one-terminal) (48, handle reply, no offers) takes three bytes for version 1, slot and operation, then an exact little-endian u64 offer. Operation zero starts a fresh terminal and returns SESSION_CONTROL. Operation one fetches SCREEN_READ for that live instance. The desktop arms the displayed shortcuts with two INPUT_ACTION bytes, version 1 and a two-bit slot mask. Newly armed slots revoke old read, status and target methods.
* The [compositor](../../user/compositor/shell_recovery.odin) receives only a visibility mask. The [INPUT_FOCUS](../../shared/protocol/keyboard.odin) packet has three bytes for version 2, one-based target (zero clears) and a retry flag. Only a visible target may arm retry. The input service resets the driver generation and routes a fresh Ctrl+R as a slot-specific action. Clearing selection disarms the action. The [replacement](../design/decisions.md#081--allow-one-user-requested-shell-retry-in-the-original-terminal) starts with fresh grants and requires reactivation.
* The kernel frees a dead shell's frames and closes its handles. Collection makes the slot available to the next shell instance. Its reservation bars ordinary launches until retirement. Abandoned waits leave live children running independently. Init withdraws the shell’s output branch before reporting its exit or restarting it. Children get CLOSED on that branch and on endpoints targeting the lost shell. Independently granted services retain their own policies. A replacement inherits none of their waits.

Init and the serial console are essential tasks on serial boots. The [grid boot path](services.md#normal-grid-startup) skips the serial console. Supervision covers completion, so a hung task or synchronous call can still stall progress.

The [desktop](../../user/compositor/desktop.odin) has an independent budget of four automatic attempts. The input service accepts a DESKTOP_LIFETIME (39) endpoint with an empty INPUT_ACTION request at registration. The scene offers a SCENE_LIFETIME (44) endpoint on its first INPUT_FOCUS request to each provider. Closure of either lifetime cancels input. Each grid view watches its own binding and action endpoints for closure and exits on desktop loss. A replacement reconstructs the layout from the live sessions, refreshes grants and requires deliberate focus. [Closing a window](../manual/12-terminal-and-input.md#keymap-and-shortcuts) leaves the application’s input and output handles intact. Reads wait for reactivation and output still updates the session. Shells and applications do not participate in the registration.

## Graphical terminal I/O

The [private paired window link](../design/decisions.md#164--acknowledge-host-input-interruptions-independently) has one unanswered byte at a time. For relative capture, the [presenter](../../tools/present_delivery.h) sends 6 on F10 down and 7 to check the same interval after release and while captured. The [relay](../../tools/interactive.py) sends `e0` to arm and `e8` or `ec` to check, using the sequence parity. Only `f0`, `f8` and `fc`, respectively, approve. An echo refuses. No other response, including the firmware boundary `f4`, grants capture. The kernel preserves pending replies across owner changes but forces refusal for an inherited capture check. The normal input service forgets the interval on withdrawal. The parked keyboard cannot approve it.

The presenter asks again after 100 ms while captured and releases locally after 300 ms without renewed permission. These are private policy intervals from request issue. A pending reply cannot extend its previous deadline. Absolute mode has no renewal traffic.

The grid's private [CONTROL](../../user/compositor/grid_scene.odin) paint request carries `r`, version 1 and a zero-based slot byte. Success returns a PAINT grant plus a nonzero scene-local 64-bit window ID. On the current SOURCE grant, a [selection](../../user/compositor/selection.odin) carries version 1, a one-byte action (0 clear, 1 window, 2 point, 3 transfer), the 64-bit ID and two unsigned 32-bit coordinates packed in that order. Unused fields must be zero. A miss or stale window returns NOT_FOUND. A successful selection returns a revision for one tagged frame. A window ID alone authorizes no operation.

Window and Transfer both require a live ID and zero coordinates. The [scene](../../user/compositor/experiment_input.odin) records a deliberate Window choice for [activation history](../../user/compositor/task_strip.odin). Transfer can pass focus to an eligible survivor after minimize or detach without changing that history. On the paired path the scene can present the new focus cue over a retained image without another view paint.

On the normal grid the desktop gives each [view](../../user/compositor/grid_view.odin) a snapshot and two waitable endpoints scoped to slot *n* (0 or 1). An empty VIEW_BIND (70 + *n*) fetches a live PAINT grant and a Bind message. Empty VIEW_ACTION (72 + *n*) fetches Select, Replace or a diagnostic Repaint. Neither accepts offers. [Version 1](../../user/compositor/view_control.odin) packs a version byte, action byte and two 64-bit IDs. Binding is nonzero. Only Select has a nonzero selection ID. A view echoes a completed Bind, Select or Repaint on VIEW_ACTION. Stale acknowledgements return CANCELLED. Replace requests clean exit. Only the matching [grid presentation](../manual/11-graphics-and-display.md#the-frame-lifecycle) can activate input.

The [normal grid](../manual/12-terminal-and-input.md#122-wiring-on-the-normal-graphical-boot) and [grid and flow tests](../../tools/test_display.py#L403) implement part of [protocol D](../design/decisions.md#029--separate-terminal-text-from-interactive-operations) in user space. The terminal grants one active pair of READ and LINE_EDIT endpoints. The shell delegates a fresh pair to `edit`. A workspace shell receives its own controller to activate its job and launch nested commands. `echo` gets only WRITE. The view reads a separate private snapshot. These service methods need no additional kernel call.

The [normal input process](../../user/compositor/boot_input.odin) alone holds the driver’s KEY_EVENT and KEY_RESET endpoints. The compositor holds INPUT_FOCUS, the desktop holds INPUT_ACTION and the terminal holds separate INPUT_READ, INPUT_STATUS and INPUT_TARGET endpoints. Reads carry a generation. Status remains observable with a full terminal queue. Applications use the same READ grant for taps and repeats.

An empty [KEY_EVENT](../../shared/protocol/keyboard.odin) request still returns one 12-byte report. At repeat expiry the input service sends the single byte `0x01`. The reply contains a nonzero 64-bit generation followed by 1–65 ordered pairs of 16-bit key code and value. The driver samples the producer once, so at most one prefetched key and 64 ring entries contribute. An empty queue returns `WOULD_BLOCK`. The service checks the entire reply before applying it. [ADR 059](../design/decisions.md#059--sample-queued-key-releases-before-repeating) defines ordering with controls and repeat.

KEY_RESET returns a fresh positive generation. An empty request discards the prefetched report and completed backlog. During Ctrl+] navigation, version `0x01` also returns that final batch in the KEY_EVENT snapshot format, tagged with the old generation. An empty batch has zero payload bytes. Only the input service sees it. It checks the old generation, tracks the continuing gesture through Ctrl release and discards all other input. A replacement scene or desktop starts without the gesture.

The [normal two-shell image](../manual/12-terminal-and-input.md#122-wiring-on-the-normal-graphical-boot) and [two-window diagnostic](../../tools/test_grid.py#L2981) use the same private service methods. INPUT_FOCUS takes the [version 2 focus packet](../../shared/protocol/keyboard.odin). The scene selects target zero to stop delivery or a one-based target for ordinary input or shell recovery. The grid supports two targets. The scene rejects invisible targets. Init grants the first reader methods 25, 26 and 30 and the second reader [32, 33 and 34](../../shared/protocol/keyboard.odin) for read, status and target control respectively. Only the method on the granted endpoint selects the queue. A background Start arms its own reader for the next focus change without resetting the current stream. These methods are internal to the graphical services. The application READ protocol is unchanged.

The [paired reader](../../user/compositor/reader.odin) (`OFFLINE_KIT`) uses private version 3 for both operations on INPUT_READ. The service distinguishes them by request length. A malformed request returns `INVALID`.

| Request | Service behavior |
|---|---|
| `Reader_Request` (32 bytes) | Supply version, limit (1–6), keyboard generation, pointer generation and layout. A pending status change or mismatched generation or layout returns `DENIED` without draining input. Otherwise return a version 3 `Reader_Packet` with the available events in sequence order up to the limit, even if only one is ready. Return `WOULD_BLOCK` if none are eligible. |
| `Reader_Receipt` (24 bytes) | Supply version, a zero reserved field, keyboard generation and a nonzero sequence. The target must be active. The generation must be current and the sequence must match the last deliberate byte copied to this terminal. Otherwise return `DENIED`. Success consumes that sequence once and leaves later typing pending. |

The packet carries an eight-byte version and count header followed by exactly that many 52-byte events. Kind `0x8003` is a primary press that starts a new click sequence. It requires the same button code, coordinates, generation and layout checks as kind 3. The terminal forgets the preceding click immediately before processing this press. Earlier events keep their order. No coordinates from the intervening hover are delivered.

The [terminal](../../user/compositor/terminal_session.odin) checks the version, count, length, increasing sequence numbers and each event's generation and mapping. Only `Key_Down` events with codes 1–255 advance the receipt sequence. Repeats, pointer events and scroll commands leave it unchanged. The terminal sends a receipt only after a successful, nonempty foreground READ reply drains its byte queue. An abandoned reply sends none. [Confirmation](../design/decisions.md#164--acknowledge-host-input-interruptions-independently) covers handoff to the reader. Command completion and durable storage require separate evidence.

INPUT_STATUS has its own request identifier. The paired terminal sends `rows-v1` to opt into scrolling. Its `Reader_Status` reply combines [keyboard status](../../shared/protocol/keyboard.odin) with the pointer generation and layout, both zero without a pointer grant. The [byte diagnostic](../../user/compositor/boot_input.odin) instead sends an empty INPUT_STATUS request for keyboard status alone and supplies just the keyboard generation to INPUT_READ for one byte.

In both paths keyboard status contains a nonzero 64-bit generation and three 32-bit flags for active delivery, unresolved loss and a pending Ctrl+C, followed by four padding bytes. Each flag is 0 or 1. Active delivery excludes unresolved loss. Reading status consumes pending cancellation. The service publishes the latest levels before replying. A terminal that reads status checks readiness and closure again before returning local text. A racing application READ may return `WOULD_BLOCK`. Use the existing wait and retry path.

Loss of either data or status releases the whole binding. Only a trusted issuer may vouch for a new set of grants to the same target. The terminal checks each method and reply kind. It resets the stream and requires deliberate reactivation for a surviving reader. The [Q35 diagnostic](../../tools/test_grid.py#L525) supplies fresh grants from the same service. A [replacement provider](../manual/12-terminal-and-input.md#128-recovery) issues both sets directly. No ordinary application, desktop or view receives SESSION_INPUT.

| Grant | Method | Behavior |
|---|---|---|
| Active reader (`keyboard` in `edit`) | READ (1) | Same capacity and retry rules as the serial console. While focused the grid receives printable ASCII, Enter and editing actions. The grid and flow test supervisor uses synthetic input. |
| `os.output` | WRITE (2) | Accept 0–256 bytes of complete UTF-8 per request. Return the original byte count and an empty payload. Invalid encoding or length returns INVALID. If a grid row or flow paragraph exceeds 480 bytes, return NO_SPACE. Both leave that request unapplied. |
| Active editor (`line` in `edit`) | LINE_EDIT (19) | [Version 1](../../shared/protocol/line.odin) in one byte, a little-endian 16-bit caret offset and 0–256 printable ASCII bytes. Grid only. The offset may equal the byte length. Reply zero with an empty payload on success. |
| Separate foreground clear grant | TERMINAL_CLEAR (45) | One [version byte](../../shared/protocol/terminal.odin) set to 1, no offers. Clear the current grid and home the caret. Reply zero with an empty payload. Reject other lengths, versions and layouts. |
| `os.terminal.edit` | TERMINAL_EDIT (7) | Diagnostic only. [Two bytes](../../shared/protocol/terminal.odin) for version 1 and action 1 (erase previous grapheme). Reply zero with an empty payload. Reject other versions, lengths, operations and offered handles. |
| Supervisor discovery grant | TERMINAL_INFO (8) | [Query](../../shared/protocol/terminal.odin) with one byte for version 1. Reply zero with two bytes, version 1 and layout (0 grid, 1 flow). The supervisor verifies the immutable type after registration and closes the grant. The shell and echo receive no discovery grant. |

The [private shell binding and foreground protocol](../../shared/protocol/foreground.odin) uses version 5. Ordinary one-byte READ and LINE_EDIT are unchanged. The new two-byte READ `01 01` (version 1, action 1) requests a fresh input boundary with no offers. Only an active editor that has already started reading may use it on the grid. The session discards queued input and refreshes the input target while retaining the same reader and line grants. The serial console clears its receive queue. Each controller has a distinct handle-reply method in 0x100–0x11F. The runtime reads the method with SYS_ENDPOINT_INFO. The kernel checks it on CALL. Each FOREGROUND request starts with two bytes, version and action, with zero offers. Only Track adds a payload. The [terminal](../../user/compositor/jobs.odin) checks the operation against the bound context and revokes retired methods before reuse.

| Method | Request | Result |
|---|---|---|
| SHELL_START (27) | Version byte and one value-reply SHELL_LIFETIME (28) endpoint to the supervised shell | A foreground controller. The terminal watches the offered endpoint only for closure. |
| FOREGROUND | Begin (0) starts an inactive job. Line (2) completes one pending pair. | READ, then LINE_EDIT. Both must be issued before the first read. |
| FOREGROUND | Workspace (4) or Editor (5) from a reading shell | Suspend the caller and issue a distinct inactive child controller. Retire all read, edit and clear grants. |
| FOREGROUND | Resume (6) or Recover (1) from a suspended controller | Retire the younger contexts and their controllers. Return a fresh READ for the caller, followed by Line as above. Recover requires deliberate refocus. |
| FOREGROUND | Clear (3) from a reading shell | A TERMINAL_CLEAR endpoint. Leaves the reader and input generation unchanged. |
| FOREGROUND | Restart (7) from a reading shell | Retire the current activation and return fresh READ, followed by Line. |
| FOREGROUND | Track (8) followed by a nonzero little-endian 64-bit command ID | Return a value-reply DISARM grant. Only a reading shell may bind the ID. The binding survives editor handoff while text is paused. |
| FOREGROUND | Rotate (9) on the active reading editor controller | Retire the current pair and input generation, keeping the job and command ID. Return READ, followed by Line. |
| FOREGROUND | Draft (10) on the current editor controller | Grant DRAFT_EDIT to this editor. Revoke it and copies on retirement. |
| FOREGROUND | Draft_Admin (11) on the youngest controller | Grant DRAFT_ADMIN to its shell. The active job determines which operations are allowed. |
| FOREGROUND | Restore (12) from the original reading shell | Start an editor for the retained draft. A normal Editor request cannot replace a pending draft. |
| DISARM (56) | Empty, no offers | Forget the ID and revoke this grant and its copies. |
| INPUT_TARGET (30) | Terminal to input service. Version 2 and action bytes. Pause (0) drops queued work. Start (1) or Recover (2) changes the selected reader’s driver generation. Refresh (3) renews the current editor’s generation and drops text and repeats while preserving recognized cancellation and desktop actions. A background reader waits for its next focus interval. | Zero on success. Only the compositor can grant focus. Recovery also requires deliberate refocus. |
| [SESSION_INPUT (31)](../../shared/protocol/keyboard.odin) | One version byte and three value endpoints for the original route in read, status, target order. Version 2 comes from a newly started input service. Only the status diagnostic accepts version 1 from a separate issuer. | Ready while disconnected. BUSY while bound. Close partial offers on failure. Version 1 returns zero after sync. Version 2 returns the reader state (1 reading, 0 paused) before the provider publishes initial status. No input until fresh status and deliberate focus. |

The [draft packet](../../shared/protocol/draft.odin) uses a 10-byte header and up to 502 bytes of data. In order, encode version 2, action, three little-endian 16-bit fields for offset, count and caret, an earlier-uncertainty flag in Read replies and a reserved zero byte. No handles travel with these calls. The [session](../../user/compositor/drafts.odin) bounds all edits and reads to 4096 bytes. It revokes admin endpoints across job changes.

| Method | Contract |
|---|---|
| DRAFT_EDIT | Seed sends contiguous chunks with the total size and caret. Change replaces count bytes at offset and sets the caret. Read returns a chunk with total size and caret. Accept_Proof activates the one offered receipt after collecting a writer. It takes no payload or parameters. Clear releases all state. Resolved retires the latest receipt and any unused offer. |
| DRAFT_ADMIN | During editing, Proof offers opaque [save evidence](storage.md#editor-save-recovery). An unused offer expires on replacement or job retirement. Back in the parent, Query checks availability and returns only accepted evidence. Drop requires the owner or a main shell discarding an orphan. |
| DRAFT_PENDING | Init samples this level without calling the session. Set it before handing out an editor controller. Keep it set until retirement with no retained draft or explicit discard. |

The [Save As endpoint](../../shared/protocol/save_as.odin) is separate from the terminal. The launching shell grants `save-as` to the editor for one job. Method `0x53617665` requires a handle reply. The exact two-byte picker packet is version 2 and one of the following actions.

| Action | Offers and result |
|---|---|
| Choose (0) or Choose_First (3) | Select the second or first document slot respectively. Offer one value-reply editor lifetime endpoint with method `0x53617666`. The shell takes input and asks the user for a new name. Return one pending document grant, CANCELLED on Esc or a negative error. |
| Reader (1), then Line (2) | No offers. After a graphical handoff, return the new READ and LINE_EDIT grants once each, including after a refused destination. |

The [client](../../shared/native/save_as.odin) checks whether the old reader closed before requesting replacements. An error before handoff leaves the original pair live. The [shell](../../user/shell/save_as.odin) waits for the editor or incoming requests, includes command completion in its input wait and uses the offered lifetime to guard storage requests. It revokes the picker method when the command finishes. No application-supplied path is accepted.

[Shell helpers](../../shared/native/foreground.odin) handle binding and pair acquisition. `rt.clear_foreground(controller)` obtains the optional grant, calls `rt.terminal_clear(grant)` and closes the grant. WRITE and LINE_EDIT alone cannot clear the grid.

A newly activated client should first attempt a read with `rt.try_read` or `rt.read_byte`. The first valid READ signals that the reader is ready. Waiting for data before that first request would leave the stream paused. On WOULD_BLOCK use the usual wait and retry loop. The [document editor](../../user/files/editor.odin) uses a nonblocking first READ, retains any immediate byte and paints the viewport with LINE_EDIT before waiting for more input. Ctrl+Q, Ctrl+R and Ctrl+S are [active-reader bytes](../../shared/protocol/line.odin) 17, 18 and 19. Ctrl+K and Ctrl+Shift+S both send 11 for Save As. Esc sends 27. A revoked reader returns CLOSED. Only the controller can acquire a replacement.

[LINE_EDIT](../../shared/terminal/text.odin) replaces only the suffix the session recorded from preceding edits. The client supplies no start position. The session stages the new line and caret together, follows soft wraps and rejects malformed or oversized edits without changing the display. A successful nonempty WRITE commits the suffix and resets the editing boundary. [Version 6 snapshots](../manual/12-terminal-and-input.md#125-snapshots) carry the caret separately from the end of output. The [28-byte header](../../shared/terminal/snapshot.odin) includes the scroll position and binds each packet to a transfer ID and session content revision. A caret move advances the revision even when all text remains unchanged. Only a view with the snapshot grant needs to understand this private protocol. This snapshot format leaves application grants and messages unchanged.

The [session](../../shared/terminal/session.odin) processes one request at a time. A runtime write of a complete string can span several requests. Each request commits independently. Callers supplying their own chunks must retain any incomplete scalar until the next chunk. A writer cannot leave a pending UTF-8 prefix for another writer. A later write may extend a grapheme on the [open row or paragraph](../../shared/terminal/text.odin). Erase follows soft wraps and stops at a hard line break. Edits are scoped to the current input line. Multiple writers still need coordination across requests.

## Fallible console I/O

The [native I/O wrappers](../../shared/native/io.odin) return `(byte_count, status)`. Status zero means success. Errors are negative. Callers decide how to recover. Keep buffers outside the IPC message page, which each call overwrites.

| Operation | Behavior |
|---|---|
| `rt.try_read(input, dst)` | One request for up to 256 bytes. Returns WOULD_BLOCK when empty. |
| `rt.read(input, dst)` | Wait for data, then return what is available. `rt.read_byte(input)` returns one byte and status. |
| `rt.try_write(output, text)` | One request for up to 256 bytes. Returns the accepted prefix length or WOULD_BLOCK with zero progress. |
| `rt.write_all(output, text)` | Wait on backpressure and retry only the remaining suffix. A later failure returns the acknowledged count and the error. |
| `rt.write(text)` | Resolve `os.output` and use `write_all`. Empty writes return `(0, 0)`. Nonempty writes without output return `(0, NOT_FOUND)`. A revoked output returns CLOSED with any previously accepted byte count. |

Zero-length buffers require no transfer. A successful write acknowledges queueing. Hardware transmission can still be pending. Each request uses synchronous IPC and requires a value reply so a capability cannot be confused with a byte count.

If the receiver is blocked in RECEIVE, delivery wakes it immediately. Otherwise the kernel queues the request. Both modes of RECEIVE accept the [oldest eligible call](../design/decisions.md#057--accept-the-oldest-eligible-call-first) to the receiving task, across methods and endpoint copies. Order starts at kernel admission. WAIT_ANY observes pending work without reserving a caller.

Reply copies the server's message back and wakes the caller without waiting for it to run. WAIT_ANY timeouts do not cancel or bound synchronous CALL. IPC has no priority donation. A hung service can stall its clients. Loss of a noncritical peer breaks its pending calls with CLOSED. Loss of an essential service halts the session.

The startup layout and kernel calls use `abi.VERSION`. The private [boot version](../../shared/abi/origin.odin) checks this number and the loader layout separately. Version 8 changed handle identity, CALL offers, WAIT_ANY inputs and the MAKE_WAIT return value. Version 9 changed the startup layout to preserve the complete launch vector. Version 10 enabled the full one-byte argument count. Version 11 made output opt-in and added checked acceptance to syscall 22. Version 12 added a mode to syscall 3 and a console setup exchange. Version 13 extended the boot record, handle tables, startup grants and device services. Version 14 added [optional display metadata](../../shared/abi/framebuffer.odin) to the boot record. Version 15 appends display geometry to Startup and extends ATTACH without changing the syscall numbers. Earlier clients are incompatible. Service method changes require rebuilding the user-space parties that use them. Rebuild the whole boot image after an incompatible change. The kernel checks the boot magic and version before reading the rest of the handoff. Version 16 adds MONOTONIC_NS and changes WAIT_ANY to return a private result with independent ready, closed and expiry information. Version 17 adds factory reservations. Version 18 adds DEADLOCK. Version 19 extends START and Startup for private memory at launch. Version 20 adds task access, inspection and termination, a fourth completion tag and the abandoned reply status. Version 21 adds SUBMIT, COLLECT, the request result and CANCELLED. Version 22 adds ACCEPT_LOCAL and POWER. The latter is restricted to init.
