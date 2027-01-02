# 8 · Native runtime and applications

The native runtime is a library linked into each program. A call to `rt.write` starts as an ordinary function call in the caller’s address space. The library finds the output grant, prepares a message and asks the kernel to deliver it. The service at the other end decides what to do with the bytes.

The packages an application builds in are available under MIT or Apache-2.0, so you can [license your own code however you like](../../LICENSING.md). The samples in this manual and the [`greet`](../../examples/greet/main.odin) example have the same terms. The programs in `user/` are MPL-2.0.

That division lets the same [echo program](../../user/echo/main.odin) write to a serial console, a graphical terminal or a test receiver. Its [startup grants](#81-anatomy-of-a-program) determine which services it can use.

Source: [`shared/native/`](../../shared/native/) (imported as `rt "os:native"`), [`shared/protocol/`](../../shared/protocol/), [`shared/storage/client.odin`](../../shared/storage/client.odin). Examples: [`user/echo`](../../user/echo/main.odin), [`user/files`](../../user/files/main.odin), [`user/console`](../../user/console/main.odin).

## 8.1 Anatomy of a program

```odin
package hello

import "os:protocol"
import rt "os:native"

@(export)
user_main :: proc "c" () -> ! {
	output := rt.handle(protocol.OUTPUT)
	if output < 0 { rt.exit(1) }
	if _, status := rt.write_all(output, "hello from "); status != 0 { rt.exit(1) }
	if _, status := rt.write_all(output, rt.program()); status != 0 { rt.exit(1) }
	rt.write_all(output, "\r\n")
	rt.exit(0)
}
```

- **Entry.** Export `user_main` with the C calling convention. It takes no arguments and must never return. End with `rt.exit(code)`. The code is a signed 64-bit word that the waiting parent receives exactly.
- **No hosted runtime.** The build supplies a nil default allocator, no hosted file handles and no environment. Use fixed arrays, stack values, the [optional Odin heap](../guides/local-applications.md#using-the-odin-heap), [private regions](07-system-call-reference.md#private-memory-extension) or a custom allocator. Initialize the context before calling ordinary Odin procedures from the C entry point.
- **Stack.** 64 KiB with a guard page. Put large buffers in package-level variables. For example, the terminal session keeps its text buffer in a global (`session_state`) rather than on the stack.
- **Image size.** Code plus data plus BSS must fit in the 2,019,328-byte image window, and every page, including zero-initialized ones, is allocated at launch.
- **Line endings.** Terminals treat `\n` as a line break. Programs in the tree write `\r\n` so the same output works on the serial console.

## 8.2 Building and running your program

You can [build and check a local package](../guides/local-applications.md) independently. For a bundled command, follow these steps.

1. Create `user/NAME/main.odin` (package `NAME`).
2. Append `NAME` to `PROGRAMS` in the [Makefile](../../Makefile).
3. Run `make run` (or `make run-display`) and type `NAME` at the prompt.

The generic rule compiles and links `build/NAME.elf`. The image builder stores it under a private key and adds the selector `NAME` to the application index. Init resolves the exact selector. The shell launches it with **only** its own output delegated as `os.output`. See the [lab guide](../guides/lab.md#bundled-commands) for a worked example.

### Installed commands

[Install an independent package](../guides/local-applications.md#install-and-check-a-build) on the persistent graphical system. Its registration survives a cold restart. [Run it by name](../guides/local-applications.md#run-an-installed-command) in either main terminal. The shell tries personal commands after its own commands and the boot index. Restricted workspace shells cannot launch them.

An installed v1 command gets its selector, arguments and **only one external grant**, `os.output`. A path in an argument grants no document access. The bundled reader action below and the [planned graphical editor](18-roadmap-and-limits.md#release-exercise) have different requirements.

Try `greet --wait` in one terminal. In the other, `ps` shows the running job. Closing the first terminal's view leaves the job alive. To end it, return to that terminal and press **Ctrl+C**, or use `stop ID` in the other one. An update or uninstall changes future launches. The [loader and init](../design/topics/e-programs/22-program-loading.md#installed-command-lifetime) keep the running build until that task exits.

**Compatibility.** [ADR 169](../design/decisions.md#169--keep-one-exact-native-abi-and-version-application-interfaces-separately) keeps one exact native ABI, currently 22. A private OS change should leave the installed command usable. NAPP v1 retains output only. The experimental [NAPP v2 example](../../examples/field/app.toml) requests window interface v1. Opening a selected document requires a separate declaration and grant. The encoding remains provisional. The planned [immediate-mode UI library](18-roadmap-and-limits.md#native-controls-for-notepad) sits above this interface and runs inside the application.

For the current command target, the [build recipe](../../tools/application.mk) fixes freestanding AMD64 System V, baseline x86-64 with SSE2, static code, no red zone, no CRT, TLS, automatic entry point or default allocator. The [linker script](../../arch/x86_64/user.ld) starts at 0x40000000 with separate executable, read-only and writable segments. Export a C-convention `user_main` taking no arguments and leaving through the [native exit call](../../shared/native/native.odin). Link the [system call stub](../../arch/x86_64/syscall.asm) and [copy routine](../../arch/x86_64/memcpy.asm). Use the versioned startup record and named grants below. Only x87 and SSE state are [preserved](05-tasks-scheduling-interrupts.md). Do not target AVX or host-specific extensions. The future [compiler](../design/decisions.md#167--use-a-custom-odin-compiler-for-applications-only) must preserve this published boundary independently of its internal runtime.

A package that declares another ABI is refused before approval. On launch, “Needs ABI” means the loader checked the whole registered package and confirmed the same selection at the end. Choose a matching build. A failed verification or a change of selection calls for checking the installation first. No implicit rollback or permission change occurs.

**Optional Odin heap.** The [allocator decision](../design/decisions.md#choosing-an-application-allocator) keeps this entry point. The template line `context = rt.app_context()` selects the supplied heap before the first ordinary call. The [helper](../../shared/native/heap.odin) acquires no growth backing at entry. `context = runtime.default_context()` retains the nil allocator. It can refuse an allocation and report success for a slice release without freeing its storage. Pass the original allocator to `delete(slice, owner)`. Check both the error and accepted count on batch operations.

### Installed window applications

The [Field walkthrough](../guides/local-applications.md#open-field-beside-two-terminals) uses the same official host compiler, startup record and linker layout. Build the application separately with `make local-app APP=examples/field`. It never enters the boot catalog. The desktop admits one instance with one main window while keeping both terminal command slots.

The provisional NAPP v2 header keeps the 296-byte layout. Use 1–32 visible ASCII bytes without spaces for the command so that the trusted prompt can show its entire name. Only these complete declarations are accepted.

| Manifest capabilities in order | Request | Selected object |
|---|---|---|
| `os.window.v1` | `0x00010002` | None |
| `os.window.v1`, `os.document.read` | `0x00010006` | Read |
| `os.window.v1`, `os.document.edit` | `0x0001000e` | Read or edit |

[Startup](../../examples/field/main.odin) checks one external grant, `os.window.v1`. The [runtime](../../shared/native/window.odin) checks the exact request and instance on connection. Neither the raw devices nor a directory, shell, terminal, other window or display is granted. On a replacement scene reconnect through that original link, discard stale events and grants, and submit a complete fresh image. The user must select the window again.

Use `rt.next_window` for the [current offer and ordered input](../../shared/protocol/window_events.odin). Process the caret click at its indicated key position. Respect focus loss and interruption. If a save or another blocking operation pauses dispatch, call `rt.resume_window_input` before using any remaining keys or click. This optional window v1 operation checks the last delivered batch on the same stream, including the close serial and the input owner’s current generation. A refusal or unsupported request ends the batch. A later focus on the same window cannot renew it. Never replay missing keys or retry an uncertain save. Paint every row into the [protected writer](11-graphics-and-display.md#116-memory-budget). Pass byte offset, stride and exclusive bound to `rt.submit_window`. A successful return releases this loan. Only the `presented` sequence confirms a switch. A later `settled` value can include a withdrawn image. Answer a pending close on the same instance, epoch and sequence. Exit the task after accepting it.

After the first event, a window v1 client with selected file access can call `rt.enable_previews`. On success, use `rt.inspect_file` for a new document serial. The [preview](../../shared/protocol/window_document.odin) reports the approved identity, mode and length. It contains the whole file only up to 256 bytes. Validate it against the current draft and pending close. Call `rt.decline_file` to keep the previous binding, or commit with `rt.selected_file`. Pass a Boolean pointer as the second argument of `rt.enable_previews` to learn whether pickup checks the selection. On the paired system the provider publishes a level for each selected method. It clears a stale level before acknowledging a move or replacement. After reserving the reply and copying the proposed handle, the scene accepts at a successful zero-time check of that exact level. No storage call delays the scene. A refusal leaves the current grant alone. A later change affects the new document, and its next save can report a conflict. An older preview service may require a metadata check only after it has released the original. Handle explicit revocation separately. Without this extension, approval can end the old grant before pickup.

On trusted selection, `rt.selected_file` returns the announced file and mode for this instance. Check its identity and revision before reading or replacing. Treat revocation, a changed file or scene loss as loss of authority. [Field](../../examples/field/selected.odin) shows the guarded save and error paths. A reader that can only preserve the registration may still save unrelated documents, while refusing launch and registry maintenance.

#### Choosing a document

The optional [selection v1 messages](../../shared/protocol/selection.odin) extend the [window stream](../../shared/protocol/window_events.odin). The caller needs checked previews and the matching declared access. A direct client can keep the F4 workflow. No package header or kernel interface changes. A toolkit is optional.

Call [`rt.choose_file`](../../shared/native/selection.odin) once for a user action, with `.Open` or `.Save_As`. Keep the entire returned identifier with that window. On window events, `rt.selection_result` returns `abi.WOULD_BLOCK` while waiting. Continue drawing and handling events. Use `rt.cancel_selection` to retire a request. Cancellation is distinct from a lookup error. Retire all identifiers when the window ends. Never use a saved ticket number against a different instance or scene.

For Open, match the announced serial, [inspect the preview](../../examples/notepad/file.odin) and call `rt.proposal_name` for the approved name. The name is for display. Only the checked method gives access. Pick up or decline the proposal. A separate Save As can run while a proposal waits. The paired provider accepts an absent leaf under `@projects`. Obtain its one-use method with `rt.destination`, submit the snapshot with revision zero and check the receipt. Adopt with `rt.destination` and the confirmed object only after success. A refused adoption can leave a saved copy on disk. Check it before retrying. A confirmed switch retires the previous writer. An uncertain publication never authorizes replay.

The optional [handoff helper](../../shared/selection/handoff.odin) keeps the pending action in application memory. [Notepad](../../examples/notepad/selection.odin) records the exact Open or Close serial, or uses zero for New. Treat Save and Discard as answers to the displayed question. Retain the original text, selection, undo and access until the alternative is valid. Cancel continuation on edits, loss of input or failure. Check current ownership and the actual offer again after a confirmed save, even when the draft looks unchanged. For New, release the previous binding with `rt.clear_document` before clearing local state. The helper cannot switch or authorize a document.

#### Keeping a window responsive while saving

[Field's progress variant](../../examples/field/progress.odin) copies a snapshot and calls `fs.start_selected_save` on a writable selected document. Keep the snapshot alive and immutable. While `save.tx.request` is positive, include it in `rt.wait_events` and call `fs.advance_selected_save` on readiness. Rebuild the wait list after each completion. Only `fs.selected_saved` confirms the submitted revision. Keep subsequent edits dirty. An uncertain commit can cause one check on the same live grant. Bound this check with `rt.wait_until` and preserve the draft if the grant or reply is lost.

Keep the unresolved outcome separate from notices that typing can clear. [Field](../../examples/field/main.odin) includes it in the discard question even if Close arrived before the check ended. Escape keeps the draft and warning. Wait for a fresh answer to the displayed question. Distinguish confirmed success, edits made after submission, a refused save and interrupted typing. A close request during a save alone says nothing about whether a key was cancelled.

Use `rt.start_window_frame` with the same arguments as `rt.submit_window`. A positive return is the frame ticket. Watch that ticket in place of the stream while the scene owns the writer. Call `rt.finish_window_frame` on readiness. While `window.frame` remains positive the loan is outstanding. Reacquire the writer before painting. Keep the latest draft on refusal and redraw on a fresh scene event. When the loan ends, watch the stream and use `rt.try_next_window` to take ordered input. The scene read is a synchronous call to a ready service. It shares a server with frame submission. Neither a returned buffer nor a save completion proves that a close question was displayed.

#### Ordered window input

The [optional window-v1 read](../../shared/protocol/window_events.odin) keeps the same grant and startup checks. Choose the reply form on the first successful read and repeat it until the stream closes. On a new scene start again. A previous scene can reject the initial extension request. [Field](../../examples/field/main.odin) can then use the original interface. An application that requires extended input must explain if it is unavailable.

```odin
detail: protocol.Window_Input
rc := rt.next_window(&window, &detail)
if rc != 0 { return rc }
e := &window.event
at := 0
for i in 0..=int(e.count) {
    for at < int(detail.count) && int(detail.points[at].after) == i {
        on_pointer(detail.points[at])
        at += 1
    }
    if i < int(e.count) { on_key(e.keys[i], detail.modifiers[i]) }
}
```

The fragment illustrates ordering. The application supplies both handlers. Process interruption, deactivation, changed documents and close requests first. A pointer cancellation ends the hold and discards the pointer batch. Preserve separately authorized keys. If dispatch pauses, recheck with `rt.resume_window_input` before using the suffix. With several event sources, wait on the stream alongside the other handles. Use `rt.try_next_window` on readiness and return to waiting on `WOULD_BLOCK`. It makes a synchronous call to the scene. Storage and writer submission can still block.

The packed little-endian reply is 497 bytes. The first 142 bytes are the usual event, with no legacy click. Input detail version 1 adds a cancellation flag, one modifier byte per key and up to ten points. Each point gives the number of preceding keys, a receipt time in guest nanoseconds, modifier bits and a displayed submission number. The scene combines only stationary drag samples with the same view, key position, modifiers and clipping. Reversals are retained. An unrepresentable sequence cancels the gesture.

- Shift and Control are bits 0 and 1. Navigation retains the original byte codes, with Page Up and Page Down at 128 and 129. Shift+Tab carries Tab and Shift. Ctrl+A, C, F, N, O, V, X, Y and Z carry lowercase letters with Control. Save, Save As and the existing desktop commands retain their codes. Ctrl+C still interrupts a terminal command.
- Only a focused content press starts a gesture. Down, Drag, Up and vertical Wheel use local pixels. Edge bits 1, 2, 4 and 8 mean left, right, above and below. A held pointer clips at the edge until release or cancellation. A focused wheel event has a signed delta. The client decides how to scroll and how two taps select a word.
- Match `point.view` or the batch's `key_view` against the retained layout. Zero means uncertain. A client with a single layout can call `protocol.matches_window_view`. Recheck the document and enabled action too. A release can end a gesture without authorizing an action. Never turn a pending or withdrawn submission into a new hit target. Layout-independent text and navigation can still proceed.
- For a discard prompt, retain its successful submission and the close serial. Require a fresh answer on that confirmed prompt. Check Control even when the letter matches. Recheck the delivered batch with `rt.resume_window_input` before discarding. The paired scene also checks the key view for this recheck on the original read during close. A batch containing automatic repeats cannot approve a new question. An older scene cannot supply the same evidence. Keep Escape available to stay.

Build the [selection example](../../examples/field/gestures.odin) with `make local-app APP=examples/field APP_DEFINES=-define:FIELD_INPUT=true PACKAGE=build/field-input.pkg`. It uses a private clipboard, moves the caret one line with the wheel and keeps the 256-byte pad limit. The standard build uses ordinary window events. The [guest check](../../tools/test_window_detail.py) exercises the optional build on the paired kit.


## 8.3 Startup data

The launcher's request ends up on the program's read-only [startup page](04-memory.md#46-the-startup-page). The runtime reads it without copying:

| Call | Returns |
|---|---|
| `rt.program()` | The exact selector the program was launched with, for example `"echo"`. Init itself sees `"init"`. |
| `rt.args(&storage)` | A slice of argument strings. `storage` is an `rt.Args` (`[255]string`) you provide. The strings point into the startup page and stay valid for the life of the program. |
| `rt.startup()` | A pointer to the raw `abi.Startup` record, including the grant names and, for the display owner, the display layout. |

Arguments are arbitrary byte strings: up to 255 of them, each 0–255 bytes, including empty strings and embedded NUL bytes. The selector, arguments and grant labels together must fit in 512 bytes. If the launch data is malformed, `rt.program` and `rt.args` exit with code 1. The same program can behave differently depending on its selector: `workspace` is the shell binary launched under another name.

## 8.4 Grants

The launcher chooses which external endpoints your program receives at startup. Use `rt.handle(name)` to look up a named grant. The [capabilities tutorial](../guides/capabilities.md#use-a-grant-in-odin) walks through a write and a complete document reader.

For a valid label, `NOT_FOUND` means the grant was absent and `CLOSED` means the original grant has left its slot. A positive handle can still refer to a revoked endpoint. Check the result of each operation and [release the slot](06-capabilities-and-ipc.md#611-startup-grants-and-names) when finished.

| Label | Granted by | Permits |
|---|---|---|
| `os.output` | The launcher, by delegation | WRITE text to a terminal or another sink |
| `os.document.read.v1` | Caller, for a declared read action | Read the selected document |
| `os.input` | Init, to the serial shell | READ bytes from the console |
| `os.launcher` | Init, to the shell | LAUNCH programs from the application index |
| `os.prepare.v1` | Init, to a persistent graphical main shell | Prepare an installed command using the current foreground ticket |
| `os.stage.v1` | Init, to a persistent main shell | Obtain a private staging session on the home volume |
| `os.install.v1` | Init, to a persistent main shell | Request an installation, inventory or cleanup grant |
| `os.uninstall.v1` | Init, to a persistent main shell | Request removal of a personal installation |
| `os.collections` | Init, to the shell when storage exists | RESOLVE a standard collection name to a root collection |
| `os.shell.start` | Init, to the supervised graphical shell | Exchange for a private [foreground controller](../code/abi.md#graphical-terminal-io) |
| `os.terminal.edit` | Diagnostic terminal only | TERMINAL_EDIT (erase the previous grapheme) |
| Private labels outside `os.` | The launching program | The endpoint it offered under a name such as `object`, `destination`, `keyboard`, `line`, `launch` or `project` |

Plain `rt.launch` passes no external endpoints. Every task still has its own receive capability (`abi.SELF`). The [diagnostic document reader](../../user/checknote/main.odin) checks the startup labels and refuses unexpected grants.

### Opening a selected document

**Installed commands.** An installed command receives output only. An [installed window application](#installed-window-applications) can receive one document that the user selects in a trusted panel. [Per-action capabilities](../design/decisions.md#189--compose-capabilities-per-application-action) are planned so an installed checker can read a selected file without opening a window. Passing its name as an argument gives no access.

**Boot applications.** To support `open note with NAME`, put `read-document-v1` in `user/NAME/actions` and rebuild the boot image. Use `rt.read_document()` to get the read-only grant. The action supplies no arguments. A normal `NAME note` still supplies text and no document. [The independent reader](../../user/checknote/main.odin) checks the revision, reads the contents and tests write denial in a diagnostic image. [The launch contract](../code/abi.md#opening-a-document) describes the caller side.

## 8.5 Runtime reference

### Process and IPC

| Procedure | Purpose |
|---|---|
| `rt.exit(code) -> !` | End the program. |
| `rt.invoke(number, a, b, c, d)` | Raw system call. |
| `rt.message()` | Pointer to your `abi.Message` at `abi.BUFFER`. Overwritten by every IPC. |
| `rt.handle_list()` | Pointer to the 32-entry handle list used for offers and waits. |
| `rt.request(handle, op, text, offer = 0) -> int` | One CALL with `text` as the payload and at most one offered endpoint. Accepts either reply contract. Returns the reply status or the new handle. |
| `rt.receive() / rt.receive_offers(poll = false)` | RECEIVE on yourself. With `poll`, returns `(nil, 0)` when nothing is pending. Exits on an unexpected error. |
| `rt.submit(endpoint, contract, guard = 0)` | Get a [waitable request](../code/abi.md#waitable-requests) and reuse the message page. |
| `rt.collect(request, cancel = false)` | Return the disposition and status. Check status before using a reply. |
| `rt.guarded_call(endpoint, contract, guard)` | Submit, wait and collect under an explicit revocable grant. |
| `rt.begin_command(launcher, name)` | Register preparation and return a launch ticket and operation ID. |
| `rt.reply(status, transfer = 0)` | REPLY. On ABANDONED closes any unsent transfer and continues. Other reply errors exit. `rt.try_reply` returns the error instead. |

### Capabilities and readiness

| Procedure | Purpose |
|---|---|
| `rt.start_foreground(start)` | Exchange the shell binding and lifetime endpoint for a controller |
| `rt.foreground_grant(control, kind)` | A shell requests a distinct child controller with `.Workspace` or `.Editor`. The terminal suspends the parent and retires its interactive grants. |
| `rt.foreground_pair(control, action = .Begin)` | Acquire read and line grants for a new job. Use `.Resume` on the suspended parent after return or failed launch, and `.Recover` after an unexpected exit. |
| `rt.clear_foreground(control)` | Request, use and close the active shell’s separate clear grant. |
| `rt.close(h)` | Release one local handle. Copies of an endpoint survive. |
| `rt.duplicate(h)` | Create a local descendant of a live endpoint with the same target, method and reply contract. |
| `rt.mint_endpoint(op, reply_cap = false)` | MINT_ENDPOINT on yourself |
| `rt.accept_endpoint(op = 0, expected = 0)` | ACCEPT_ENDPOINT, optionally typed |
| `rt.accept_local(expected)` | [Check an offer to this service](06-capabilities-and-ipc.md#66-passing-capabilities) and return its method and status without allocating a handle. |
| `rt.revoke(op)`, `rt.revoke_descendants(h)` | Method-wide or per-branch revocation |
| `rt.wait_any(handles, timeout_ms = FOREVER, released = nil)` | Returns a ready mask or CLOSED for any revoked endpoint. `released` lists release watches. |
| `rt.ready(events, h)` | Tests a slot in the mask from `rt.wait_any` |
| `rt.monotonic_ns()` | Current time on the kernel deadline clock |
| `rt.wait_events(handles, timeout_ms = FOREVER, released = nil)` | Copied observations and a separate status |
| `rt.wait_until(handles, due_ns, released = nil)` | Same result with a fixed absolute deadline across retries |
| `rt.is_closed(&events, h)`, `rt.is_ready(&events, h)`, `events.expired` | Check the full handles and expiry independently after status 0 |
| `rt.set_ready(op, level)` | Publish readiness for one of your methods |
| `rt.grant_endpoint`, `rt.grant_copy` | GRANT and GRANT_COPY into a building child (init only in practice) |

### Launch and wait

| Procedure | Purpose |
|---|---|
| `rt.launch(name, args…)` | Launch through `os.launcher` with no grants. |
| `rt.launch_with_output(output, name, args…)` | Launch and delegate `output` as the child's `os.output`. |
| `rt.launch_on(launcher, grants, name, args…)` | Call a LAUNCH endpoint with up to eight named grants. |
| `rt.launch_command(launcher, grants, name, args…)` | Launch with one [scoped output grant](../code/abi.md#choosing-output). A negative `command.child` reports a launch error. |
| `rt.read_document_command(launcher, output, doc, app)` | Launch a declared reader with command output and an already selected read-only document. Pair success with `rt.wait_command`. |
| `rt.read_document()` | Look up `os.document.read.v1` in the reader. Returns a handle or a negative lookup error. |
| `rt.wait_command(command)` | Collect once and withdraw the command’s output copies, including those held by helpers. Returns a completion and status. Unlike raw `rt.wait`, this helper closes the child handle even if the wait fails. |
| `rt.wait(h) -> (abi.Completion, int)` | WAIT and copy the completion record. DEADLOCK retains the handle. Check the status before the record. |
| `rt.capture_output(child, dst) -> (n, completion, status)` | [Service writes and collect the child](../code/abi.md#choosing-output) on a dedicated receiver. On NO_SPACE, keep the prefix and inspect the completion. |

A parent hosting a child's output must answer writes while the child runs. Use the capture helper when the only inbound work is that stream. If the parent handles other clients, watch SELF together with the child and dispatch requests explicitly. When a nested call returns [DEADLOCK](../code/abi.md#circular-waits), finish the original request before making another attempt.

### Text I/O

| Procedure | Purpose |
|---|---|
| `rt.try_write(output, text) -> (n, status)` | One WRITE of up to 256 bytes. Returns the accepted prefix length or WOULD_BLOCK. |
| `rt.write_all(output, text) -> (n, status)` | Write everything, waiting on backpressure and retrying only the unacknowledged suffix. On a later error it returns the count already accepted. |
| `rt.write(text)` | `write_all` to `os.output`. |
| `rt.try_read(input, dst) -> (n, status)` | One READ of up to 256 bytes, or WOULD_BLOCK. |
| `rt.fresh_input(input)` | Clear queued input at an explicit boundary. Ordinary Save keeps queued text. The grid requires the active editor and renews its input generation. The serial console clears its byte queue. |
| `rt.read(input, dst)` | Wait for at least one byte, return what is available. |
| `rt.read_byte(input) -> (byte, status)` | Read one byte. |

### Terminal operations

| Procedure | Purpose |
|---|---|
| `rt.edit_line(editor, buf, &size, &cursor, key)` | Apply one editing key (printable ASCII, Home 1, End 5, Left 2, Right 6, Backspace 8/127, Delete 4) to a local line buffer and send the whole line and caret with LINE_EDIT. |
| `rt.replace_line(editor, text, cursor)` | Submit an entire line with its caret. The [shell](13-shell-and-commands.md#132-typing-a-command) uses this for Tab, Up and Down. Ordinary `edit_line` leaves those keys inert. |
| `rt.choose_document(picker, &input, &line)` | Request [Save As](../design/decisions.md#071--let-the-shell-authorize-save-as) with an explicit `save-as` grant. Keep the returned reader and line handles even on cancellation. Activate with READ before drawing. On success publish through the returned creation grant at revision zero. It becomes a document grant on success. Keep it if the editor stays open. |
| `rt.terminal_edit(editor, .Erase_Previous)` | Diagnostic grapheme erase. |
| `rt.terminal_layout(info)` | Query whether a session is grid or flow (TERMINAL_INFO). |

### Storage client (`fs "os:storage"`)

| Procedure | Purpose |
|---|---|
| `fs.open(parent, action, key = "", write = false, guard = 0)` | Open a child session (document, directory, cursor, manager, metadata) on a collection. Returns a handle. |
| `fs.list(parent, prefix = "", suffix = "", directories = false, guard = 0)` | Open a [paged directory cursor](../code/storage.md#protocol) with optional literal filters. Close it after use. |
| `fs.next_entry(&entries, guard = 0)` | Start with `entries := fs.Listing{cursor=cursor}`. Returns name, directory flag and status. NOT_FOUND marks the end. |
| `fs.stat(h)` | Returns the header and status. To get the name too, use `fs.rpc(h, {action=.Stat})`. |
| `fs.rpc(h, header, data = "", handle = false, guard = 0)` | One raw storage request. Checks the endpoint's contract first. Returned bytes borrow the IPC page until the next call. |
| `fs.replace(doc, revision, data, token = 0, guard = 0)` | Begin, write in 456-byte chunks and commit a complete replacement. |
| `fs.start_replace(doc, revision, data, token = 0)` | Start the same transaction with a waitable request. Keep the document open and the bytes immutable until completion. |
| `fs.advance_replace(&tx)` | After readiness, collect one reply and submit the next part. Wait on the new `tx.request` while positive. At zero read `tx.status` and, on success, `tx.info`. |
| `fs.reopen(parent, volume, id, write = false)` | Reopen a durable document by identity under a granted parent. |
| `fs.capabilities(parent, guard = 0)` | Transport, volume ID, free and total blocks, feature bits. |
| `fs.valid_name(name)`, `fs.error_text(rc)` | Name rules and human-readable errors. |

## 8.6 Writing and reading text

`rt.write_all` hides most of the output protocol:

- **Short writes.** A sink may accept only a prefix (the console queues at most 512 bytes). `write_all` waits for WRITE readiness and resends only the rest.
- **Packet boundaries.** Each request carries at most 256 bytes. `protocol.write_size` moves the split back to the start of a UTF-8 scalar, so a terminal session, which validates UTF-8 per request, never sees a torn character. If you call `try_write` with your own chunks, keep any incomplete scalar for the next chunk.
- **Value replies only.** Writes require a value-contract endpoint, so a byte count can never be confused with a capability.
- **Errors keep progress.** On an error the returned count tells you how much was accepted, so a recoverable program can avoid repeating text.

Reading is the mirror image: `rt.read` sends one READ with your buffer's capacity (encoded as capacity − 1 in one byte), and waits for READ readiness on WOULD_BLOCK. It returns whatever arrived, never waiting for the whole buffer.

Escape sequences are just text. A terminal session stores them as inert characters. Programs that need editing operations receive separate typed grants (see [Terminal](12-terminal-and-input.md#124-the-terminal-protocol)).

## 8.7 Launching children

```odin
output := rt.handle(protocol.OUTPUT)
child := rt.launch_with_output(output, "echo", "hello", "world")
if child < 0 {
	// abi.NOT_FOUND: no such selector. abi.INVALID: malformed request. Other: resources.
} else {
	result, status := rt.wait(child)
	if status != 0 {
		// The wait failed. No record.
	} else if result.kind == .Exited {
		code := result.exit_code
	} else if result.kind == .Terminated {
		// Authorized stop. Check stored state before retrying.
	} else if result.kind == .Faulted {
		fault := result.fault // vector, error_code, instruction_pointer, address (page faults)
	}
}
```

- A launch returns a **one-use wait handle** for the new child. Closing it abandons the result. The child keeps running.
- Normal applications use the same input and output calls. The graphical shell uses [managed launch](../code/abi.md#managed-commands) to track cancellation. A stop can interrupt an application at any point. Keep edits private until explicit save and check revisions before repeating an interrupted update.
- Pass up to eight `{label, handle}` pairs with `rt.launch_on(launcher, grants, name, args…)`. Labels must be unique. Private labels cannot start with `os.`. Use the [reserved tags](09-init-and-supervision.md#95-the-launch-protocol) for output and the declared read action.
- The child receives **copies**. You keep your originals. To withdraw access from one child while others keep working, [retain a separate branch](06-capabilities-and-ipc.md#67-ancestry-and-revocation) for that child. Calling `rt.revoke_descendants` on a shared ancestor revokes all of its descendants.
- You can pass your own authority under a new name. The shell passes its input as `keyboard`, its launcher as `launch` and its line editor as `line` to commands that need them.
- The selector, arguments and grant labels share one 512-byte message. Large argument vectors leave no room for grants.

## 8.8 Waiting for several things

```odin
input := rt.handle(protocol.INPUT)
for {
	events := rt.wait_any([]int{input, child}, 1000)
	if events < 0 { rt.exit(1) }
	if events == 0 { continue } // one second passed
	if rt.ready(events, child) {
		result, rc := rt.wait(child)
		// The wait handle is now consumed. Remove it from later waits.
		break
	}
	if rt.ready(events, input) {
		buf: [64]u8
		n, status := rt.try_read(input, buf[:])
		// Retry later on WOULD_BLOCK. Someone else may have taken the data.
	}
}
```

## 8.9 Writing a service

A service is a program that RECEIVEs calls on itself. A typical loop, as in the [console](../../user/console/main.odin) and the [keyboard driver](../../user/keyboard/main.odin):

```odin
for {
	rt.set_ready(protocol.READ, have_data)          // publish levels first
	events := rt.wait_any([]int{abi.SELF, irq})
	if events < 0 { rt.exit(1) }
	// ... handle device events ...
	if !rt.ready(events, abi.SELF) { continue }
	m, offers := rt.receive_offers(poll = true)   // a queued call may have been revoked
	if m == nil { continue }
	request := m^                                 // copy before any nested call
	status := handle(&request, offers)            // validate everything first
	m^ = request                                  // reply payload, never another client's bytes
	rt.reply(status)
}
```

Rules that keep services safe and responsive:

1. **Never block for one client.** Return WOULD_BLOCK and publish readiness. A synchronous server that waits on a client stalls every other client.
2. **Validate the whole request before changing state.** Check `op`, `length`, offers and every field. Stage changes and commit them together.
3. **Reply exactly once.** A handle-contract reply must transfer a handle on success.
4. **Copy the message before nested calls.** Any CALL you make overwrites your buffer page.
5. **Do not leak data.** The kernel copies the whole message record. Clear or rebuild the payload before replying.
6. **Accept offers by type.** `rt.accept_endpoint(op, abi.REPLY_VALUE)` checks the offered method and contract.
7. **Bind rights on the server.** A server sees only the method, not which client copy was used. To give different clients different rights, mint a fresh method per session and keep the object and rights in your own table ([ADR 018](../design/decisions.md#018--bind-an-object-and-its-rights-to-each-test-session)). The filesystem works this way.
8. **Reclaim with release watches.** Keep the original of each session endpoint and watch it. When it becomes ready, every client copy is gone.

### Connecting a launched service: the registration pattern

A launch returns only a wait handle, which cannot be used to call the child. To get an endpoint to a service you launched, give the child a way to hand one back. This is a simplified version of the pattern used by the [compositor experiment](../../user/compositor/experiment.odin):

```odin
// Parent
ready := rt.mint_endpoint(REGISTER)
wait := rt.launch_on(rt.handle(protocol.LAUNCHER), []rt.Grant{{"ready", ready}}, "myservice")
m, offers := rt.receive_offers()                        // the child's registration call
route := rt.accept_endpoint(CONTROL, abi.REPLY_VALUE)  // typed acceptance
rt.reply(0)
rt.revoke(REGISTER)                                     // no second registration
rt.close(ready)

// Child
control := rt.mint_endpoint(CONTROL)
rt.request(rt.handle("ready"), REGISTER, "", control)  // offer it to the parent
rt.close(control)                                      // the parent holds a copy
```

Before the blocking RECEIVE, the real code waits on both `abi.SELF` and the child's wait handle, so a child that dies before registering cannot hang the parent. Revoking `REGISTER` afterwards closes the registration channel for good.

## 8.10 Using storage

A bundled command given a writable document as `object` can read and replace that document without access to its parent. A [declared reader](#opening-a-selected-document) receives read-only access. An installed command gets no document grant.

```odin
doc := rt.handle("object")
h, rc := fs.stat(doc)
if rc != 0 { rt.exit(rc) }
_, bytes, status := fs.rpc(doc, {action = .Read, offset = 0, revision = h.revision})
if status != 0 { rt.exit(status) }
// Copy any bytes you need before the next call reuses the IPC page.
saved, result := fs.replace(doc, h.revision, "new contents")
switch result {
case 0:            // saved.revision is the new revision; saved.durable says whether it survives power loss
case fs.CONFLICT:  // someone saved first: reload and merge
case fs.UNCERTAIN: // reply lost after commit started: reopen by identity and check before retrying
}
```

See [Storage](14-storage.md) for sessions, revisions, tokens and recovery.

## 8.11 Testing and debugging your program

- **Pure logic** written as contextless procedures can be tested on the host with `odin test` and the same `-collection:os=shared`. Many packages do this, for example [`shared/terminal`](../../shared/terminal/) and [`user/compositor`](../../user/compositor/).
- **Whole-system behaviour** is tested by booting an image in QEMU and comparing the serial transcript, as in [`tools/test.py`](../../tools/test.py). The helper `make_image` builds an image with any program set, so a test can replace a role or add a probe.
- **Faults** produce a completion with the vector, RIP and, for page faults, the address. The shell prints `Command faulted. Check for changes.` Map the RIP with `addr2line -f -e build/NAME.elf`.

## 8.12 What the platform does for you, and what it does not yet

| The runtime and services already | Applications still have to |
|---|---|
| Parse the launch vector into string views without copying | Choose storage and preserve allocator ownership through last use |
| Resolve grants by name and protect names against slot reuse | Copy IPC results before the next call |
| Split output at UTF-8 boundaries and retry partial writes | Check every handle and report missing grants |
| Require value replies for byte counts | Reacquire grants after a service restart (old ones return CLOSED) |
| Report child exit codes and faults separately from wait errors | Resolve an uncertain save before retrying |
| Keep the draft safe when a view or compositor restarts | Request only output for the first personal command format |

The shell passes an explicitly selected document through the [declared read action](../code/abi.md#opening-a-document). The [package checker](../../user/appcheck/main.odin) uses that action to validate an imported build without access to its parent directory. An [installed command](../design/decisions.md#installed-command-execution) gets no document grant.

### Resource requests and adaptation

The [planned resource interface](../design/decisions.md#179--negotiate-complete-resource-configurations-for-each-job) lets ordinary programs run without a budget declaration. A program with specific needs can offer one complete configuration or several in preference order. A compiler could accept any worker count from one to sixteen. A game with two texture sets could offer high and standard detail, both requiring the same audio service. A target frame rate remains a preference unless the system explicitly guarantees it.

A preview reserves nothing. At activation, check the confirmed mode, allocation and guarantees. If neither texture set fits, the game can explain the limiting resource and keep the current level playable while safe. The game must respect the player's choices when adapting. This interface is unimplemented.
