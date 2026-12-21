# Zosimos design decisions

Zosimos is an experimental, capability-based microkernel for terminal and desktop use. These records explain the rules each subsystem follows, why they matter and where the prototype differs from the intended system.

Start with the [decision index](../manual/17-design-decisions.md) for a summary by subsystem and implementation status. [Design by topic](topics/README.md) groups these records by operating system area and shows which areas are still missing. The [release scope](#031--freeze-the-v010-mvp) defines the graphical terminal system. The [hardware profiles](hardware-profiles.md) distinguish the QEMU test configuration from the requirements for physical machines.

## Project policy

**Design for the intended operating system from the outset. Limit implementation scope according to the current milestone while keeping the architecture consistent with the long-term design.**

For accepted design decisions, record the rule, its rationale, what the [current release](#031--freeze-the-v010-mvp) needs and what remains. Distinguish prototype limits from long-term commitments.

- Use **Zosimos** and the `zosimos>` prompt. Odin names the implementation language. Keep permanent identifiers, package extensions and disk formats independent of branding.
- Use **☿** (Mercury) wherever a symbol represents Zosimos. Avoid a single-letter monogram so the project has a distinct mark even without its name. The boot console and graphical terminal [draw the same symbol](../../shared/terminal/display.odin) independently of the ASCII text grid.
- Never simplify away an isolation check. Add kernel mechanisms only where correctness or protection requires privilege.
- [Keep init minimal and responsive](#037--keep-init-minimal-and-responsive). Assign subsystem policy to its services and supervisors. A service that stops replying must leave init free to handle unrelated launches, exits and recovery.
- Keep dependencies small. Use conventions that earn their place through compiler support, interoperability or a concrete use case. Define native resources through operations and explicit grants. A file interface or a networked display model is never a prerequisite for an unrelated service.
- Keep any future Linux, POSIX and Windows support in optional, isolated environments. Native boot, applications, storage and desktop design stay independent of foreign semantics. The compatibility mechanism is undecided.
- **No backward compatibility commitment during experimentation.** Major refactors and breaking changes are expected. Version internal contracts, reject incompatible participants and rebuild them together. The first public release is [v0.1.0](https://github.com/blankglyph/Zosimos/releases/tag/v0.1.0). The prototype banner and internal ABI version are independent of the release tag.

### Design priorities

**End-user experience is the primary objective.** Can people complete the task, stay in control and recover their work? Consider accessibility, responsiveness and predictability in ordinary use and during failures.

- **Preserve required guarantees.** Derive correctness, isolation, security and data integrity requirements from the intended behavior, contracts and supported failure cases. Reject options that violate them. Avoid adding guarantees for hypothetical needs.
- **Design for performance early.** Look for avoidable work, blocking and resource costs on common paths, under load and at idle. When performance could change the choice, use representative measurements where feasible. Distinguish predictions from observations. For example, the [Q35 contention test](../../tools/test_contention.py) measures focus changes and timer activity under load.
- **Require evidence for each optimization.** Profile a representative task to locate the bottleneck. Implement an optimization only when repeatable comparisons against a sound baseline show a meaningful end-to-end benefit with the required guarantees intact. Keep experiments separate until the evidence supports the change. Apply the [hardware acceleration criteria](hardware-profiles.md#evidence-for-each-optimization) when choosing where to run work.
- **Consider who bears the cost.** A simpler implementation can shift work to users, administrators, application developers, maintainers or driver authors. For example, consider who must diagnose and recover a failed update.
- **Consider maintenance costs.** Weigh how a design affects debugging, testing future changes and recovering from failures over its lifetime.

Discuss only differences that matter to the choice. Weigh performance, maintainability, portability and compatibility in context, without fixed scores or rankings. Prefer the simpler design when outcomes and lasting costs are otherwise comparable.

### Application developer experience

When a choice affects applications, compare what an independent developer must write, understand, test and debug for the same task.

- Can a developer build, run, test, debug and update the application without changing OS source or rebuilding the boot image?
- What must application code know about IPC, buffer lifetimes, grant delivery and service restarts? Look for repeated work that a shared library, runtime or service could handle while preserving explicit authority and isolation.
- Can the application stay responsive, explain denied access and preserve user work when a service stalls or disappears? Keep consequential choices such as resolving a save conflict visible to the application.

For concrete examples, see how to [build a local application](../guides/local-applications.md) and [open a document with a scoped grant](../code/abi.md#opening-a-document).

## 001 · Own the kernel and boot path

Build our own kernel, UEFI loader, runtime and native applications. The [loader](../guides/boot-and-memory.md) reads the kernel and read-only boot bundle, validates the initial images, obtains the final firmware memory map and exits boot services. Pass a versioned handoff to the kernel so ownership of every boot allocation remains explicit.

Use Odin's Win64 freestanding target for firmware and its System V freestanding target for the kernel and applications. Use contextless procedures or explicit C calling conventions. Keep bounds checks enabled, disable the red zone, thread-local runtime support and reflection, and use a nil default allocator. Fixed arrays, explicit frames and unformatted output avoid a hosted heap or console. Odin runtime traps flow through the installed exception handlers once the kernel is running. An early explicit failure uses a serial diagnostic. Keep privileged instructions and ABI bridges in standalone NASM files.

## 002 · One reproducible machine shape

**Diagnostic machines.** The [default build](../../Makefile) uses an x86-64 QEMU PC, NX, one CPU, 256 MiB RAM, OVMF, a read-only virtio boot volume and a serial terminal. The PC uses the PIT. Q35 can run with PIT and HPET disabled and a local APIC timer calibrated against the ACPI PM timer. Serial boots route COM1 through the PIC. The [Q35 grid](../manual/12-terminal-and-input.md#122-wiring-on-the-normal-graphical-boot) boots without a UART. Use [ADR 024](#024--qualify-hardware-by-profile) for target requirements.

The kernel starts at 64 MiB, clear of firmware allocations in the tested VM. Its shared supervisor-only identity mapping keeps early pointers valid and leaves page zero unmapped. The [allocator](../../kernel/memory.odin) uses conventional memory between 1 and 256 MiB and keeps loader allocations reserved. Only init receives user access to the boot archive.

## 003 · Separate mechanism from policy

| Kernel responsibility | Reason for keeping it privileged | User-space choice |
|---|---|---|
| Page tables and free frames | Prevent a task from mapping someone else's memory. | Init chooses images, layout and grants. |
| Saved execution state and scheduling | A program must be interruptible even in an infinite loop. | The shell chooses which foreground child to wait for. |
| [Absolute event waits](#045--wait-for-events-until-an-absolute-deadline) | Check readiness and time as the scheduler parks or wakes a task. | Callers choose deadlines. The input service controls repeat timing and cancellation. |
| Endpoint checks and message copies | A caller must be unable to impersonate a peer or forge a handle. | Services define message meanings and responses. |
| Interrupts, exceptions and device grants | Enforce port access, register mappings and interrupt ownership. | The console drives COM1. Block services operate their assigned devices. |
| Task lifetime and exit status | Invalidate object references and reclaim private memory even after a fault. | Init starts services and the shell presents command errors. |
| Diagnostic serial writer | Report boot and fatal errors even if the console cannot run. | All ordinary terminal traffic goes through the service. |

Init is the [persistent root task and process launcher](#037--keep-init-minimal-and-responsive). The UEFI loader parses the initial ELF. Init parses later boot programs from the read-only bundle. A [private worker](#installed-command-execution) parses installed programs. The kernel sees only validated page descriptions or fixed-size page copies. A small amount of memory and launch policy is fixed in the kernel, including the number of task slots, stack size and response to a critical exit.

## 004 · Allocate at launch and take turns

The [prototype](../../kernel/task.odin) has 32 task records, each with one thread, a private address space and 32 handle slots. Allocate zeroed 4 KiB frames eagerly from a free stack. Map image pages read-only, executable and readable, or writable and readable. Enforce write protection and NX, including on aliases. The 2 MiB user window includes a guarded 64 KiB stack, a private exchange page and a read-only startup page. If construction fails, return an error and abort the unfinished task. [ADR 039](#039--allocate-private-memory-separately-at-launch) adds a separate, bounded private region for authorized launches while retaining the current executable image limit. The [kernel](../../kernel/memory.odin) implements this extension for up to 1,024 private pages.

Preempt user code in equal-priority round robin so a busy program cannot monopolize the CPU. Q35 starts with 375 µs per task and PC uses 10 ms. [ADR 053](#053--bound-direct-handoffs-during-synchronous-calls) selects shorter turns by hardware profile and a limited exception to ordinary dispatch for synchronous calls. Preserve unused CPU time across [early deadline interrupts](#046--arm-the-timer-for-the-earliest-required-wakeup). Limit [deadline-driven early rotation](#047--allow-one-early-rotation-per-quantum) to once per running task’s quantum. [Preserve the balance and the used flag across blocking](#048--preserve-the-cpu-allowance-across-blocking). Count [user execution and direct system call work](#049--charge-system-calls-to-the-calling-task) toward that quantum. Scheduling is best effort. Save x87 and SSE state eagerly. Kernel handlers share a ring 0 stack on one CPU with ordinary interrupts masked. Idle halts until an interrupt. The [Q35 timer](../../kernel/clock.odin) stops during indefinite idle. Multicore execution requires safe stacks, synchronization and translation invalidation before concurrent kernel entry.

**Windowing desktop.** Require one active Q35 guest CPU under contention for v0.2.0. This exposes delays when interactive and background work compete for the same CPU. Check that both make progress. Design shared interfaces for concurrent execution and identify which operations currently depend on serialized kernel entry. A single CPU cannot expose cross-core races. Prototype on two active CPUs before settling a contract if its ordering is uncertain, or if independent CPU work prevents adequate response and progress. Full multicore qualification remains separate.

**Progress under load.** Judge interactive response and useful background work together on the same workload. Check typing, cursor motion, focus changes and cancellation separately. Bound long pauses as well as typical delays. A fast cursor can conceal delayed edits and a worker can catch up after a long stall. Record completed work and the longest gap for each independent job. Count rejected and suppressed actions. Use scheduling, processing, reply and presentation timings to locate delays. Set performance limits from representative [KVM trials](#091--qualify-graphical-performance-on-kvm) before scoring the release.

A stalled provider must leave unrelated work and recovery controls usable. Dismissing a wait preserves the [distinction between rejection and uncertain completion](#052--combine-synchronous-calls-with-waitable-operations). Preserve the draft and reconcile an uncertain save before retry. When output itself stalls, revoke input independently and require fresh confirmation before activation. The [Q35 diagnostics](../manual/16-testing.md#165-display-and-graphical-scenarios) cover keyboard scheduling, worker progress and a synthetic stalled request. Mixed pointer activity, durable recovery under load and visible timing qualification remain separate.

## 005 · Give applications narrow handles

Use task-local handles for both forms of [IPC](#052--combine-synchronous-calls-with-waitable-operations). Use synchronous CALL, RECEIVE and REPLY where the caller can safely wait for its peer. In ABI 22 the kernel copies bounded messages between private pages, checks lengths and binds one outstanding reply to the exact caller. A server accepts [the oldest eligible pending call](#057--accept-the-oldest-eligible-call-first) and can report the result directly. The kernel [rejects explicit circular waits](#058--reject-the-operation-that-would-close-a-circular-wait). A caller can still stall if the service hangs. There is no global service lookup, call timeout or priority donation.

Keep the [system calls](../code/abi.md#calls-into-the-kernel) flat and wrap user-space protocols in Odin. Grant input and output separately. The [graphical terminal diagnostic](../../tools/test_display.py#L394) supplies the same operations to the shell. For example, `echo` can print a line without permission to read a keystroke.

## 006 · Keep recovery observable

An ordinary fault ends the offending task, frees private memory and handles, and lets the waiter report the fault. Pending calls to a lost peer return CLOSED. Failure of init or the console halts the session with a diagnostic. Keep a minimal kernel serial writer for early and fatal errors.

Init supervises the [shell](#017--supervise-the-shell-in-init). The prototype also handles [filesystem provider](#025--publish-complete-saves-and-preserve-volume-bindings) and [diagnostic framebuffer](../../tools/test_display.py#L207) recovery in init. Apply [ADR 037](#037--keep-init-minimal-and-responsive) as subsystems grow. For core graphical services, [init monitors exits and the desktop supervisor directs recovery](#035--separate-exit-monitoring-from-desktop-recovery-policy). Restarted services need fresh grants. An old handle cannot silently reconnect to a replacement.

## 007 · Keep service methods in user space

The kernel compares the endpoint's opaque 64-bit method and reply contract. Services define what the method means. [ENDPOINT_INFO](../code/abi.md#calls-into-the-kernel) lets a holder inspect an endpoint without invoking it. A handle-returning call reserves a slot before delivery so a successful operation can always return its handle. Ordinary value calls work even with a full table.

Init explicitly reduces child control to a one-use wait right before sending it. Frame accounting requires a separate grant. Neither a method number nor the bytes of a request confer authority. When several endpoints must describe one session, [one authorized issuer constructs the complete set](#054--construct-related-grants-from-one-authorized-session).

## 008 · Separate the executable name from arguments

Only the shell interprets spaces, quoting, escapes and empty words. Init validates a counted selector, arguments and grant labels before creating a task. The kernel accepts a separate diagnostic label and opaque startup bytes. The runtime builds argument views in caller-provided storage backed by the read-only startup page. This avoids a heap and cross-process pointers.

A full interactive line can require extra length and grant bytes. The [launch protocol](../../shared/protocol/launch_test.odin) shares the 512-byte IPC payload across the complete request. The [native limits](#015--derive-argument-limits-from-the-launch-format) apply to every launcher.

## 009 · Wait for readiness outside a call

An empty console READ or a full WRITE returns WOULD_BLOCK, freeing the server to handle other clients. The [console](../../user/console/main.odin) owns the queues and publishes readiness per method. It waits on requests and COM1 interrupts, drains the UART with delivery masked and rearms IRQ4. The kernel also exposes waitable device interrupts to assigned block and keyboard drivers.

[WAIT_ANY](../code/abi.md#waitable-events) observes level-triggered readiness, incoming calls, child completion, device events and last release without consuming them. Retry the operation because readiness can change. For work due at a fixed time, use [an absolute monotonic deadline](#045--wait-for-events-until-an-absolute-deadline) across retries. Report [each closed endpoint](#050--report-each-closed-endpoint-in-a-wait) independently of live readiness and expiry. ABI 22 also retains relative timeouts, polling and indefinite waits. An indefinite wait on just one child has the same [cycle check](#058--reject-the-operation-that-would-close-a-circular-wait) as WAIT. The scheduler scans bounded tables on the single CPU.

## 010 · Copy request endpoints and move reply handles

The server [explicitly accepts](../code/abi.md#capability-transfer-and-cleanup) offered endpoints in order. Each acceptance makes a copy. Ignoring offers costs no slots. Callers retain their original even if the server dies before replying. The reserved reply slot supports moving an endpoint or a unique wait handle. Only a service can revoke its own methods. Revocation scans the bounded tables and invalidates every copy of a method. A closed slot stays occupied until its holder releases it so the next grant cannot silently change what a client calls.

A child's frames are released on exit. Retain its status only while a control or wait handle exists. The same table scan that finds broken connections can find this owner, including init during startup. A blocked waiter gets the result directly. Closing a wait leaves the child running. This also covers lost owners without a dedicated reaper process.

## 011 · Name startup grants and report I/O progress

Reserve fixed [bootstrap slots](../code/abi.md#authority-at-startup) for init. Init assigns labels to its children's startup handles and reserves `os.` for its grants. The kernel checks an ordered set of up to eight endpoint offers before delivery. It tracks which startup slots still hold their original grants, while label validation and launch policy stay in user space. A released name cannot acquire authority through slot reuse. Reject duplicate labels and abort the entire launch on grant failure.

Console operations transfer up to 256 bytes. A write acknowledges only the queued prefix. Retry only the remaining suffix. Readiness for one byte lets clients make progress in a nearly full queue. The runtime returns acknowledged bytes and a status, waiting only when a caller selects a blocking wrapper. A caller may require a value or handle reply to prevent a delegated endpoint with the wrong contract from supplying a misleading result.

## 012 · Separate wait errors from process outcomes

A child can voluntarily exit with any signed machine word. [WAIT](../code/abi.md#structured-process-completion) consumes one wait right and returns a separate syscall status. On success it places a tagged exit, fault or [termination](#063--limit-process-control-to-authorized-commands) record in the tail of the caller’s private buffer page. The wait owner can inspect a fault without requiring a kernel log or a new debugger service. The kernel captures CR2 only for page faults because other exceptions may leave another task's address there.

The fixed record fits outside the IPC message and startup structure. This works with the current one-thread-per-task model. Multiple concurrent waiters in one address space would need separate output locations.

## 013 · Track endpoint ancestry and handle generations

[Selective revocation](../code/abi.md#capability-lifetime-and-revocation) lets a grantor revoke one delegation while other clients keep using the same method. Every endpoint copy links to its source in the fixed task tables. A move redirects the children. Close and holder exit splice out the old entry so temporary intermediaries such as init can disappear safely. A grantor retains an endpoint to revoke or observe its descendants. Service-wide method revocation remains available.

This ancestry covers copies. A provider that mints a fresh result through a scoped session must also enforce [the group's lifetime](#055--let-providers-group-scoped-grants-for-revocation). Revoking a single branch remains distinct from withdrawing a whole group.

The [kernel](../../kernel/capability.odin) scans at most 32 tables of 32 entries, following parent links before invalidating any entries. This keeps allocation bounded on the current single CPU. Larger tables or concurrent mutation would require revisiting the scans and synchronization. Revocation cancels queued calls on the affected copies. The server remains responsible for accepted work and for releasing its own resources after the last delegation ends.

A generation distinguishes successive occupants of each slot. Retire the slot before wraparound. CALL offers and WAIT_ANY inputs carry the full handle in the caller's private page. ABI 22 returns readiness and closure by slot because a blocked task cannot replace its own handles. The runtime must associate [ready and closed results](#050--report-each-closed-endpoint-in-a-wait) with the original full handles even after a slot is reused.

## 014 · Separate executable selection from boot packaging

A [public selector](../code/abi.md#structured-launch) is 1–255 exact bytes without NUL. Keep it independent of the private archive key and the diagnostic label. Init uses an exact selector to find a bundled app in a [read-only index](../../shared/catalog/catalog.odin). [Personal command lookup](#installed-command-execution) uses the same byte identity outside init. The [bundler](../../tools/bundle.py) stores a shared application binary once, keeping separate index records and labels for each selector. Fixed boot roles bypass this mapping and keep separate keys. The kernel keeps a 32-byte diagnostic label. The complete selector reaches the child in the existing opaque data field.

The index adds a linear scan to launch and must be rebuilt with the archive. This keeps the small boot bundle simple. The [QEMU isolation test](../../tools/test.py) launches two distinct images with 254 identical leading bytes and the same label. Each child checks its ordinary grants and reports the full selector.

## 015 · Derive argument limits from the launch format

The [wire format](../../shared/protocol/launch.odin) permits up to 255 arguments of 0–255 bytes each, including empty strings and embedded NULs. The selector, argument count, lengths, contents and grant labels must together fit in 512 bytes. Reject malformed or oversized requests before launch.

The [shell](../../user/shell/main.odin) accepts 256 printable ASCII bytes and up to 128 words including the selector. Only interactive input has those limits. The [direct launch test](../../user/exercise/main.odin) fills the message with 250 one-byte arguments and five empty ones. The [child](../../user/probe/main.odin) checks each argument. The [host tests](../../shared/protocol/launch_test.odin) reject a 256th argument.

## 016 · Delegate output at launch

Plain `rt.launch` supplies no external endpoints. Init issues fresh terminal grants to the supervised shell. The shell delegates a [command-scoped copy](#062--scope-terminal-output-to-the-command) of its output. Callers can run a silent child or offer another sink. This prevents privilege gain through launch and lets output be redirected.

A zero tag selects the output role, costing one payload byte and one of eight offers. Init assigns `os.output` only after checking for a WRITE endpoint with a value reply. The grant retains its ancestry. [Test](../../user/exercise/output.odin) wrong contracts, silent launches, exact redirected bytes, revocation and rollback. A failed endpoint never redirects traffic to the console.

## 017 · Supervise the shell in init

The shell holds client grants. Its loss need not end other clients' work. Keep [supervision](../code/abi.md#shell-supervision) in init so it can issue fresh grants. Init watches launches and shell completion together. RECEIVE can poll because revocation can remove a queued caller between observation and acceptance. Init publishes a separate bounded diagnostic queue for each shell. The console or terminal reads its own queue through a method-specific grant. A stalled reader cannot consume or delay the other terminal’s reports. [Reporting a failure must leave init responsive](#037--keep-init-minimal-and-responsive) even if the recipient never replies.

Allow one initial attempt and three automatic replacements per terminal per boot. This conservative budget bounds repeated faults even when every START succeeds. Serve launches between attempts and retry after 100 ms of idle time or eight receive wakeups, whichever comes first. Exhaustion stops automatic restarts only for the affected terminal. Preserve the graphical shell’s reservation for [individual user requests](#081--allow-one-user-requested-shell-retry-in-the-original-terminal). The launcher and other monitors remain live. No child waits transfer to the replacement. A graphical shell restart requires [deliberate reactivation](#033--give-each-terminal-one-foreground-job-at-a-time) before the new shell accepts input. The [QEMU recovery tests](../guides/lab.md#1-trace-a-command) exercise both sides of that boundary.

## 018 · Bind an object and its rights to each test session

A server sees the method, but cannot tell which branch of a delegation submitted it. Bind each session to its target and rights on the server so a caller cannot choose a sibling by changing the message.

The [two-object experiment](../code/abi.md#one-grant-for-one-object) uses a fresh method per session. The kernel checks that the caller holds a matching endpoint. The service chooses the object and enforces write permission from its own table. A method number can be public. A holder can delegate the same rights, and a new session is needed to give a reader fewer rights.

[Guest tests](../../user/exercise/object_clients.odin) show that independent sessions survive revocation and that a fault releases outstanding copies. The fixture retires bindings only after accepted work and the last copy are gone. The [storage provider](../../user/filesystem/main.odin) uses this rule for live sessions.

## 019 · Define native tools by their actions

Zosimos uses static ELF64 for its existing linker and validated segment descriptions. System V function entry matches the compiler target. The current x86-64 syscall path uses `int 0x80` and `iretq`. Zosimos defines its own call numbers, startup record, handles and completion records. UEFI FAT, flat ustar, host build tools and the GDB socket belong to their respective boot and development workflows.

Keep quoting and `help` in the shell. Keeping `echo` as a separate program makes an ordinary command exercise lookup, launch, output delegation and collection. A wait handle lets its holder observe and collect completion. Stopping a task requires [separate authority](#063--limit-process-control-to-authorized-commands). Expose `ps` and `stop ID` to the desktop shells that receive it. Keep Ctrl+C available inside workspaces.

Keep navigation and the working collection in the shell. Run one foreground command at a time. The [file utility and editor](../../user/files/main.odin) operate on delegated objects. Saving a selected note needs no access to its siblings.

**M4 implementation · Command recall and help.** Keep the [last 32 submitted command lines](../../user/shell/history.odin) in each graphical shell’s private memory before parsing. Skip blanks and consecutive duplicates. A workspace starts empty. Replacing a view preserves recall, replacing the shell clears it. This bounds memory and keeps command text out of shared history and persistent storage. Terminal scrollback has a separate lifetime. Save the draft and caret on the first Up, then restore both on Down past the newest entry. The runtime publishes each recalled line through the current LINE_EDIT grant.

The [shell’s help](../../user/shell/help.odin) covers its own commands, the bundled `echo` and the available controls. Show storage commands only with storage access and `exit` only inside a workspace. An argument count error can show the same syntax before any handoff. This requires no new discovery rights or help protocol from applications. The [document editor](../../user/files/editor.odin) uses Up and Down to move between lines. The command prompt ignores the editor’s save, Save As, reload, quit and Escape keys. See [graphical checks](../../tools/test_grid.py#L822).

**M4 implementation · [Tab completion](../manual/13-shell-and-commands.md#tab-completion).** The graphical shell completes a word at the caret on a deliberate Tab press. Command names, argument types and help topics come from the [same table](../../user/shell/help.odin). Only path arguments consult storage, through [filtered directory pages](#073--page-directory-listings-with-optional-literal-filters). A unique match finishes the name, a shared prefix extends it and unresolved choices appear above the restored prompt. Preserve the suffix, surrounding arguments and quoting semantics. Enter alone submits the line. An edit that would overflow the line leaves the draft intact.

**Application impact.** A tool receives the usual parsed arguments and explicit grants. A literal such as the text in `write note "some text"` stays untouched. The runtime’s line editor ignores Tab unless its caller handles it. There are no app callbacks, speculative launches or new rights. The main graphical shell combines its advertised commands with [authorized personal commands](#installed-command-execution). Help topics stay local. [Q35 and host checks](../../tools/test_grid.py#L737) cover the current scope.

**M4 implementation · [Failure messages](../manual/13-shell-and-commands.md#137-error-messages).** Give the next useful action where the shell knows what failed. The [parser](../../user/shell/main.odin) identifies the unfinished quote or escape. The [shell](../../user/shell/errors.odin) suggests public commands and ways to check paths without repeating arguments or distinguishing private selectors from absent ones. Explain launch failures before interpreting child results. If completion is unknown or a program faults, advise checking for changes before retrying. After an unexpected interactive exit on the grid, explain how to refocus.

**Application impact.** The runtime collects the child and withdraws its output grants. Applications keep their signed exit codes, even when the value coincides with a system error. Only a completed file utility or editor uses the storage result convention. An application author can test exit codes and write program-specific context to ordinary output without implementing shell diagnostics or handling terminal control.

## 020 · Use independent filesystem services

**Accepted 2026-12-17 · Implemented for QEMU**

**Architecture.** Independent user-space services provide filesystems through a common protocol with explicit support for optional features. Clients use delegated capabilities to talk directly to the responsible provider. For example, a picker can browse a collection and give an editor access to one note. The editor can then save through that grant even after the picker exits. Knowing a sibling's name confers no access.

Keep filesystem semantics out of the kernel. Providers enforce object rights and manage their own metadata and recovery. Block services and drivers handle device I/O separately. A user-space namespace service may organize several providers into one view. Clients holding the necessary grants can also use providers without a central virtual filesystem (VFS).

This builds on the [object sessions in decision 018](#018--bind-an-object-and-its-rights-to-each-test-session). Separate processes with scoped storage grants can contain a faulty filesystem parser. Direct access avoids a mandatory intermediary for each operation. The cost is coordinating discovery, cross-provider moves and reopening after a provider restarts.

**Implementation strategy.** Exercise selection, delegation and conflicts in RAM, persistence behind the same interface, then isolation with a second provider. The [QEMU implementation](../manual/16-testing.md#164-storage-scenarios) uses separate processes running a common codebase. Wire version and optional features are independent of disk format. The kernel supplies generic endpoint inspection and device grants. All filesystem operations stay in user space.

## 021 · Resolve names from granted collections

**Accepted 2026-12-17 · N3, N4 and N5 · Implemented for QEMU**

A name depends on the application’s grants (N3). The supervised shell gets an `os.collections` resolver from init and opens its working collection. A workspace shell gets a chosen directory as `project`. A document editor receives the selected document, input and output. A launcher can use other grant labels for sources, outputs and scratch space. Each client can keep its grants for direct access to the provider.

The shell gives these starting points names like `@projects` (N4). The six standard bindings are `@home`, `@documents`, `@projects`, `@downloads`, `@archive` and `@temporary`. They may span several providers. Local aliases live until the shell exits. Two workspace shells can both use `@project/README.md` and refer to different documents. A leading slash has no shared meaning. The [working directory grant](#069--keep-the-working-directory-by-grant) anchors relative navigation. Parent traversal stops at the selected binding.

Each named child lookup takes a granted collection and one name (N5). Names are case-sensitive, byte-exact UTF-8 of 1–255 bytes. Exclude NUL, slash, `.` and `..`. A capability authorizes an operation. A volume ID and a never-reused object ID identify a persistent object. A revision identifies the expected state of its contents. Renaming an entry preserves open grants. Reopening by identity requires a fresh grant to the containing collection. Moving to another volume creates new identities.

This lets a project work with familiar paths while limiting each child to its task. The tradeoff is that a displayed path alone cannot reconstruct the caller’s view. Keep the grant for continued use and obtain a new one after provider loss. [Storage protocol and recovery](../code/storage.md) describes the resulting boundaries.

**Listing names.** The shell handles `ls @` locally. Two columns fit all six standard names and six aliases on the grid. A workspace shows only its granted names and local aliases. Use `collections` to check availability. No command receives new lookup rights.

**M4 implementation · Filename completion.** [Resolve the parent](../../user/shell/path_completion.odin) using the same collection names, aliases and traversal rules as execution. A workspace sees only its own bindings. Walk child directories read-only and list through one temporary cursor. Copy matches out of the borrowed reply buffer. Accept the result only when the cursor reports the end of a consistent listing. Drop partial results on failure and release the handles. Bound each scan to 256 entries for v1. Resolve the edited path again at execution because a suggestion confers no rights and may already be stale.

## 022 · Store extents inline and grow into a tree

**Accepted 2026-12-17 · Inline codec implemented, tree planned for v2**

Keep a short list of extents inside a document's metadata. Each extent maps a logical block range to a contiguous physical range. When the list overflows, promote it to a B+ tree keyed by logical block offset. The number of extents determines the representation. Even a large sequential file can stay inline. Merge neighboring ranges when both logical and physical addresses are consecutive.

This keeps common mappings local to the document record and allows fragmented documents to grow beyond a fixed list. It costs a second representation, tree maintenance and crash-safe conversion.

Publish promotion through copy-on-write so recovery sees one complete mapping. Test interruption during conversion, extent splitting and merging, exhaustion and reopening through the original document grant after a normal save. Keep allocation private to the provider under [ADR 020](#020--use-independent-filesystem-services).

The [v1 format](../code/storage.md#volume-and-recovery) still uses one contiguous extent per document. [Decision 023](#023--encode-inline-v2-object-records) sets the initial inline extent count. Inline file contents, extent demotion and v1-to-v2 conversion remain open.

## 023 · Encode inline v2 object records

**Accepted 2026-12-17 · M5, R3, E3, X1 and D1 · Host codec only**

| Choice | Rule |
|---|---|
| M5 · Directories | Separate names from stable object records. Pack small directories inline. Promote by encoded size to one external leaf, then grow a per-directory B+ tree keyed by name. Publish the change by copy-on-write. Defer automatic demotion. |
| R3 · Record | Use explicit little-endian offsets in 192 bytes. A 64-byte header describes identity, parent, revision, size or child count, checksum, commit token, kind, payload tag, flags, used length and modification time. Zero unused bytes of the 128-byte payload. |
| E3 · Metadata | Gate signed Unix nanoseconds at bytes 56–63 on volume support and validity bit 0. Clear the flag and time when unknown. Epoch zero can be valid. Keep revisions and tokens independent of time. Disable access-time writes by default. |
| X1 · File | Store logical start, physical start and positive block count as three unsigned 64-bit fields in 4 KiB units. Require dense logical coverage and disjoint in-range physical runs. Five coalesced extents fit. A sixth requires a tree. |
| D1 · Directory entry | Pack a nonzero 64-bit child ID, one-byte length and exact name bytes without padding or terminators. Require strict unsigned bytewise order. A single 119-byte name fits. A longer valid name requires promotion. |

Use an optional index keyed by object ID and attribute type for further metadata, with authorized namespaces. Keep content integrity distinct from structural integrity. Classify volume features by whether a reader may ignore an unknown feature, must mount read-only or must refuse the volume.

The [phase 1 codec](../code/storage-v2.md) validates one inline record. `.Needs_Tree` means the prefix filled the payload. A tree writer must still validate the whole input. Only `.Ok` yields a usable object. Tree storage, inline file bytes and volume-wide validation are outside this codec. Run [the host tests](../../shared/store_v2/record_test.odin) with `make test-store-v2`.

## 024 · Qualify hardware by profile

**Accepted 2026-12-17 · Target architecture · Qualification pending**

Use one source tree and one native application API with separate builds per architecture. Target modern multicore x86-64 PCs first. Develop on Q35 and qualify on Intel and AMD hardware. Keep the kernel's isolation guarantees across platforms and describe their hardware mechanisms separately. Future AArch64 and mobile devices can supply different boot, interrupt and device implementations. Treat unified memory as a first-class configuration alongside discrete and hybrid graphics.

The [hardware profiles](hardware-profiles.md) record each selection, its scope, the implementation gap and the evidence needed to close it. The profiles let us exercise the same security boundary in development while allowing specific timing and address-translation differences. The cost is qualifying each path separately.

[ADR 002](#002--one-reproducible-machine-shape) continues to describe the diagnostic machines. Their serial console, memory ceiling and trusted devices are prototype constraints. The [graphics profiles](hardware-profiles.md#graphics-and-display) require accelerated desktop composition and dynamic memory budgets. The [Q35 grid](../manual/12-terminal-and-input.md#122-wiring-on-the-normal-graphical-boot) uses a validated boot display and a trusted Virtio keyboard. The separate mirrored console still reads from COM1.

Use [native presentation services and Vulkan](hardware-profiles.md#graphics-api-and-vulkan-baseline) for the first accelerated compositor. Require Vulkan 1.3 there and prefer 1.4. Keeping rendering commands separate from buffer grants and presentation lets future hardware and a custom Zosimos API use the same protections. The additional integration work belongs in each backend. Native window services, Vulkan support and a custom rendering API are unimplemented.

**Surface buffer transport.** [Use one lifecycle for shared buffers and bounded copies](hardware-profiles.md#surface-buffer-transport). Prefer service-allocated buffers shared under explicit grants where supported. Keep a copy path for software clients and incompatible memory layouts. Both paths require a completion and release contract. This accommodates unified and discrete memory at the cost of testing both paths. The [Q35 diagnostic](../../tools/test_display.py#L280) exercises the copied path. For two MVP windows, back this path with [private compositor memory](#039--allocate-private-memory-separately-at-launch). Shared surface mappings and device completion remain open.

Use [native user-space GPU services](hardware-profiles.md#gpu-driver-strategy) and reuse suitable driver and compiler components behind those services. This keeps the privileged code small and leaves room for fully custom drivers independently of the rendering API. The diagnostic display service owns the boot pixel mapping. Accelerated rendering and live driver replacement remain unimplemented.

Follow the [staged hardware sequence](hardware-profiles.md#gpu-hardware-sequence). Virtio-GPU gives repeatable development tests. A Radeon 780M and RTX 5060 Ti cover shared and dedicated memory on physical machines. The [Virtio-GPU 2D backend](#087--present-complete-images-through-virtio-gpu-2d) supports a serial diagnostic and a paired graphical grid. Virtual Vulkan and native physical drivers are still open.

**HW-14.** Start with [one user-space session compositor and replaceable desktop shells](hardware-profiles.md#display-server-and-compositor). Zosimos supplies essential desktop services, including window and display capture, through common native interfaces. This keeps application behavior consistent when a user changes the shell. Independent compositors may qualify later under the same tests. Zosimos must maintain those tests and the shared services. The diagnostic console implements neither composition nor capture.

**Compositor recovery.** [Rebuild from live clients and the last committed layout](hardware-profiles.md#compositor-failure-recovery). Keep application work in each client. The [desktop supervisor](#035--separate-exit-monitoring-from-desktop-recovery-policy) retains bounded layout metadata and rebinds surviving clients to a replacement compositor with fresh presentation rights after init reports the exit. This preserves a single owner of the live scene and avoids retaining a second set of frames. Busy clients may take longer to reappear. A [Q35 test image](../../tools/test_display.py#L280) exercises this with two software surfaces. General session recovery remains open.

**Window focus.** [Default to explicit focus](hardware-profiles.md#window-focus-and-keyboard-input) by click, tap or keyboard action. Allow optional pointer dwell under system rules. Keep stacking and pointer hover independent. The compositor validates activation against the visible session. This gives users control while preventing a background launch from diverting typing. The cost is handling competing activation requests and stale grants.

**Keyboard input.** Provide physical keys and composed text through [one dedicated user-space input service per graphical session](#034--run-a-dedicated-input-service-per-graphical-session). This lets games use key positions and editors use committed text across shells. Coordinate shortcuts, layout, repeat, composition and cancellation to prevent duplicate input. The [normal grid](../manual/12-terminal-and-input.md#122-wiring-on-the-normal-graphical-boot) still translates Virtio keyboard events in its desktop supervisor. The compositor enforces explicit focus. [Multi-client tests](../../tools/test_display.py#L280) still use synthetic events. Physical devices, composition, dwell and launch activation remain open.

**[HW-15 · Hardware acceleration](hardware-profiles.md#hardware-acceleration).** Support general-purpose GPU computation for applications and services, starting with Vulkan compute. Qualify multimedia acceleration separately. Setup, transfers and contention can outweigh faster execution. Require profiling and a measured benefit for each optimization, including those in OS services. Keep device policy in user space and essential kernel operations, boot and recovery independent of accelerators. The diagnostic VM still renders on the CPU. GPU compute and media acceleration remain post-MVP.

## 025 · Publish complete saves and preserve volume bindings

**Implemented for QEMU · [Storage v1](../code/storage.md) · [Recovery and placement tests](../../tools/test_storage.py)**

**Sessions.** Copies share their session's cursor or edit. Open independently for independent state or narrower rights. A new cursor or edit can still share the source's [revocation group](#055--let-providers-group-scoped-grants-for-revocation). Membership changes invalidate enumeration cursors. Release abandoned edits after accepted work finishes and the last copy disappears. Init permits three restarts per provider per boot. Reopen persistent objects with fresh authority. A restarted RAM provider is empty. Once init collects the last exit, [report the restart limit](../code/storage.md#access-and-lifetime) on new lookups. Users can then choose a working volume instead of waiting for a replacement that cannot start.

**Save and recover.** Stage a complete binary replacement, check the expected revision at begin and commit, and reject stale writers. Keep the previous revision intact until publication. The [protected v1 provider](#074--recover-the-latest-committed-metadata) writes a new extent and the inactive metadata bank, flushes, writes both roots for the generation and flushes again before reporting durable success. RAM acknowledges only volatile saves. Recover the latest commitment or refuse attachment. [Verify document blocks before use](#076--verify-document-blocks-before-use). Unresolved document damage blocks writes while healthy siblings remain readable. Never format a damaged volume on mount.

**Lost replies.** Reconcile the exact operation using fresh authority. The [interactive editor](#077--reconcile-interrupted-editor-saves) uses a provider-issued token. Other clients must also distinguish uncertain publication from a definite failure. Only the latest token survives.

**Placement.** Keep the boot medium read-only. `make run` uses RAM. For persistence use explicitly provisioned data images and a separate RAM provider for `@temporary`. Support modern virtio-blk, AHCI for SATA HDDs and SSDs, and NVMe. Distinguish transport from media. Default work order is NVMe SSD, SATA SSD, HDD, unknown. For `@archive`, prefer HDD first, then NVMe SSD, SATA SSD, unknown. Allow overrides and pins. Persist bindings by volume ID so reordering devices or changing preferences cannot redirect existing data. Report a missing volume as offline.

**Movement.** [Move a document within one volume](#070--move-documents-atomically-within-a-volume) atomically and retain its identity. A cross-volume document move copies, verifies and leaves the source for explicit removal. [Collection migration](../guides/storage.md#exchange-files-and-migrate-offline) is exclusive, offline and resumable. Journal the source generation and destination, verify the durable copy before publishing the binding, retain the source and obtain fresh grants for destination identities.

**M5 editor · Implemented.** The [editor](../../user/files/editor.odin) owns the [working copy](../../user/files/draft.odin), caret and base revision. A normal edit starts with one document or pending name. A [recovered draft](#079--keep-a-private-recovery-copy-in-each-terminal) starts without either grant. A [Save As request](#071--let-the-shell-authorize-save-as) can obtain one more user-selected name without directory access. For an existing document, compare against the original bytes so saving an unchanged draft exits without a write or a claim about the latest stored revision. For a new name, [first save](#068--publish-new-documents-on-first-save) publishes even an empty draft. For changes, publish one complete replacement against the loaded revision. On conflict or definite refusal keep the draft and caret. Allow retry after freeing space. If [reconciliation](#077--reconcile-interrupted-editor-saves) cannot settle the outcome, block repeated Ctrl+S on that target. Allow explicit Save As to a new name and keep reporting the earlier uncertainty. An existing document can resume after a successful explicit reload. A pending name cannot reopen by itself. If the grant is lost, inspect the document through a fresh open.

**Ownership.** The editor interprets the document, checks limits and controls publication. The graphical terminal keeps a [bounded recovery copy](#079--keep-a-private-recovery-copy-in-each-terminal) through process loss. It can neither open a file nor publish a change.

**Limits and controls.** Read the entire revision into temporary storage and validate it before replacing any live draft. Support 4 KiB of printable ASCII and LF or CRLF, with 256 characters per line. Preserve mixed endings and missing final newlines. Reject excess input or a join that would exceed a limit before moving any bytes. Split with the current line ending, then the previous ending at EOF, defaulting to CRLF. Treat document text literally. Ctrl+S saves the current document. Ctrl+Shift+S or Ctrl+K saves a new copy. [Successful publication](#072--keep-the-editor-responsive-during-publication) closes the editor unless the user continued editing. Ctrl+R reloads and Ctrl+Q discards. When dirty, require a second consecutive press of the same action for reload or discard. See [input limits](../manual/13-shell-and-commands.md#138-the-editor) and [graphical checks](../../tools/test_grid.py#L1648).

**M5 graphical boot.** `make run-display` uses [one persistent v1 volume](../guides/storage.md#pick-a-boot-mode) and a separate temporary provider. The [host storage tool](../../tools/storage.py) provisions an empty workspace once and prepares explicit mount bindings. A known collection with an unavailable provider reports offline. Never silently fall back to volatile storage. `make run-volatile-display` retains the disposable configuration.

**Provider lifetime.** To preserve [both foreground slots](#066--protect-one-foreground-command-per-terminal) with a disk driver, [init](../../user/init/storage.odin) retains the provider control in its reserved slot and derives one root on demand per authorized resolution. A private endpoint per provider replaces six pre-issued collection roots. Init never calls storage to resolve a root. On endpoint closure or unexpected readiness, withdraw discovery and convert control into a completion watch. Only a confirmed exit authorizes replacement. Existing grants stay bound to their original provider. This saves four retained handles on the single-drive grid without growing every process’s table. It costs a second event check on exit.

**Prototype limits.** A provider serializes operations. Client payloads carry up to 456 data bytes. The provider and driver share one 4 KiB exchange page with a single outstanding request. Each v1 image holds at most 16,384 blocks and 256 entries including five roots. A replacement needs free space for a new contiguous run. Trusted drivers use pinned DMA pages. On driver loss, quarantine mappings until reboot.

## 026 · Index complete object records by ID

**Accepted 2026-12-17 · I5 · Native filesystem v2 phase 2, design only**

Use one copy-on-write B+ tree per volume. Each compact leaf stores complete R3 records sorted by unsigned object ID. This makes sparse IDs inexpensive and avoids a second lookup for the record. The cost is rewriting the changed path on updates.

- **Allocate** monotonically increasing nonzero 64-bit IDs. Reject exhaustion. Never recycle an issued ID or infer the next value from surviving objects. Publish the next ID atomically with the root. Restoration must preserve the high-water mark or establish a new volume identity before writes resume.
- **Route** by sorted pairs of 64-bit subtree minimum ID and 64-bit child block. Follow the greatest minimum at or below the key, then require an exact leaf match. Compact on deletion and update affected minima.
- **Publish** a consistent root generation after copying changed paths. Share untouched subtrees. Protect pages needed by live readers or recovery roots. Reuse validation and publication code across trees where practical, keeping each tree's key rules explicit.
- **Preserve identity** across rename, same-volume relocation, compaction and rebalancing. Copies and cross-volume destinations get fresh identities. Revalidate cached locations, collection membership and rights. An ID alone grants nothing.

The index still needs a page encoding, balancing rules, reader lifetimes and failure tests. Measure sequential splits and uncached lookup before choosing optimizations. Page capacity depends on the still-open page header.

## 027 · Manage installations in user space

**Accepted 2026-12-17 · Installation decisions 1–6 and 11A · M6 personal installation, execution and uninstall implemented**

Give every installation source the same way to find, run, update, relocate and remove software. Keep registration, discovery and launch as separate user-space responsibilities. The filesystem supplies storage guarantees. The kernel enforces capabilities. The [first local installation](../manual/18-roadmap-and-limits.md#m6--local-applications) must survive reboot and allow removal without rebuilding the boot image or deleting user documents.

### Local package intake

**M6 · [Build and transfer implemented](../guides/local-applications.md#bring-a-package-to-the-graphical-terminal).** Build a local command independently of the immutable boot archive. Import a single ordinary document through the existing create-only offline path. This keeps the manifest and executable together, prevents a partially imported directory and grants no execution or installation rights. The user can choose a new destination after a name collision. No production package format is frozen.

**Prototype contract.** The [builder](../../tools/application.py) encodes [app.toml](../../examples/greet/app.toml) as a 296-byte little-endian header followed by one static x86-64 ELF. The header contains eight bytes of magic and format version, 32-bit native ABI and requested capability mask, a 16-byte application UUID, 64-bit executable length and one counted command padded to 255 bytes with zeroes. Version 1 requires exactly bit zero for command output. Only the [public selector](#014--separate-executable-selection-from-boot-packaging) is declared. The storage filename, boot keys and installation ID remain independent.

**[Guest validation implemented](../guides/local-applications.md#check-a-package-in-the-guest).** Use [`open path with appcheck`](../guides/local-applications.md#check-a-package-in-the-guest) to give a separate [user process](../../user/appcheck/main.odin) one read-only document and command output through the [declared action](#067--bind-declared-actions-to-caller-selected-resources). The shell selects the document. The checker has no directory, input, launch or installation grant. Checking is cancellable and keeps parsing and storage waits outside the shell and init.

**Check one revision.** Treat imported bytes as untrusted regardless of host checks. The [reader](../../shared/application/document.odin) checks identity, size and revision, requests that revision on every read and checks again after the last packet. Return no result on a failed or inconsistent read. The [shared parser](../../shared/application/package.odin) checks the manifest, reserves private roles and fixed OS commands, applies the [loader's ELF rules](../../shared/image/image.odin) and hashes the whole package in one pass. Storage calls grow with package size. Parser memory stays bounded even when a header spans packets.

**Trust boundary.** A valid structure and a matching SHA-256 identify the bytes checked. Neither the digest nor the application UUID authenticates a publisher. A capability declaration requests access. Checking grants none to the packaged application. The installer checks the immutable boot index for this boot and the provider rechecks registration conflicts at publication. Never rely on a previous terminal result or reopen a name and assume it still refers to the same bytes.

### Private staging and sealing

**M6 · [Implemented and tested](../../tools/test_application.py).** The main shell's [`stage PATH`](../guides/local-applications.md#stage-a-private-copy) selects one read-only document. A separate grant lets the shell obtain a single private stage from the provider on the persistent home volume. This follows the current work placement on the one-volume grid. A directory, an alias, a workspace or the ability to launch programs conveys no staging authority. Init only routes the request. It never waits on storage or reads a package for this operation.

**Bind the bytes to the selection.** The [worker](../../user/appstage/main.odin) receives the document, one stage and output. Validate before allocating the extent, then copy from the same grant at the verified revision and confirm the selection again. Freeze at the declared length. The [provider](../../shared/store/stage.odin) flushes and hashes the actual stored bytes one page at a time, checking the full package digest before committing an immutable object. It handles bytes and durability. Manifest, executable and grant policy remain with the worker.

**Rationale.** A normal file can have writable aliases. A name hidden from listings would leave those aliases intact. A volatile private copy would require another copy and verification after restart. Keeping the seal outside all collection trees permits durable reuse without granting a directory or a writer. This costs a second source pass, one readback and a private extent per distinct build. Bounded requests let other clients use the provider between pages. The final metadata commit still serializes writes.

**Recovery and scope.** A dropped session releases unfinished reservations. An interrupted seal can leave only a complete private object or no object. Retry the same build to reconcile by digest. Reverify any existing seal before reuse, even with no free space. Distinct builds coexist. A seal alone never publishes a selector, changes an installation or authorizes execution. [Reclamation](#durable-personal-registration) requires a separate request and known references.

### Durable personal registration

**M6 · [Implemented and tested](../../tools/test_application.py).** On the persistent Q35 grid, [`install PATH`](../guides/local-applications.md#install-and-check-a-build) registers one personal copy per application UUID on the home volume. [Ask for approval of the exact replacement](#075--bind-update-approval-to-the-exact-build) for a changed build. Verify an identical retry again and preserve its revision and rollback build. Reject conflicts with protected commands, the current immutable boot index or another installation.

**Authority.** Only the main shells receive installation management access. The trusted worker checks the selected document. The shell negotiates a plan before copying. Init checks the supplied selector against its boot index and routes a grant to the shell. It never reads a package, enumerates installations or waits for storage. A stage-only grant cannot publish an installation. The [provider](../../shared/store/registration.odin) binds the plan to the seal produced by that session. It checks identity, expected revision and command ownership again at publication.

**One commit point.** Store the [complete record](../code/storage.md#installation-records) on a fresh page outside all collection trees. Publish its index entry through the same root switch as document saves. Include the application and installation UUIDs, local owner, personal scope, manual update policy, pin state, command, ABI, requested rights, volume and object identities, exact active and previous digests, revision and operation token. The installation UUID derives from the original volume and a never-reused registration ID. Retain it on replacement. No installation is inferred from a loose seal.

**Recovery and lifetime.** Rebuild the bounded index from committed records. On an uncertain reply, reopen by application UUID on the same volume and compare the expected installation, revision, token and exact build. Report an unresolved outcome if the evidence differs. Never retry a write automatically. [`apps --prune`](../guides/local-applications.md#install-and-check-a-build) publishes one removal of unreachable seals, respecting active and previous builds and live grants from verification through final release. Block cleanup on damaged or uncertain state.

**Rationale and limits.** On one volume, a second journal would duplicate the existing atomic commit. Scanning for packages cannot recover ownership or update approval. A fresh record page costs one extra block at peak, including on replacement. Keeping the small index in memory lets the provider check references in the same serialized operation as removal, without synchronizing separate persistent counters. The broader policies below remain design targets.

### Installed command execution

**M6 · [Implemented on the persistent Q35 grid](../guides/local-applications.md#run-an-installed-command).** Keep shell commands and the immutable boot index first. Only a miss by a supervised main shell can start personal lookup. Tab can suggest commands from a complete authorized inventory. Recheck every launch independently. A workspace, a path, a loose seal and a document action convey no personal launch access.

**One ticket through startup.** The shell keeps its [foreground ticket](#064--control-foreground-work-from-preparation-through-completion) while a private [loader](../../user/appload/main.odin) asks the home provider to [select and lease](../../shared/store/selection.odin) the current registration by exact command. The worker checks the package and sends a bounded page plan and fragments to [init](../../user/init/loading.odin). Hash the same packet bytes used for mapping. Check the complete digest, manifest, ABI and executable layout against the selected build and plan. Confirm the same registration revision and seal before reporting readiness. A replacement before that check invalidates the attempt. A later update can select a different build for the next invocation.

**Authority and failure.** Init checks the ticket, selector, volume, page geometry, permissions, entry and completion. The child stays inert until the matching ticket is consumed with the sole supported grant, `os.output`. Arguments use the existing native contract. The worker gets neither the caller’s grants nor the right to start a child. Stopping preparation revokes its mapping route and guarded reads. Discard unfinished construction on error or loss of the ticket. After start, existing wait and process controls follow the exact task.

**Keep the running build.** Record the volume-relative seal with construction before the worker’s final selection check. Keep it through task exit, independent of the shell, the current registration and provider lifetime. Each [cleanup](../code/storage.md#installed-command-selection) samples both command records while the provider serializes selection and reclamation. Include active, rollback and locally leased builds. Refuse reclamation if the snapshot is unavailable or inconsistent. A provider-only lease would disappear on restart. Persistent process counts would add launch writes and require crash reconciliation.

**Cost and scope.** The temporary worker isolates package parsing from both shell and init and keeps disk waits out of init. It needs ordinary task capacity, a bounded prefix scan, a complete read and additional IPC for mapped bytes. A shared loader could amortize setup but must isolate stalled reads and independent cancellations. Reconsider it if measured launch costs or task pressure justify that coordination. The target uses the [terminal reservation](#066--protect-one-foreground-command-per-terminal) when it fits. No kernel ABI or disk layout change is required.

### Personal uninstall

**M6 · [Implemented and tested](../../tools/test_application.py).** In a persistent main shell, [`apps --remove COMMAND`](../guides/local-applications.md#uninstall-a-personal-app) selects one personal installation. Keep ordinary `remove` for files and directories. Extend the existing app manager so an installed command named `uninstall` stays usable. The inventory shows a local ID when a name would be unsafe or misleading to display. Accept `apps --remove-id ID` for that case. Treat all targets as exact installation selectors, with no path traversal or executable lookup.

**Authority and atomicity.** Give the trusted worker [separate removal access](../code/storage.md#personal-uninstall) only for this invocation. A workspace, installation worker processing a package, inventory cursor or cleanup grant cannot authorize uninstall. Bind a one-use plan to the home volume, application, registration object, revision, build and operation token. Reject an intervening update or reinstallation. In one root switch, remove the record and only its unreferenced active and rollback seals. Preserve documents, including the imported package, and unrelated stages. The command leaves discovery on publication. A loader still awaiting its final selection check must fail. A launch already past this check keeps its exact build.

**Recovery.** Require the same fresh live-build snapshot as cleanup. On missing or inconsistent evidence, refuse publication. Keep leased and running builds until release. `apps --prune` can reclaim them afterwards. A reinstall gets a fresh installation identity. After a lost reply, query the original application UUID on the same volume. Report whether it is absent, unchanged, changed or unresolved. Absence proves the old installation is gone. It cannot identify which concurrent remover succeeded. Never repeat a removal automatically by command.

**Why.** Removing just the registration would leave even idle builds occupying space until a second cleanup. Global pruning would also discard unrelated stages. Targeted reclamation shares the existing reference checks and needs no free data page or second commit. The trade-off is a dependency on the live-build query even for removal. Revisit separate reclamation if reference collection becomes a material source of unavailability. Private profiles and purge remain outside M6.

### 1 · Identity

| Identifier | What stays stable |
|---|---|
| Developer-generated 128-bit application UUID | One product across releases, names, locations and authorized publisher transfers. An independent fork gets a new one. |
| Zosimos-generated installation UUID | One installed copy across updates and moves. An additional copy or reinstall gets a fresh one. |
| Verified content digest | One exact build, even when version strings are reused. |
| Volume and object IDs | A storage object within its volume. Crossing volumes changes these IDs while preserving the two UUIDs above. |

Names, commands, versions and optional aliases help people find software. No domain is required. Verify publisher authority independently of identifiers and digests. Until verification is available, require explicit replacement approval. Access to retained data needs its own authorization.

### 2 · Scope

Start with one local user. Install personally by default. The owner manages personal copies. Machine-wide installations are available to all users and require explicit management authority to create, update or remove. A launch grant conveys no management rights. Scope belongs to the installation independently of its volume. Personal and shared copies may coexist. Protect core OS components separately.

### 3 · Bundles and versions

Each installation points to one immutable, self-contained build with matching executables, private libraries and resources. Identical bundles may be shared. Keep writable state outside. Installing alongside creates an independent registration and update policy. Updating switches one existing registration. Running processes keep their exact build and resources, so several versions can run simultaneously.

Support explicit selection, exact pins, manual updates, compatible patch or minor updates and publisher channels. Pins block automatic replacement. Keep the previous build for rollback. A rollback copy needs a separate registration to become independently selectable. An active workspace may select tools without changing the user's defaults. Opening a project never installs or executes setup code automatically.

### 4 · Placement and relocation

Present one authorized `@applications` view over managed stores on eligible volumes. Grant each application its own resources. Browsing all installations requires separate authority. Honor an explicit destination or report why it failed and offer alternatives. Otherwise use the configured default, then prefer NVMe SSD, SATA SSD and HDD with adequate space. Exclude removable media from automatic placement unless enabled. Preference changes apply to new installations. Background moves are off by default.

Move a running installation by making a verified bundle durable at the destination and switching only its registration. Preserve scope, pins and defaults. Leave private state in place unless separately requested. Keep offline registrations and defaults. Check volume identity and bundle contents before restoring availability. External installations keep profiles on the host by default. Future portable bundles require explicit opening or registration and fresh authorization on each host. Attaching a drive never runs software or imports privileges.

### 5 · Private profiles

Bind one restricted resolver to the user and installation UUID when needed, including for shared applications. It opens approved categories on demand, conserving launch offers. Start fresh by default. Allow explicit independent clones of compatible data or settings-only imports. Support separate placement, usage reporting, backup and restore.

| Category | Lifetime and cleanup |
|---|---|
| `@settings` | Persistent, backed up by default and independently resettable. |
| `@data` | Persistent, backed up by default and preserved across settings resets. Never evict it to make space. |
| `@cache` | Rebuildable, excluded from backup and safely reclaimable while idle or by coordination. |
| `@temporary` | Private per run, initially RAM-backed. Exclude from backup. Reclaim after last use or crash recovery. |

Ordinary uninstall retains discoverable settings and data. Explicit purge removes only the selected profile's persistent state. Reinstallation requires fresh authority to reconnect it. User documents always use separate grants and survive either operation. Plan quotas, managed logs and a separate credential service with explicit access. Keep secrets out of settings.

### 6 · Discovery

Keep one protected, durable host record per installation with application ID, owner, scope, active digest, commands, location, pin and update policy. Persist each user's defaults separately by installation UUID. Rebuild lookup indexes from committed records, initially in memory. The shell, desktop, application manager and `@applications` share the same authorized view. Protect boot and recovery tools from shadowing.

1. Filter by caller authority. Honor an explicit installation or version, then an active workspace selection, then the user default, then a unique match.
2. Explain the chosen provider, build, location, availability and reason. Support qualified commands. Report an unavailable selection without substitution. For ambiguity, offer an interactive choice or return structured candidates.
3. Revalidate the registration, authority and exact bundle at launch. Retain the build for the process lifetime. Keep package parsing outside privileged init.
4. Repair lost registrations through trusted backups or explicit re-registration. Scanning manifests can assist inspection but cannot recreate ownership, permissions or launch authority. Future associations and desktop search use the same checks.

### 11A · Installation transactions

The publication unit is **one complete registration**. Even across volumes, recovery must expose a complete old or new installation. A first installation can remain absent.

1. Check peak space on both volumes. Stage privately, verify and seal the bundle, and persist its files, directory entries and metadata. If space runs out, preserve the working installation.
2. Atomically create the registration if absent or replace its expected revision. Publish build, location, commands and rollback reference together. Reject stale writers and acknowledge success only after durable publication.
3. Give each operation a unique token. After a lost reply, reopen by identity and reconcile the revision and token before retrying. Serialize further changes while reconciling or report an unresolved result. A committed destination that goes missing is offline.
4. Coordinate cleanup with staging and launch. Retain builds needed by any installation, running process or rollback record. Defer reclamation when references are uncertain.

The planned user-space operation journal records identity, source, destination, progress and outcomes for resumable copies, safe cancellation and repeatable recovery. Bundle rollback alone cannot undo a private data migration. Define that recovery policy separately.

## 028 · Separate each terminal session from its view

**Accepted · Graphical terminal architecture.** Run an independent user-space service per terminal session. It owns the application's input and output endpoints, terminal state, cursor and any retained history. The command shell owns the current command and job control. The compositor selects the focused window. Inside that terminal the session enforces [foreground ownership](#033--give-each-terminal-one-foreground-job-at-a-time). Views receive scoped access to the session's display state and their own surfaces. Keep session control, input and output permissions separate.

The session and running programs can continue while the window is closed, replaced or being redrawn. Keep resource use bounded and allow output to progress without a viewer. Revoke obsolete view grants. Attach an authorized replacement with a [complete, versioned snapshot](#036--version-terminal-snapshots-and-redraw-changed-regions) and require fresh focus before routing input. Start with one local view at a time. This adds a process per session and requires synchronization and lifetime management. A failed session service or a reboot remains a separate failure case.

**Grid window lifetime.** On the [normal Q35 image](../manual/12-terminal-and-input.md#keymap-and-shortcuts), Ctrl+W closes the focused view. Keep its terminal process, shell, foreground application and document state alive. Suspend input and record detachment in the session. [Revoke the view’s bindings, snapshot and paint grants](#065--keep-window-control-independent-of-renderer-progress) without waiting for the view to exit. Collect the task on completion before reusing its role. The compositor releases the slot and clears both images. A remaining live window moves to the center with its own grants and takes focus [after presentation](#060--activate-input-after-the-selected-frame). A requested close identifies a single successor, so typing can continue without another shortcut. Failed panels stay inactive and input loss still requires recovery. An empty desktop shows the Ctrl+Enter shortcut. Ctrl+Enter reopens a detached window with a complete snapshot. From an empty desktop, reopen the last selected terminal first. If the supervisor also restarted, use the first slot. After reopening, Ctrl+] explicitly restores input. A clean, requested close consumes no crash retry. Ctrl+T prioritizes [retrying a failed view](#061--contain-repeated-view-failures). Otherwise it replaces the selected view.

**Why keep the slot stable.** A single remaining window can belong to either session. Renumbering the right window after closing the left would change the identity used for input, painting and recovery. Moving only its rectangle preserves those boundaries. This keeps the session and its reserved recovery capacity in memory while hidden. Ending a job is separate from closing its window.

**Application impact.** A shell failure still gets a fresh command buffer. A program continues writing to its usual terminal while hidden. Its next read can wait for focus on the same grant. Developers can test ongoing output and an unfinished edit through reattachment without implementing a window manager or replaying commands. [Grid and flow diagnostics](../../tools/test_display.py#L394) share the private snapshot protocol. [Live resizing](#038--let-the-session-control-grid-resizing), scrollback, expiry, concurrent views and remote attachment remain post-MVP.

## 029 · Separate terminal text from interactive operations

**Accepted · Native terminal protocol.** Give ordinary applications a plain UTF-8 stream through WRITE. Keep it redirectable. Escape sequences in text carry no terminal commands. Grant interactive operations separately through typed, versioned messages. Keep input, editing, view access and session administration independent. Provide a common baseline across graphical terminals. Applications can use plain output without implementing a graphical protocol.

The session orders text and operations, validates requests before applying them and bounds pending work. Keep formatting and the affected text together in atomic updates. Give foreground tools scoped control over their editing area. Bind input and editing grants to the [current foreground activation](#033--give-each-terminal-one-foreground-job-at-a-time) and revoke them when it ends. Translate [keyboard input](#024--qualify-hardware-by-profile) into committed text, editing actions and requested key events. A future VT adapter can translate in user space.

Simple tools can print untrusted text without giving it editing authority. Interactive programs gain explicit operations without embedding them in logs and pipes. This requires rules for ownership, application fallback, partial writes and background output during full-screen updates.

**M4 implementation · [Clear the current grid](../manual/13-shell-and-commands.md#clearing-the-screen).** The shell asks its foreground controller for a separate, short-lived TERMINAL_CLEAR grant. The runtime acquires, uses and closes it on demand. The terminal accepts it only during an active read phase. It commits a blank grid and home position through the normal revision and snapshot path. Keep dimensions, shell history and queued keys. Clearing is a display operation, with no claim to erase stored data. Serial and flow diagnostics have no clear grant.

**Status.** The [normal grid](../code/abi.md#graphical-terminal-io) adds a scoped, atomic replacement of the active ASCII input line and its caret. The session tracks the suffix length so an editor cannot select earlier output. After its first READ, the document editor uses this same grant for five soft-wrapped, numbered rows and an action bar. It supplies the caret in the same request and clears the suffix on normal exit. The [grid and flow diagnostic](../../tools/test_display.py#L394) retains the separate grapheme erase operation. Both validate UTF-8 per WRITE. Serial I/O and redirected sinks retain their own behavior. Rich updates, general editing regions, concurrent writers, resize events and composed input remain open.

## 030 · Support grid and flowing terminal sessions

**Accepted · Terminal types.** Use one terminal application, shell, session service implementation and native protocol. Choose one layout when creating a session. Preserve it through detachment, recovery and reattachment. Switching types selects another session. Keep a single coordinate system within each session.

* **Grid layout is the default.** The session owns logical rows, soft wraps and cursor columns. Use a versioned grapheme width policy shared with applications and views. Keep columns stable across font changes, zoom and reattachment. Only a [resize committed by the session](#038--let-the-session-control-grid-resizing) changes the grid dimensions. Shape neighboring text together within the constraints of the grid. Tools can address an editor cell or redraw a table predictably.
* **Flow layout is optional.** The session owns logical paragraphs and text positions. Each view wraps them for its own width, fonts and zoom using the natural advances of shaped text. Preserve hard breaks. Keep soft breaks local to the view. Prose can reflow without changing what the application wrote.

Preserve UTF-8 in logical order and use extended grapheme clusters as default editing boundaries. Share code for direction, fallback, shaping and drawing across both types. Map visual glyphs to original text for selection and copying. Isolate prompt direction from program output. Make decorative ligatures optional. Keep rendering choices out of the session protocol.

Ordinary programs keep writing plain text. Let interactive tools discover the type through a scoped query. If a tool requires the other type, offer a separate compatible session subject to user preference and grants. Never reinterpret a running session or transfer authority implicitly. This requires two layout policies and compatibility checks, while keeping mixed coordinates out of individual documents.

**Status.** Normal graphical boot selects the grid. The [Q35 diagnostic](../../tools/test_display.py#L394) supports independent grid and flow sessions, a read-only layout query, bounded paragraphs, grapheme erasure, view-local reflow and replacement. It uses provisional widths, bitmap ASCII and hexadecimal placeholders. [Shaper comparisons](../../tools/shape_probe.c) run on the host. The optional [guest shaping experiment](../../tools/test_terminal_shaping.py) exercises [the shared shaper](#032--keep-text-layout-native-and-the-shaper-replaceable) separately from the default grid. Full shaping, bidirectional layout, general Unicode line breaking, font fallback and tool launch negotiation remain post-MVP work.

## 031 · Freeze the v0.1.0 MVP

**Accepted · Released as [v0.1.0](https://github.com/blankglyph/Zosimos/releases/tag/v0.1.0)**

Ship one single-user, keyboard-driven graphical terminal system in an x86-64 QEMU VM. A user can work in two terminals, edit and persist a document, install and control a native program, reboot into the same work and shut down from the guest. Host tools may build the image and example program. Normal use must work with COM1 disconnected.

**Why this boundary.** The shell, storage and graphical tests each demonstrate part of the workflow. Running them together exposes gaps in authority, recovery and persistence that separate demonstrations miss. One VM, software rendering, a virtual keyboard and the existing v1 filesystem keep the release reproducible while limiting hardware and format work.

**Release environment.** [KVM and TCG](#091--qualify-graphical-performance-on-kvm) run the same image. The [manual](../manual/18-roadmap-and-limits.md#182-system-behavior) describes each part of the system and the limits of the tested configuration.

- Use the [diagnostic hardware profile](hardware-profiles.md). The MVP targets sustained 60 Hz during continuous terminal updates at 1920 × 1080 on the supported VM. Qualify complete frames in the graphical window and measure input latency separately. See [memory transport](#084--use-protected-memory-objects-and-bounded-copies). Keep device access isolated as specified for this VM and disclose trusted device limitations. Production and standard development qualification remain separate.
- Keep [sessions independent of views](#028--separate-each-terminal-session-from-its-view), [plain text separate from editing authority](#029--separate-terminal-text-from-interactive-operations) and [grid as the default](#030--support-grid-and-flowing-terminal-sessions). Enforce [foreground ownership](#033--give-each-terminal-one-foreground-job-at-a-time) for the interactive programs in the release. Preserve existing flow tests. Full shaping and further flow features can wait.
- Apply [ADR 027](#027--manage-installations-in-user-space) to the local install, launch and removal path. Publish a verified immutable bundle and complete durable registration, enforce explicit grants and preserve user documents. Broader installation policies are outside v0.1.0.

**Scope freeze.** Limit changes to the requirements of the release, its acceptance test and preservation of isolation. Deferral preserves accepted architecture and existing regression coverage.

**Release rule.** The v0.1.0 tag required repeatable passes of the [entire acceptance test](../manual/18-roadmap-and-limits.md#185-acceptance-test) on the supported configuration and passing isolation and regression suites. Document the configuration and test results. The [terminal](../manual/12-terminal-and-input.md#129-the-terminal-diagnostic) and [storage](../manual/16-testing.md#164-storage-scenarios) diagnostics remain separate.

**Supported workflow.** The [source launcher and boot kit](../guides/getting-started.md) share one [Q35 device configuration](../../tools/mvp_vm.py). Expose only the bootstrap CPU for this single-CPU guest. Extra emulated processors can keep host threads busy after the firmware hands off control. Retain multi-CPU discovery coverage in the display diagnostics. The read-only boot image identifies its writable data volume. The [builder](../../tools/mvp.py) seeds a separately compiled, uninstalled example only when creating a workspace. Packaging always uses a new volume so private documents stay local and installation starts from a known state. The [kit build](../manual/02-build-and-run.md#22-compiler-and-linker-configuration) keeps host paths and debug information out of both images. Development builds retain debugging support. The [acceptance harness](../../tools/test_mvp.py) drives the packaged system through the same virtual keyboard and checks the framebuffer, guest power events and saved data.

## 032 · Keep text layout native and the shaper replaceable

**Accepted · Native layout with a replaceable shaper.** Zosimos owns grid placement, paragraph layout, source mapping, font matching and editing. Use HarfBuzz initially to shape contextual runs for [both terminal types](#030--support-grid-and-flowing-terminal-sessions). Preserve a path to an independent Odin implementation. This work falls outside v0.1.0 under [ADR 031](#031--freeze-the-v010-mvp).

Keep the engine behind a user-space interface. Supply an opaque face identifier, original UTF-8, a byte range, script, language, direction and feature choices. Return glyph IDs, source offsets, advances and placement offsets in bounded caller storage. Separate missing coverage from invalid input, insufficient space and engine failure. Keep engine handles and transient glyphs out of terminal messages, snapshots and the kernel ABI.

The grid and flow layouts can share complex script shaping while enforcing different placement rules. A replacement can be compared against the same text, fonts and source mappings without changing application contracts. Zosimos owns the cost of itemization, line breaking, bidirectional layout, fallback and hit testing. A future custom engine needs its own correctness and resource tests.

**Status.** The [Odin interface](../../shared/shape/shape.odin) runs with a test backend and the [optional freestanding HarfBuzz view](../../tools/test_terminal_shaping.py). It exercises complete single-script lines and a short ordered list of trusted test faces. Font selection and fallback remain open. The font fixtures and mask generator set no production policy.

## 033 · Give each terminal one foreground job at a time

**Accepted · Exclusive foreground ownership with independent interaction contexts · Synchronous job contexts implemented on both grids**

A terminal session keeps a bounded interaction context for each interactive job. A job is one activity and may involve several cooperating processes. A new context begins inactive. At most one job owns interaction in a terminal at any instant. The shell chooses the foreground job under its job-control grant. The user-space terminal service enforces the choice. The compositor independently chooses the focused window under [HW-14](hardware-profiles.md#window-focus-and-keyboard-input). The [input service](#034--run-a-dedicated-input-service-per-graphical-session) interprets keys for that focus interval.

| Lifetime | State and authority |
|---|---|
| Terminal session | Terminal text, scrollback and the job contexts survive view replacement. Views receive only the display state and surface access they need. |
| Interactive job | Its context records its lifecycle and permitted operations. Suspension preserves this context. The shell keeps its command and the editor keeps its draft and caret while they are alive. Termination retires the context. The session can retain a private recovery copy for the launching shell. |
| Foreground activation | On each activation or resumption, issue fresh read and editing grants as authorized. Only explicitly granted processes in the job may use them. Keep one bounded queue for the active job. Undelivered input expires with this activation. |
| Window focus | Only a [visibly focused window](#060--activate-input-after-the-selected-frame) may receive keyboard events. Losing focus cancels held keys, repeat, unfinished composition and queued input. It preserves the foreground job. |

**Authority.** Keep read, write, editing, query, foreground management, session administration and view access independently grantable. An output-only child such as `echo` leaves the shell's input ownership unchanged. Its [terminal output grant](#062--scope-terminal-output-to-the-command) expires on command return. A job's helper processes gain no rights through membership alone. Keep process termination independent of waiting and foreground selection. Use [endpoint revocation](#013--track-endpoint-ancestry-and-handle-generations) and [server-bound rights](#018--bind-an-object-and-its-rights-to-each-test-session) to enforce the boundary in user space.

**Handoff.** Make ownership changes atomic from the clients' perspective. Stop delivery, invalidate the departing activation's read and editing grants including delegated copies, and cancel pending requests. Resolve any accepted work against the old context. Use [input generations](#040--bind-input-generations-to-authorized-targets) to reject stale events throughout the input path, including delayed events arriving after a switch back to the same job. Admit input only when the new owner is ready and the window has valid focus. If a handoff fails, leave interaction unowned until authorized recovery succeeds.

- **Deliberate transitions.** An interactive launch suspends the shell's interaction. Normal exit returns control to the waiting shell. Switching back to a suspended job resumes its context with fresh authority.
- **Unexpected transitions.** If an interactive application exits unexpectedly, restore the shell. If the shell fails, [init starts a replacement](#017--supervise-the-shell-in-init) within its retry budget. Show the recovery state and require deliberate reactivation before accepting input. Consume the reactivation action so it cannot enter the command line.
- **View or compositor loss.** Retain surviving jobs and their contexts. Rebuild the visible scene with fresh view grants and require explicit focus. No pending keystrokes survive the interruption.

**Recoverable errors.** Keep the editor active on a line limit error. Preserve the draft, report the limit and let the user correct the line.

**Rationale.** A shared queue can turn text intended for an editor into a shell command. Clearing one queue misses delayed events and outstanding grants. Permanent queues for suspended jobs can replay stale actions. Keeping job state separately from pending input preserves ongoing work and bounds buffering. The costs are coordinated handoffs, explicit recovery and losing typing ahead across interactive ownership changes.

**Current implementation.** On the normal grid, init grants the supervised shell one [private binding](../../shared/protocol/foreground.odin). The terminal watches shell lifetime through an endpoint that it never calls. The [session](../../user/compositor/foreground.odin) keeps a [bounded stack](../../user/compositor/jobs.odin) of job roles and phases. Synchronous launch and return give each job a single parent. Each controller’s kernel-checked method selects its own context. Only the youngest job may acquire input. The method range accommodates 32 contexts per terminal, matching the current machine’s task table in size. It reserves no task slots.

**M4 implementation.** Before an interactive launch, retire the parent activation, suspend its context and issue a new inactive child controller. A workspace gets only its own controller. For an editor the shell retains the child controller until command completion. It acquires READ and LINE_EDIT for the editor and renews both for each [Save As handoff](#071--let-the-shell-authorize-save-as). An editor context cannot clear or create children. Shells can request a [clear grant](#029--separate-terminal-text-from-interactive-operations) while reading. An output-only launch leaves the stack and queued input alone.

**Return and failure.** The waiting shell resumes its own context. Retire every younger controller and the active grants, including copies, before reuse. This also handles a parent returning across multiple abandoned jobs. A failed launch still requires fresh grants. Unexpected exits require deliberate refocus. Losing the supervised shell retires the whole stack. Keep the single queue tied to the activation. Applications own their live draft, history and directory. A [recovery copy](#079--keep-a-private-recovery-copy-in-each-terminal) survives the editor independently of the input grants. [Verification](../../tools/test_grid.py#L1112) covers the synchronous path. [Deliberate cancellation](#063--limit-process-control-to-authorized-commands) restores fresh rights even for a stopped output-only command. Ordinary output-only completion preserves typeahead.

**Application impact.** The [runtime](../../shared/native/foreground.odin) obtains the controller method from the handle and requests an activation pair. The [launching shell](../../user/shell/namespace.odin) handles grant transfer, waiting and resumption. An editor author uses the same reader and line editor in any nesting level, keeps the document draft locally and handles closure. No application has to manage stack indices, input generations or window focus. Version 5 of the private controller protocol includes tracking, restart, picker rotation and draft recovery. The application input messages are unchanged.

**Release scope.** Apply foreground ownership to the shell, nested workspace, editor and any authorized interactive application in [M2–M7](../manual/18-roadmap-and-limits.md#182-system-behavior). General background job management, multiprocess job orchestration and user commands for suspending and resuming jobs remain post-MVP.

## 034 · Run a dedicated input service per graphical session

**Accepted · Dedicated user-space input service · One boot grid and two diagnostic windows**

Run the common [HW-14 keyboard service](hardware-profiles.md#window-focus-and-keyboard-input) in its own trusted process. All windows in a graphical session share it, including terminals with independent shell sessions. Keep the driver, input service, desktop supervisor and compositor in separate address spaces.

| Component | Responsibility |
|---|---|
| Keyboard driver | Own device access, normalize hardware events and provide the device key stream to the input service. |
| Input service | Interpret layouts and modifiers, [schedule key repeat](#044--schedule-key-repeat-in-the-input-service), coordinate composition, resolve shortcuts and cancel stale input. Provide physical key events to authorized controls and committed text or editing actions to text clients. |
| Compositor | Select the visibly focused window from the live scene and coordinate focus changes with the input service. |
| Terminal session | Enforce [the current foreground activation](#033--give-each-terminal-one-foreground-job-at-a-time) and its read and editing grants within the selected terminal. |
| Application | Interpret its authorized input. Shortcut handlers receive only their named actions. |

**Delivery and recovery.** Limit the driver’s key stream to the input service. Let [authorized recipients pull input](#042--let-recipients-read-input-when-ready) when they have capacity. Granting a shortcut never grants unrelated keystrokes. A consumed shortcut triggers its action once and suppresses the corresponding text. Keep releases, cancellation and trusted controls independent of [space in the recipient’s queue](#041--keep-controls-responsive-when-input-queues-fill). Bind each [input generation](#040--bind-input-generations-to-authorized-targets) to the current focus and foreground activation. Cancel held keys, repeat, unfinished composition and delayed events when their target expires. If the input service or compositor fails, stop delivery, discard stale input and establish fresh grants and valid focus before resuming. Preserve surviving applications and terminal contexts. Under [ADR 035](#035--separate-exit-monitoring-from-desktop-recovery-policy), init reports an input service exit to the desktop supervisor, which coordinates replacement.

**Rationale.** A shared service keeps keyboard behavior consistent across desktop shells and confines access to the device stream. The compositor can restart without rebuilding the input service, and translation can recover without replacing the renderer. This costs another task, interprocess communication and explicit coordination during focus changes and recovery.

**Current implementation.** [Init](../../user/init/desktop.odin) launches a dedicated input process from the grid binary. Only this role receives key events and the driver reset grant. The [desktop](../../user/compositor/desktop.odin) consumes named actions, the scene controls focus and the terminal pulls text and status. The [normal grid](../manual/12-terminal-and-input.md#122-wiring-on-the-normal-graphical-boot) and [two-window diagnostic](../../tools/test_grid.py#L2892) both use two independent sets of grants. The service watches both the desktop and compositor lifetimes. Closure takes precedence over a simultaneous key, repeat or read. A new hit test on the validated scene resets the driver stream, discarding input and shortcuts from the previous interval. Each client can arm only its own reader. Application code continues to use its ordinary input grant and needs no window ID, focus tracking or driver access.

**Release scope.** [M2](../manual/18-roadmap-and-limits.md#m2--keyboard-input) covers the US layout, modifiers, essential shortcuts, editing keys, repeat, cancellation and access checks. M3 exercises two live shells and [service recovery](../manual/12-terminal-and-input.md#128-recovery). M7 stresses failed launches and incomplete bindings. Additional layouts, advanced composition, configurable shortcuts and further device classes remain post-MVP.

## 035 · Separate exit monitoring from desktop recovery policy

**Accepted · Shell and desktop supervision · Implemented for the Q35 grid**

Under the [system-wide init rule](#037--keep-init-minimal-and-responsive), init retains the one-use wait handles for the supervised command shells, desktop supervisor, [input service](#034--run-a-dedicated-input-service-per-graphical-session) and compositor. It collects each completion once. The desktop supervisor owns graphical recovery policy, the last committed layout and the lifecycle of individual views. Keep both roles in user space, independent of the replaceable graphical shell.

| Process that exits | Who observes it | Who decides what happens next |
|---|---|---|
| Supervised command shell | Init | Init applies the [shell retry policy](#017--supervise-the-shell-in-init) to the affected terminal. Preserve other sessions and require deliberate reactivation. |
| Desktop supervisor | Init | Init starts a replacement within a bounded retry budget and makes current service identities and outstanding exits available to it. |
| Input service or compositor | Init | The desktop supervisor uses the exit report to request a replacement through init and coordinate reconnection, redraw and focus. |
| Terminal view | Desktop supervisor | A requested close leaves the view detached. On failure the supervisor revokes stale view grants and attaches a replacement within the [per-window budget](#061--contain-repeated-view-failures). The terminal session survives exhaustion. |

**Reliable handoff.** Keep bounded records in init that distinguish each service instance and retain unacknowledged exits across supervisor replacement. [Publish readiness](#052--combine-synchronous-calls-with-waitable-operations) while reports are pending. The authorized supervisor fetches and acknowledges them. Init continues to serve unrelated work throughout. The replacement supervisor reconciles those records with surviving clients before acting. Only the current desktop supervisor may request an input service or compositor replacement, using a grant scoped to the service and graphical session. Retrying a report or replacement request must never start a duplicate service. Reject stale requests from an earlier supervisor or service instance. Reserve monitoring capacity before launch and report exhaustion without losing track of a running service. Keep the launcher responsive while a supervisor is absent or stalled.

**Recovery.** Stop input when the target can no longer be validated. Preserve surviving applications, [foreground job contexts](#033--give-each-terminal-one-foreground-job-at-a-time) and terminal sessions. After supervisor loss, identify surviving views and retire stale view grants before attaching replacements. Restore the [last validated layout](hardware-profiles.md#compositor-failure-recovery) where available, issue fresh scoped grants, request complete redraws and require explicit focus before resuming delivery. Report exhausted retries through trusted recovery. Monitoring an exit grants no authority to terminate a process or inspect its input.

**Rationale.** A [wait handle has one owner](../code/abi.md#capability-transfer-and-cleanup). Losing that owner can abandon the status of a service that keeps running. Keeping core waits in init preserves observation across desktop supervisor failure while keeping window state and policy outside the system launcher. The cost is a reliable notification and reconciliation protocol within the current [32 tasks and 32 handles per task](#004--allocate-at-launch-and-take-turns).

**Application impact.** A terminal editor keeps its unsaved draft and cursor while the session and view handle display recovery. Its developer tests that work survives and delayed keys cannot edit the draft after recovery. The editor needs no service waits, restart privileges or code to replay commands. A graphical client drawing its own surface must also be able to redraw it from its own state after reconnection.

**Current implementation.** [Init](../../user/init/supervisor.odin) watches [both sessions](#083--contain-session-loss-to-one-terminal), their shells, the desktop and core services in one wait. A due retry never excludes other exits. Each shell has its own wait, [diagnostic queue](../../user/init/reports.odin), deadline and replacement count. Exhausting one budget leaves the other shell and its grants intact. Only the current desktop can [request another attempt](#081--allow-one-user-requested-shell-retry-in-the-original-terminal) for a stopped graphical shell. Serial boot uses the same loop with one shell.

**Window startup.** Init starts both terminal processes and shells on the grid path. Only the first view opens at boot. Both sessions are ready before an ordinary program can consume their task slots. This simplifies admission and keeps window placement in the desktop, at the cost of memory for a second shell and session before first use. Ctrl+Enter shows the second grid on a wide enough display. Ctrl+] switches through compositor hit testing. Ctrl+T retries a failed view or replaces the selected view. A replacement requires explicit focus.

**Desktop recovery.** Give the desktop its own initial attempt and three automatic replacements, using the shell backoff rule. [The input service and views](../../user/compositor/boot_input.odin) observe closure of a desktop lifetime endpoint. Input stops and the old views exit. Init watches input control directly and keeps an endpoint to the live compositor alongside its exit wait. A [successor desktop](../../user/compositor/desktop.odin) receives fresh grants, checks surviving sessions’ window states and any loss panels and sends one validated layout to the compositor. It requests fresh paint endpoints and complete snapshots for open windows only. The compositor revokes the previous endpoints and cancels incomplete frames. This [restores both windows](../manual/11-graphics-and-display.md#115-layout-and-compositor-recovery) without restarting the shells.

**Service replacement.** Only the current desktop gets the two private [replacement methods](../code/abi.md#graphical-terminal-io). Init revokes them on desktop exit. Each service gets one initial launch and at most three automatic replacements per boot. The desktop reads the retained report and requests replacement using that exact instance. Zero is valid only for the initial scene. Init installs the wait and consumes the report in one turn before returning a fresh control or action grant. Failed construction leaves the report pending. This closes the gap where a desktop could acknowledge an exit and die before requesting a restart. The successor inherits either a live grant or a pending report. [Checks on Q35](../../tools/test_grid.py#L1448) cover both outcomes.

**Shared service exhaustion.** Preserve the final reports and the reservations of the desktop, input service and compositor. Suspend interaction and offer [one user-requested attempt](#082--retry-a-stopped-desktop-through-the-boot-devices) through the surviving boot devices. Never restart the VM automatically.

**Rebuilding the grid.** Each terminal remembers whether its view is new, open, deliberately closed or [awaiting a manual retry](#061--contain-repeated-view-failures). Only a new first terminal opens by default. On takeover the desktop starts a new layout generation and derives the empty, centered or paired layout from both records and the current extent. A [close recorded before supervisor loss](../manual/12-terminal-and-input.md#keymap-and-shortcuts) takes precedence over stale pixels in a surviving compositor. The scene retires old paint grants and staging images before attaching views. Each surviving view paints a complete inactive frame. Preserve explicit placement records before supporting arbitrary moves. No pixels, commands or keys enter the recovery record.

**Input loss.** Init retains keyboard control to issue fresh driver grants. A [replacement input service](../../user/compositor/boot_input.odin) binds both terminal routes, including a hidden terminal. The scene alone can fetch a replacement focus endpoint. Jobs keep their reader and editor grants while input is absent. After rebuilding a scene, the desktop resets focus before accepting new actions. If the scene survived, the desktop binds the new grant before painting the inactive indicator and handles shortcuts after that repaint. Ctrl+] is required to resume delivery.

**Release scope.** [M2](../manual/18-roadmap-and-limits.md#m2--keyboard-input) assigns the input service wait to init. [M3](../manual/18-roadmap-and-limits.md#m3--window-management) connects the remaining monitors and desktop recovery for two terminals. [M7](../manual/18-roadmap-and-limits.md#m7--lifecycle-and-reliability) exercises supervisor loss, concurrent faults, stale requests and retry or handle exhaustion. General driver restart and hang detection remain post-MVP.

## 036 · Version terminal snapshots and redraw changed regions

**Accepted · Terminal snapshots and redraws · Implemented for the MVP grid**

The [session](#028--separate-each-terminal-session-from-its-view) owns logical text, the session type and caret state. The view renders that state and wraps flowing text locally. The compositor combines surfaces and sends changed regions to the display. Keep the choice of how much text to transfer independent of how many pixels to redraw.

**Revision rule for the full snapshot.** Start each live session at revision 1. Advance once per committed change to the visible UTF-8 bytes, used rows, soft wraps, output position or caret. This includes moving the caret when retiring a foreground editor. Ignore unused storage, changes only to editing authority, failed requests, repeated reads and view-local focus or reflow. A detached session still advances, even when several writes return the text to an earlier value. A revision has meaning only within the session named by the snapshot grant. It conveys no authority and says nothing about what pixels reached the display.

**Session to view.** Give each authorized attachment a complete, consistent snapshot first. Identify its content revision separately from the transfer ID used to assemble replies. A later request may name the revision the view holds. Return changes from that exact base to a new revision, including caret movement, changed or removed [grid rows or flow paragraphs](#030--support-grid-and-flowing-terminal-sessions) and any affected wrap information. The session may always return a fresh full snapshot, especially when it is smaller or simpler. Bound retained changes and outstanding work. A slow or detached view must never hold up writers.

**Validation and recovery.** Validate the session, attachment, layout, dimensions and base revision before applying a change. Commit only a complete, validated update. Discard stale replies and recover with a full snapshot if the base is unavailable or synchronization is lost. On reattachment or [compositor replacement](#035--separate-exit-monitoring-from-desktop-recovery-policy), refresh from the session and publish a complete first frame under fresh grants. Never replay application writes to reconstruct the screen.

**View to display.** Compare against the last presented state, including when the view receives a full snapshot. Repaint both caret positions and any affected text, focus indicator or background. Extend the region for shaping, wrapping, scrolling and reflow. The compositor validates surface-local bounds, accounts for overlap and newly exposed areas, and recomposes the affected regions. Merge regions or redraw fully when that is safer or cheaper. Only update part of a buffer if untouched pixels are known to match the required base. Follow [HW-11 publication and release](hardware-profiles.md#surface-buffer-transport) throughout.

**Why advance on commit.** Counting reads would treat a refocus as a text change and miss intermediate edits made while hidden. Counting every successful request would also invalidate unchanged content. [Comparing the staged change](../../shared/terminal/session.odin) costs at most one pass over the used rows. It gives future redraws a reliable base without retaining a change history or asking applications to report damage.

**Rationale.** With a full redraw, even a one-reply caret update repaints the entire window. Selective redraw targets that work. Incremental replies can also reduce copying when only part of a larger screen changes. The cost is tracking revisions, invalidating affected pixels and testing against a complete redraw. A terminal editor still sends [text and authorized edits](#029--separate-terminal-text-from-interactive-operations). Its developer can test a caret move without implementing snapshot recovery, pixel tracking or surface management.

**Current implementation.** [Version 5](../manual/12-terminal-and-input.md#125-snapshots) freezes a full grid or flow snapshot. The session issues a new transfer ID for each read and repeats its frozen revision in every packet. The [view](../../user/compositor/terminal_demo.odin) rejects replay, revision regression and conflicting content at the same revision. It restarts an invalid transfer once from row zero before applying the existing failure policy. Attachment and compositor replacement always fetch a complete snapshot and paint a full frame, even at an unchanged revision. The bitmap view compares glyphs and the caret against its last successful presentation. After clearing a changed span it sends only the [ink bounds](../../shared/terminal/grid.odin) of each ASCII bitmap. The opaque, nonoverlapping grid can [pack solid areas into fills](../../user/compositor/damage.odin) from the published front, including after a full redraw or move. This reduces synchronous calls when scrolling without trusting stale display contents. Overlapping surfaces still require composition in stacking order. The [compositor](#065--keep-window-control-independent-of-renderer-progress) owns the header and visible caret. Unchanged content needs no ordinary frame. An explicit selection requires a tagged presentation even if the pixels of the content are unchanged. A partial acquisition names the last released frame on the same grant. The compositor repairs staging from the front using [the previous frame’s changed rectangles](../../user/compositor/damage.odin), including abandoned writes. If staging has no known base it copies the complete front. An unrecognized sequence causes the view to rebuild fully. Only successful paints contribute content damage. The compositor also updates affected decorations and caret positions. Compose all covering layers and fall back to the full surface when the bounded list fills.

**Why track two bases.** A session can advance while detached. A focus change can alter pixels without advancing the text revision. Keeping the [last presented grid](../../shared/terminal/grid.odin) and the compositor’s released sequence separate lets the view handle both cases. The compositor already needs the damage list for presentation. Reusing it to repair stale staging avoids copying an entire window on each acquisition while preserving the single-writer, complete-frame rule. Applications supply text and caret edits through existing grants. No application tracks invalid rectangles, buffer age or display recovery.

**Release scope.** [M3](../manual/18-roadmap-and-limits.md#m3--window-management) uses versioned full snapshots and selective painting, composition and display for the fixed bitmap grid. [Pixel comparisons](../../user/compositor/damage_test.odin) and [loaded focus checks](../../tools/test_contention.py) cover this path. Keep full rendering for shaped and flowing text. Incremental snapshot transfers, reflow optimization and live resizing fall outside v0.1.0.

## 037 · Keep init minimal and responsive

**Accepted · Minimal persistent init with distributed policy · Implemented for the MVP paths**

**Init** bootstraps trusted services, retains process creation authority, validates launch requests and distributes explicit grants. It owns the one-use waits needed for recovery to survive supervisor loss, collects each exit once and retains bounded records until acknowledged. It restarts the [supervised shells](#017--supervise-the-shell-in-init) and essential supervisors within their retry budgets and reports exhaustion through a trusted recovery path.

**Recovery capacity.** Before admitting a protected role, [reserve its running and replacement needs](#056--reserve-recovery-capacity-for-each-supervised-role). Retain the reservation across retries. An ordinary launch cannot consume it even while the role is between instances.

**Subsystems** own their configuration, dependencies and recovery decisions. Under [ADR 035](#035--separate-exit-monitoring-from-desktop-recovery-policy), the desktop supervisor coordinates graphical replacement, layout and focus. Storage services own volume and collection policy. [Application services](#027--manage-installations-in-user-space) own package parsing, registration and discovery. Give each supervisor only the grants it needs. Observing an exit conveys no authority to inspect or terminate a process.

**Responsiveness.** If any service stops responding, init must continue to accept and complete unrelated authorized launches, collect other exits and advance independent recovery. This applies during startup, normal operation and shutdown to work still permitted in that phase. Never make progress depend on a peer accepting a call, returning a reply, acknowledging an exit or draining diagnostics. Bound pending work and reserve monitoring capacity before launch. On exhaustion, report the affected operation's failure without losing a required exit, duplicating a service or bypassing a grant check. A missing reply alone proves neither exit nor failure of an accepted operation.

**Rationale.** Init survives the loss of a supervisor that would otherwise take its unique waits with it. Keeping specialized decisions outside this essential task limits the code whose failure can halt the system. The cost is explicit handoff, bounded state and reconciliation after replacement. The [synchronous call](#005--give-applications-narrow-handles) mechanism can block even after a readiness check. For exit reporting, [ADR 052](#052--combine-synchronous-calls-with-waitable-operations) places the records in init and makes the supervisor the caller. A timeout alone would still suspend unrelated work until expiry. Use the existing waitable request slot for each read-only boot probe, with independent receives and recovery in the same wait. A second boot supervisor would require transferring device authority and monitoring its own failure without improving that progress.

**Application impact.** An editor uses granted document and presentation operations. Its developer can test that a stalled save leaves the draft intact and that another authorized client can still launch a tool. Services and the runtime handle shared recovery and explain unavailable dependencies. The editor needs no supervisor protocol or restart authority and must [resolve an uncertain save](#025--publish-complete-saves-and-preserve-volume-bindings) before retrying.

**Current implementation.** [Init](../../user/init/main.odin) loads the boot bundle, configures roles and resolves collection names. It still knows [volume bindings](../../user/init/storage.odin) and runs [display and keyboard probes](../../user/init/probe.odin) with one absolute two-second deadline each. Start storage independently. While a query is outstanding, continue servicing authorized calls and recovering providers. Skip a nonresponsive display when constructing the serial fallback. A console announces readiness in the normal dispatch loop. The [console and terminal pull diagnostics](../../user/init/reports.odin) through a private grant. Unread messages no longer stall recovery. [Service replacement](#035--separate-exit-monitoring-from-desktop-recovery-policy) uses local launch and grant operations in init. The services handle binding and redraw outside its event loop. [Installed execution](#installed-command-execution) adds bounded mapping calls and a live-build query. [Guest power preparation](#078--require-a-live-storage-barrier-before-guest-power-changes) keeps provider waits outside init.

**Release scope.** Apply the boundary to new M2–M3 supervision and M5–M6 storage and launch work. [M7](../manual/18-roadmap-and-limits.md#m7--lifecycle-and-reliability) must demonstrate independent progress while a peer withholds a reply. Broader subsystem separation and general hang detection remain post-MVP.

## 038 · Let the session control grid resizing

**Accepted · Session-controlled resizing with a fixed-grid fallback · Fixed grid implemented, live resizing pending**

The [terminal session](#028--separate-each-terminal-session-from-its-view) owns its committed rows and columns. The view owns the visible portion of that grid. Window placement, font changes, zoom and reattachment alone leave the grid unchanged. [Flow sessions](#030--support-grid-and-flowing-terminal-sessions) retain logical paragraphs and wrap them independently in each view.

**Resize authority.** Give at most one attached view explicit authority to propose a new grid size. Revoke that authority on detach or replacement. Reject stale or unauthorized proposals. A snapshot, size query, focus or ordinary WRITE grant carries no resize authority. The session checks the requested dimensions against its resource limits, the active application’s layout requirements and any unfinished edit. Keep cell dimensions, UTF-8 storage, editable line length and [surface memory](hardware-profiles.md#surface-buffer-transport) as separate limits.

**Commit or retain.** Preserve text, hard breaks, prompt boundaries and the logical caret when rewrapping soft lines. Commit dimensions and content together at a new [snapshot revision](#036--version-terminal-snapshots-and-redraw-changed-regions). Notify interested applications only after a successful size change. Rebuild the view from a complete snapshot and redraw at the new size. If a fixed layout is required or the change cannot be made safely, report the reason and retain the previous grid, revision, edit limit and draft. A smaller view pans to keep the caret visible.

**Rationale.** Losing one visible row can prevent a valid command from fitting. Separating the grid from the viewport lets a larger window benefit adaptive tools while keeping fixed layouts usable on smaller outputs. The cost is validating resize requests, coordinating size events with edits and testing both acceptance and fallback.

**Application impact.** An editor can query the committed dimensions through a read-only grant and lay out its document again on a committed size event. It retains its draft and tests caret position across a change. The session and view handle proposal ordering, viewport movement and redisplay. Plain text writers need no size protocol.

**Current implementation.** The [boot session](../../user/compositor/terminal_session.odin#L11) derives a fixed 44 × 8 grid from [660 × 344 pixels](../../shared/protocol/terminal.odin#L10). The [layout query](../../shared/protocol/terminal.odin#L24) identifies grid or flow. Both windows [preserve a full 256-byte command and wrapped caret](../../tools/test_grid.py#L2862) through view and scene replacement. The query does not return committed dimensions. Live resize requests, size events and viewport panning remain unimplemented.

**Release scope.** Keep 44 × 8 for each [M3](../manual/18-roadmap-and-limits.md#m3--window-management) terminal, including across view and compositor recovery. Preserve the current 256-byte command capacity. [Budget pixel storage separately](#039--allocate-private-memory-separately-at-launch). Live resizing, size negotiation and the movable viewport remain post-MVP.

## 039 · Allocate private memory separately at launch

**Accepted · Surface storage for two terminals · Implemented in ABI 19**

An authorized process can receive a bounded region of zeroed, private, read/write, non-executable RAM at launch. Keep this region separate from the executable, stack, guard and other mappings. Retain the [existing image limit](#004--allocate-at-launch-and-take-turns). The first use is the compositor’s working storage for two [44 × 8 terminals](#038--let-the-session-control-grid-resizing).

**Authority and lifetime.** [Init](#037--keep-init-minimal-and-responsive) validates the launch authority and permitted budget. An image name or a size supplied by a caller grants nothing by itself. While the child is being built, the kernel checks authority, bounds, arithmetic and overlap, allocates the pages and accounts for the frames and page tables. Expose only the approved virtual range to the child. Fail construction cleanly if the region cannot be supplied. Reclaim all private pages and associated tables on abort, exit or fault. A replacement gets freshly zeroed storage.

**Compositor.** Keep pixel storage out of the common grid image. On the Bochs path only the compositor receives the surface allocation. It divides the budget between private front and staging images, accounts for each window and preserves existing frames if a new surface cannot fit. Keep graphics policy in the compositor. Continue using [bounded copies and explicit release](hardware-profiles.md#surface-buffer-transport), [selective redraw](#036--version-terminal-snapshots-and-redraw-changed-regions) and [recovery from live clients](#035--separate-exit-monitoring-from-desktop-recovery-policy). The allocation conveys no shared mapping, device or DMA authority.

**Rationale.** Two full window pairs exceed the [image budget](../manual/11-graphics-and-display.md#116-memory-budget). The old image also allocated unused pixel arrays in the input service, desktop supervisor and terminal session. Separate allocation preserves the window layout and lets other authorized services use the same memory mechanism. It costs extra mapping, accounting and failure handling at launch.

**Application impact.** An editor can keep its draft and use its existing terminal grants. Its developer can test a failed second window without managing pixel storage or physical pages. The compositor reports the resource error and leaves the first window usable.

**Current implementation.** [Init](../../user/init/main.odin) assigns the surface budget only to the scene started through the desktop’s private launch method. [START](../code/abi.md#program-entry) takes a page count in its fourth argument. Only init with control of a child under construction can request a nonzero count. The kernel writes the approved count into the read-only startup record. Public launch requests cannot select this role or supply a count.

[The kernel](../../kernel/memory.odin) uses a fixed base at `0x40400000` and a 1,024-page limit. This 4 MiB ceiling fits two leaf tables in unused address space and leaves the ELF limit intact. It avoids address selection and dynamic growth. Only requested pages and their tables consume frames. The [Bochs grid compositor](../../user/compositor/experiment.odin) reserves [666 data pages and two tables](../manual/11-graphics-and-display.md#116-memory-budget) for four images, even with one window. It rejects a third window before issuing a grant. Both the diagnostic editors and [two supervised shells](../manual/12-terminal-and-input.md#122-wiring-on-the-normal-graphical-boot) use the allocation. The [paired grid](#088--transfer-window-damage-in-bulk) instead charges the two fronts to the scene and each working image to its own view.

**Release scope.** [M3](../manual/18-roadmap-and-limits.md#m3--window-management) uses this allocation for two simultaneous terminals. On close, revoke the surface endpoint and wipe both images before reusing the slot. Keep the bounded allocation until the compositor exits. [Failed private mapping](../../kernel/memory.odin) leaves a non-runnable child. Abort walks all present entries, including a partially filled table, and restores the role balance. The [diagnostic kernel](../../kernel/memory_probe.odin) checks reclamation across repeated launches. Growing this private region and GPU buffers remain outside this decision. [ADR 084](#084--use-protected-memory-objects-and-bounded-copies) treats protected CPU buffers separately.

## 040 · Bind input generations to authorized targets

**Accepted · Capabilities and generations with optional sequencing · Q35 focus and foreground handoffs implemented**

| Check | Purpose |
|---|---|
| Capability | Verify authority to supply or receive input. Enforce the [foreground job’s grants](#033--give-each-terminal-one-foreground-job-at-a-time), including revocation of delegated copies on ownership change. |
| Generation | Identify one uninterrupted delivery interval for a device group. Require a match with the current window focus and, in a terminal, the current foreground activation. |
| Optional sequence number | Track order within a generation for diagnostics, gap or duplicate detection where useful. A sequence number cannot establish freshness across handoffs. Neither number grants permission. |

**Handoff.** Stop delivery when focus or the active job changes. Cancel the reader’s held keys, repeat, pending shortcuts and unfinished composition. Resolve accepted work against its original context. At the handoff, the driver discards prefetched input and any completed events already visible in its device queue, then starts a fresh generation. The driver needs no window or job identity. The [input service](#034--run-a-dedicated-input-service-per-graphical-session) binds the generation to the compositor’s validated focus and the terminal’s active job. Resume only once the target is ready and authorized. A failed handoff leaves delivery stopped. [Loss of intentional input](#041--keep-controls-responsive-when-input-queues-fill) also ends the affected generation, even if focus and the job stay the same.

**Delayed input.** Preserve the originating generation through queues, retries, translated text, editing actions and repeats. Reject obsolete work before it can affect the current target. Keep generations separate. Never relabel a queued event when reading it. Returning to the same window or job starts a new interval. Focus loss preserves the job context. Resuming a suspended job requires fresh grants. After a fault, consume any required [reactivation action](#033--give-each-terminal-one-foreground-job-at-a-time) separately from application input. On restart or counter exhaustion, prevent identity reuse while old work could still arrive.

**Rationale.** A key can arrive late through a valid endpoint. A matching generation cannot authorize an untrusted sender. Independent checks cover both cases. A repeat inherits the original press’s generation, even if a timer fires after the switch. This avoids a global sequence across devices or waiting for every queue to drain. The cost is coordinating the driver boundary and preserving the generation at every stage.

**Application impact.** An editor handles its granted input and keeps its draft across focus changes. Its developer tests that holding Backspace through a switch stops deleting text. The services and runtime handle stale events, timers and generation checks without exposing driver queues or counters to the editor.

**Current implementation.** The [compositor](../../user/compositor/experiment_input.odin) alone selects focus and starts the new interval [after presentation](#060--activate-input-after-the-selected-frame). The terminal can pause or replace the reader within that focus. It retires the old grants and clears buffered input before issuing the next pair. The first valid READ after the new prompt resets the [driver](../../user/keyboard/main.odin) and binds the [input service](../../user/compositor/input_service.odin) to a fresh generation. This boundary discards input held anywhere during launch. A shell loss also retires delegated control. Unresolved input loss or an unexpected return requires Ctrl+] through the trusted focus path.

For [two recipients](../../tools/test_grid.py#L2892) a focus switch cancels the previous queue, held keys and repeat before activating the selected reader with a fresh generation. A background reader can prepare for its next turn without resetting the selected reader’s device stream. A failed reset stops delivery. At the last positive driver generation the next reset ends the driver before reusing an identity. Init detects the exited driver while collecting the input service, retires the input role and reports a disabled keyboard through the boot display. A new input service cannot reset an absent device. The US layout keeps Caps Lock across the switch and clears the reader’s held modifiers.

**Desktop focus navigation.** Hold Ctrl and tap ] once per switch. The input service tracks this gesture separately from application input until Ctrl is released. Remembering Ctrl alone could miss a release discarded by a reset. A [versioned reset](../code/abi.md#graphical-terminal-io) samples the last batch at the same boundary so the service can account for releases and distinguish new taps from repeat reports. Keep up to one ring of additional switches within the same desktop and scene. Discard all other events in that batch. A foreground handoff or service loss cancels the gesture.

**Release scope.** [M2](../manual/18-roadmap-and-limits.md#m2--keyboard-input) requires capabilities, the driver boundary, generation checks and cancellation on the virtual keyboard path. Ordered delivery can omit sequence numbers. [M3](../manual/18-roadmap-and-limits.md#m3--window-management) verifies switching between live terminal jobs, [M4](../manual/18-roadmap-and-limits.md#m4--shell-and-process-control) exercises interactive jobs in one window and [M7](../manual/18-roadmap-and-limits.md#m7--lifecycle-and-reliability) checks recovery. Additional devices and advanced composition remain post-MVP.

## 041 · Keep controls responsive when input queues fill

**Accepted · Independent controls and bounded input queues · Two grids**

The [input service](#034--run-a-dedicated-input-service-per-graphical-session) must keep processing key releases, modifier changes, trusted shortcuts and cancellation even if the focused application stops reading. A focus switch must be able to complete while that reader is still stalled. Keep [pending input](#042--let-recipients-read-input-when-ready) bounded per active target, including retries. Publish cancellation and unresolved input loss through [independent status](#043--publish-input-status-separately-from-queued-keys). The trusted warning must work even when the terminal stops reading.

| Condition | Required behavior |
|---|---|
| Brief stall | Preserve accepted text and editing actions in order. Suppress additional automatic repeats first. Keep distinct physical taps, even of the same key. Never replay skipped repeats in a burst. |
| Focus or job changes | Follow the normal [handoff](#040--bind-input-generations-to-authorized-targets). Discard pending input for the old generation and preserve the job’s existing work. |
| An intentional key or action cannot be retained | Stop delivery for that generation alone. Cancel held state and repeat, invalidate pending input at every stage, including Enter, and reject late arrivals. Preserve edits already applied. Show a trusted warning for the affected target while the reader is still stalled. |
| Recovery after loss | Keep the draft available for review. Require deliberate reactivation and consume that action. Start a fresh generation only with valid focus, authorization and a ready recipient. Submitting the line requires a fresh action. |

An [editor line limit](#033--give-each-terminal-one-foreground-job-at-a-time) is a recoverable editing error. Keep the editor active and let the user correct the line. Queue overflow concerns input the system could no longer retain for delivery.

**Rationale.** Waiting for space can trap the user in a stalled window. Cancelling on the first excess repeat can discard deliberate typing during a short pause. Limiting repeat first protects that typing. If an intentional edit is lost, a queued Enter could run a different command from the one the user typed. Explicit recovery prevents that submission at the cost of re-entering pending input.

**Application impact.** The services and runtime manage queue limits, repeat, invalidation and the warning. Expose an input interruption to the application when it needs to reconcile a partial edit. An editor keeps its draft and can test a stalled save followed by recovery through its ordinary input grant. It needs no driver access, repeat timer or private overflow protocol.

**Current implementation.** The [service](../../user/compositor/input_service.odin) reserves half of its 64-byte queue for deliberate input. An intentional overflow cancels the generation and triggers a visible warning. Ctrl+] requests reactivation through the compositor. The [stalled reader regression](../../tools/test_grid.py#L460) covers draft and caret preservation on one terminal. In the [two-shell test](../../tools/test_grid.py#L497), the sibling completed a command while the other reader remained stalled.

**Release scope.** [M2](../manual/18-roadmap-and-limits.md#m2--keyboard-input) covers bounded delivery, repeat suppression, release, switching and recovery on Q35. [M3](../manual/18-roadmap-and-limits.md#m3--window-management) verifies that a stalled window leaves the other terminal usable.

## 042 · Let recipients read input when ready

**Accepted · Scoped reads with readiness notifications · One boot grid and two diagnostic windows**

The [input service](#034--run-a-dedicated-input-service-per-graphical-session) owns a bounded queue for each active target. It publishes [level-triggered readiness](#009--wait-for-readiness-outside-a-call) for that target’s authorized read endpoint. The recipient initiates the call when it has room. The service never calls a recipient to deliver input or waits for it to drain its queue.

**Read contract.** A wakeup reserves nothing. Check the grant and [input generation](#040--bind-input-generations-to-authorized-targets) at delivery. Return available events in order within the requested capacity. For a valid read with no input, reply `WOULD_BLOCK` immediately. The recipient can wait again with `WAIT_ANY`. Update readiness as input arrives, drains or expires. Keep targets independent, including readiness, since the [kernel](../../kernel/events.odin#L16) publishes a level per service method. A copied handle to the same method observes the same level.

**Progress and cancellation.** Bound work per turn so repeated reads cannot starve device events, other targets or trusted controls. Stop fetching ordinary input when the recipient has no space. Keep watching [the status endpoint](#043--publish-input-status-separately-from-queued-keys) for cancellation and [input loss](#041--keep-controls-responsive-when-input-queues-fill) while that buffer is full. Invalidate expired work without waiting for acknowledgement from a stalled recipient. Preserve the original generation through local buffering and reject stale input before use.

**Rationale.** A [synchronous call](#005--give-applications-narrow-handles) can strand its caller if the recipient stops replying. Letting recipients initiate reads isolates that delay without a worker per target or kernel mailboxes. The costs are extra calls for small reads, readiness bookkeeping and fair service of concurrent requests.

**Application impact.** The terminal session reads on behalf of its [foreground job](#033--give-each-terminal-one-foreground-job-at-a-time). A terminal editor uses its ordinary input grant. The runtime handles waits and retries and distinguishes an empty queue from interrupted input or a lost grant. The developer can pause reads during a save and test that the draft survives, a cancelled Enter has no effect and fresh input arrives once. Applications need no callback task or access to the keyboard driver.

**Current implementation.** The [terminal](../../user/compositor/terminal_session.odin) watches a private data endpoint while it has space and pulls one byte with its generation. The [service](../../user/compositor/boot_input.odin) handles one ordinary report or bounded expiry snapshot and up to one client request per pass. It publishes updated readiness before replying. [Distinct methods](../../shared/protocol/keyboard.odin) scope data, status and activation to each registered target. The kernel already checks the full method ID on every call and tracks readiness by method. Sharing a method and trusting a window number in the payload would expose the same readiness to both windows. The two-slot service costs three private endpoints per reader and adds no kernel operation. A [competing read](../../tools/test_grid.py#L460) can still drain the queue after a wakeup. The synthetic injection path remains in separate diagnostics.

**Release scope.** [M2](../manual/18-roadmap-and-limits.md#m2--keyboard-input) implements scoped reads, readiness and cancellation on Q35. [M3](../manual/18-roadmap-and-limits.md#m3--window-management) verifies independent progress and isolation with two live terminals. General asynchronous channels remain post-MVP.

## 043 · Publish input status separately from queued keys

**Accepted · Separate current status · One boot grid and two diagnostic windows**

The [input service](#034--run-a-dedicated-input-service-per-graphical-session) keeps one bounded status record per target. It contains the [input generation](#040--bind-input-generations-to-authorized-targets), current delivery state and any unresolved interruption. Expose that target’s status through a separately granted endpoint with its own [readiness method](#042--let-recipients-read-input-when-ready). The status grant conveys no keystrokes, focus authority or access to another target.

**Observation.** Read current status on initial binding and after reconnection. Keep watching status when ordinary reads pause. A change makes status ready until observed. Return a consistent snapshot of the latest state. Intermediate transitions may collapse into one update. Clearing readiness for an observed update must preserve any newer change, including one in the same generation. Neither observation nor acknowledgement resolves [input loss](#041--keep-controls-responsive-when-input-queues-fill). Keep that interruption visible through focus changes until deliberate recovery. Other targets never wait for an acknowledgement.

**Before delivery.** When both endpoints are ready, reconcile status first, including before serving a program from the terminal’s local buffer. Discard expired work, including a pending Enter, and preserve applied edits. Switching away and back creates a fresh generation even if the visible focus looks the same. Recheck permission and freshness at delivery. An unchanged status needs no further read. Check [reported closures](#050--report-each-closed-endpoint-in-a-wait) before using ready input. If the status grant is lost or the state cannot be validated, stop delivery until a valid binding and current state are established.

**Rationale.** A full receiver can stop watching ordinary data without missing cancellation or repeatedly waking for unread text. A current record avoids synchronizing capacity updates across services and bounds memory even after many focus changes. The costs are an extra handle and readiness method per target, plus careful handling of changes that race with a status read.

**Application impact.** The terminal session and runtime reconcile status and expose interruptions that require application action. An editor keeps its draft and reads through its existing grant. Its developer can pause reads during a save, switch away and back and verify that a pending Enter never submits the draft. The editor needs no second event loop or knowledge of generation numbers.

**Current implementation.** The [input service](../../user/compositor/boot_input.odin) observes and acknowledges the current record in one serialized operation. It publishes any newer change before replying. The [terminal](../../user/compositor/terminal_session.odin) watches status even when full. A status read ends that delivery attempt because the snapshot may have become stale in transit. The next attempt checks both grants again. The application can retry through its ordinary read and wait loop. A [second diagnostic reader](../../tools/test_grid.py#L2892) has an independent status grant and cannot observe the first reader’s status through it.

**Reconnection.** Losing either data or status authority invalidates the whole binding. The terminal discards undelivered input and preserves the draft, caret and foreground grants. Only a separately authorized issuer can supply a [complete set of read, status and target-control grants for one route](#054--construct-related-grants-from-one-authorized-session) through [SESSION_INPUT](../code/abi.md#graphical-terminal-io). This keeps input routing independent of the desktop’s view controls. The session reads current status and requires a fresh stream plus deliberate reactivation for a surviving reader. The [single-grid diagnostic](../../tools/test_grid.py#L460) uses a live service. [A fresh service](../manual/12-terminal-and-input.md#128-recovery) can now rebind the running terminals through the normal supervision path.

**Release scope.** [M2](../manual/18-roadmap-and-limits.md#m2--keyboard-input) covers cancellation while full, concurrent changes and deliberate recovery. [M3](../manual/18-roadmap-and-limits.md#m3--window-management) verifies isolation with two terminal buffers and independent foreground jobs. [M7](../manual/18-roadmap-and-limits.md#m7--lifecycle-and-reliability) checks lost bindings and handle exhaustion.

## 044 · Schedule key repeat in the input service

**Accepted · Input service timing · One grid**

The [dedicated input service](#034--run-a-dedicated-input-service-per-graphical-session) sets the initial delay and cadence for repeatable text and editing actions across devices. Deliver the original press once. Schedule repeats from that press while the key remains held. Ignore device repeat reports for text and editing, including when they arrive during a scheduled hold. Keep real taps distinct. Never synthesize extra physical presses or repeat a consumed shortcut.

**Timing and cancellation.** Reuse the original [absolute deadline](#045--wait-for-events-until-an-absolute-deadline) across unrelated wakeups. When a deadline coincides with a release or cancellation, process the release or cancellation first. Before generating another action, check the original press is still held, the [generation](#040--bind-input-generations-to-authorized-targets) is current and the target is authorized. Cancel the schedule on release, loss of authority, handoff or service restart. A late wakeup from an earlier press cannot affect a new press of the same key.

**Under load.** Follow [ADR 041](#041--keep-controls-responsive-when-input-queues-fill). Suppress additional repeats before intentional input is lost. Skip missed intervals without a catch-up burst. Continue serving device events, control changes and reads. Keep the timing mechanism independent of keyboard policy.

**Rationale.** One service already knows the held keys, shortcuts, active target and queue pressure. It can enforce a consistent delay and cadence on devices with or without native repeat. This avoids duplicating timers in drivers or coordinating two repeat sources. The service must track deadlines even when its event loop is busy.

**Application impact.** A terminal editor processes the same Backspace action for taps and repeats through its ordinary input grant. Its developer tests the resulting edits and cancellation on focus loss. The service handles timing and duplicate suppression. Applications need no timer, device detection or raw keyboard access.

**Current implementation.** The [service](../../user/compositor/input_service.odin) ignores device repeats and schedules the latest repeatable key after 450 ms, then every 40 ms. The [event loop](../../user/compositor/boot_input.odin) processes [one bounded snapshot at expiry](#059--sample-queued-key-releases-before-repeating) and a pending client request first. It then checks an expired deadline against the current hold, even when a device report arrived. Otherwise a stream of ignored reports can suppress every scheduled repeat. A release, replacement press or cancellation in the snapshot takes priority. The service skips missed periods. Enter and shortcuts never repeat. These timings are implementation defaults. See [the Q35 repeat test](../../tools/test_grid.py#L418).

**Release scope.** [M2](../manual/18-roadmap-and-limits.md#m2--keyboard-input) covers held-key timing, release, cancellation and queue pressure on Q35. [M3](../manual/18-roadmap-and-limits.md#m3--window-management) checks switches between terminals and [M7](../manual/18-roadmap-and-limits.md#m7--lifecycle-and-reliability) checks service replacement. General timer services remain post-MVP.

## 045 · Wait for events until an absolute deadline

**Accepted · Absolute monotonic deadlines · ABI 16**

Extend [event waits](#009--wait-for-readiness-outside-a-call) with an optional absolute deadline on a monotonic clock shared by the kernel and runtime. A caller chooses a due time once and reuses it after unrelated wakeups. A wait needs no separate timer handle. Keep polling and indefinite waits available.

**Kernel contract.** Validate the wait set and observe readiness and elapsed time together before sleeping and when waking. For a valid set, report all ready handles, [each closed endpoint](#050--report-each-closed-endpoint-in-a-wait) and expiry independently. A deadline already reached returns immediately, including when no handle is ready. Reject an invalid set without partial observations. An early interrupt alone cannot expire a wait. A due time makes the task eligible to run under [best-effort scheduling](#004--allocate-at-launch-and-take-turns). The deadline bounds this wait only. [Synchronous calls](#005--give-applications-narrow-handles) retain their existing behavior.

**Timekeeping.** Use the same monotonic time base to construct and evaluate deadlines. Elapsed time must advance through ordinary idle even when [Q35 stops its local timer](../../kernel/clock.odin). Separate clock readings from interrupt counts. [Schedule the next interrupt](#046--arm-the-timer-for-the-earliest-required-wakeup) from the earliest outstanding need. Keep clock conversion, deadline comparison and wakeup in the platform and kernel code. Keep keyboard policy in the input service.

**Input service.** Wait for keyboard and client events with the next [repeat deadline](#044--schedule-key-repeat-in-the-input-service). If release or cancellation coincides with expiry, process it first. Recheck the original press, generation and target before repeating. Skip missed intervals after a stall. Clear the deadline when the hold ends.

**Rationale.** A relative delay restarted on each event can postpone a repeat indefinitely. Computing the remaining delay before entering the kernel leaves a gap in which the caller can be preempted. One absolute deadline lets the kernel check the time as it parks the task, using the same wait set without allocating a timer object. The costs are a shared clock contract, a versioned interface change and tests for simultaneous results.

**Application impact.** The runtime should expose a monotonic time reading and a wait result that distinguishes readiness, endpoint closure, expiry and errors. A native client can preserve a due time while servicing other events without calculating the remaining delay after each wakeup. A terminal editor still reads ordinary editing actions. Its developer tests a held Backspace through unrelated traffic and a release at expiry without managing a keyboard timer.

**Current implementation.** [ABI 22](../code/abi.md#waitable-events) exposes `monotonic_ns`, `wait_events` and `wait_until` through the [runtime](../../shared/native/events.odin). Relative waits retain tick rounding. The [guest check](../../kernel/events_test.odin) reuses a fixed deadline and measures elapsed time through idle.

**Release scope.** [M2](../manual/18-roadmap-and-limits.md#m2--keyboard-input) needs a monotonic reading, a deadline-aware wait and verification on the diagnostic Q35 path. Version the changed contract and rebuild affected clients. General alarms, wall-clock services and clock read optimizations remain post-MVP.

## 046 · Arm the timer for the earliest required wakeup

**Accepted · Earliest wakeup with independent CPU accounting · Q35, single active CPU verified**

On diagnostic Q35, use a one-shot local timer. Select the earliest of the following from the existing [32-task table](#004--allocate-at-launch-and-take-turns) and the platform’s timing requirements.

- The next [absolute wait deadline](#045--wait-for-events-until-an-absolute-deadline).
- The end of the running task’s remaining CPU quantum.
- The end of an active [synchronous handoff chain](#053--bound-direct-handoffs-during-synchronous-calls).
- The next required tick for a tick sleeper or legacy countdown.
- Any earlier wakeup required to maintain the clock or cover a delay beyond the timer’s range.

**Rearming.** Reconsider the earliest wakeup when waits start, change or end, a task exits, the running task changes or the CPU enters idle. Handle already due work before sleeping. Reuse a suitable alarm, bring it forward when required and disarm it when there is no remaining need. Bound the scan and add a more complex data structure only if measurements justify it.

**Accounting.** Read the monotonic clock when the timer fires. Recheck live waits, report simultaneous readiness and expiry, and ignore obsolete alarms. Charge the running task through [hardware interrupt entry](#049--charge-system-calls-to-the-calling-task). An early alarm preserves the remaining CPU allowance. Count a quantum as expired only when it has been used up. Advance tick sleepers and legacy countdowns only at their tick boundaries. With a 10 ms example quantum, a deadline after 3 ms of CPU use leaves 7 ms in that turn. Preserve that balance if the task is interrupted. A deadline makes its waiter eligible under [the early rotation rule](#047--allow-one-early-rotation-per-quantum) for equal-priority round robin. The [input service](#044--schedule-key-repeat-in-the-input-service) decides whether a repeat is still valid.

**Rationale.** Checking every tick wakes a quiet CPU throughout a long wait. Using regular ticks only while busy can defer noticing a short deadline until the next tick. A common rule lets the kernel detect deadlines during busy periods and sleep through unnecessary idle ticks. The cost is correctly rearming the timer under frequent changes and tracking CPU use separately. Measure timer writes, interrupts and dispatch delay under load.

**Application impact.** A native client uses the runtime’s deadline wait with its existing grants. A terminal editor continues reading editing actions. Neither needs hardware access or a private timer. Diagnose a late edit by distinguishing when the deadline became due, when the task ran and whether the input service cancelled the action.

**Current implementation.** On single-CPU diagnostic Q35, the [kernel clock](../../kernel/clock.odin) calibrates the timestamp counter and local APIC timer against the ACPI PM clock. It samples both counters at each end of one interval, bracketing each pair with PM reads. It retries slow samples because a pause between reads can inflate the timer rate and [delay the first repeat](../manual/03-boot.md#310-interrupt-controllers-and-timers). The [scheduler](../../kernel/task.odin) selects the earliest deadline or CPU limit and disarms during indefinite idle. While a task runs, an earlier alarm can prompt another time check. This avoids rewriting the timer on every handoff and can cause extra interrupts. Before idle, use the actual next wakeup. PC retains a periodic PIT. On both profiles, [return from idle interrupts with IF clear](../../arch/x86_64/cpu.asm) so a second interrupt cannot replace the first vector before acknowledgement. The [load check](../../tools/test_contention.py) counts interrupts and timer writes independently of expiry and dispatch.

**Release scope.** [M2](../manual/18-roadmap-and-limits.md#m2--keyboard-input) covers the single active CPU on Q35, including idle, busy and cancellation cases. Preserve PC timer regressions. Broader platform qualification and multicore scheduling remain post-MVP.

## 047 · Allow one early rotation per quantum

**Accepted · One early scheduling opportunity per running task’s quantum · Q35, single active CPU verified**

When a deadline makes a waiting task runnable, apply [equal-priority round robin](#004--allocate-at-launch-and-take-turns). If the CPU is idle, dispatch immediately. If the running task has exhausted its quantum, rotate normally. Otherwise the first qualifying deadline in its quantum triggers one early rotation. Select the next runnable task in the usual order. During a [bounded handoff](#053--bound-direct-handoffs-during-synchronous-calls), use the saved scan position when ordinary rotation resumes. The newly ready task gains no priority.

**Accounting.** Track the [remaining CPU time](#046--arm-the-timer-for-the-earliest-required-wakeup) and whether the running task has used its early rotation. Preserve both across preemption, [blocking and resumption](#048--preserve-the-cpu-allowance-across-blocking). Reset the flag only on granting a new quantum. If a deadline interrupts a worker after 3 ms of its 10 ms allowance, it resumes with 7 ms and its early rotation already used. Further expirations still make waiters ready. They cannot force another early rotation in that worker’s remaining 7 ms.

**Qualifying events.** Group simultaneous expirations into one scheduling opportunity. Require an actual transition from waiting to runnable due to expiry. An already expired deadline at call entry, a cancelled wait or a stale interrupt cannot consume the opportunity. Preserve [simultaneous readiness and expiry](#045--wait-for-events-until-an-absolute-deadline). The input service processes a simultaneous release or cancellation before repeating. Blocking, task exit and ordinary quantum expiry continue to permit dispatch. The bound applies to early rotations caused by deadlines, independently of how often the timer fires.

**Rationale.** Waiting until the end of every turn adds delay when the next runnable task is the input service. Rotating for each staggered expiration lets other clients repeatedly interrupt one worker. One early rotation helps the first wakeup and limits disruption. An unrelated earlier expiry can use that opportunity before input is due. Scheduling remains best effort.

**Application impact.** An editor uses its ordinary input grant. The runtime reports deadline expiry and readiness. The scheduler tracks CPU time. Test a held Backspace during a CPU-bound job, including a release while the service waits to run. Diagnose a delayed edit by comparing expiry, dispatch and action times.

**Current implementation.** The [scheduler](../../kernel/task.odin) checks all due waits before dispatch. A newly expired parked absolute wait can rotate a runnable task early once per quantum. An immediate expiry returns directly. The [controlled selection tests](../../kernel/contention_test.odin) and [Q35 trace](../../tools/test_contention.py) cover simultaneous and staggered deadlines. They distinguish the scan that observes expiry from the first dispatch, including input delayed behind another client’s rotation.

**Release scope.** [M2](../manual/18-roadmap-and-limits.md#m2--keyboard-input) covers Q35 with one active CPU, staggered and simultaneous expirations, independent progress for two busy workers and repeat cancellation. Keep existing PC regressions passing. Priority classes, scheduler replacement and multicore policy remain outside M2.

## 048 · Preserve the CPU allowance across blocking

**Accepted · Preserve the remaining CPU allowance · Q35, single active CPU verified**

Each task starts with one [profile-specific quantum](#053--bound-direct-handoffs-during-synchronous-calls) (10 ms in the M2 examples) and one unused [early rotation](#047--allow-one-early-rotation-per-quantum). Accumulate [user and system call time](#049--charge-system-calls-to-the-calling-task) across runs. Preserve the balance and the rotation flag through preemption, voluntary yield, sleep, input waits and [synchronous calls](#005--give-applications-narrow-handles). Time blocked or ready but waiting for the CPU neither consumes nor restores the balance. Each service runs on its own allowance.

**Renewal.** Only exhaustion followed by the task’s next ordinary round-robin turn grants another full quantum and clears the flag. Apply this even when the task blocks just as its allowance runs out. A wakeup, handoff, poll, failed operation or immediately satisfied wait cannot renew it. Never bank unused time. Discard both fields on exit and initialize a fresh pair when a slot is reused.

**Rationale.** Even a [call to a waiting server](../manual/06-capabilities-and-ipc.md#64-synchronous-calls) briefly blocks the caller. Renewing on every block would let a series of small requests repeatedly restore a full turn. A duration threshold would make renewal depend on how quickly a reply or key arrives and require distinguishing a long block from delayed dispatch. Carrying the balance treats both waits alike.

**Application impact.** An editor that spent 9 ms and used its early rotation resumes with 1 ms and the flag still set after either a quick reply or five seconds waiting for input. With another worker ready, a 2 ms edit then spans two turns. Keep the ordinary input and service grants. The kernel handles accounting without a polling loop or a special yield in application code. Compare time waiting for input, time ready to run and CPU time spent on the edit when diagnosing a delay.

**Current implementation.** Each [task](../../kernel/task.odin) retains its balance and early-rotation flag when blocked. A new turn starts on dispatch after exhaustion. The [controlled tests](../../kernel/contention_test.odin) cover exact balances across replies, idle waits, delayed dispatch and exhaustion. The [diagnostic kernel](../../kernel/schedule_trace.odin) checks retained balances and rotation flags on every resumption under contention.

**Release scope.** In [M2](../manual/18-roadmap-and-limits.md#m2--keyboard-input), verify short calls, long waits, delayed dispatch, exhaustion at a block boundary and progress under contention on Q35. Keep existing PC regressions passing.

## 049 · Charge system calls to the calling task

**Accepted · User execution and direct system call work · Q35, single active CPU verified**

Charge a task’s [CPU allowance](#048--preserve-the-cpu-allowance-across-blocking) for its user code and the kernel work performed directly by its system calls. Include argument and grant checks, rejected requests, message delivery and the work of parking the caller. Finish accounting for the caller even if its state has already changed. The service executes on its own allowance.

**Interrupts and dispatch.** Stop charging the interrupted task at hardware interrupt entry. Exclude timer and device handlers, the scheduler’s search for runnable tasks and idle time. Elapsed time still advances for [absolute deadlines](#045--wait-for-events-until-an-absolute-deadline). At dispatch, use the selected task’s remaining allowance to [arm the next wakeup](#046--arm-the-timer-for-the-earliest-required-wakeup). An interrupt from idle has no task to charge.

**Exhaustion.** Check the balance before returning to user mode, including after a system call that leaves the caller runnable. If the allowance runs out during a nonpreemptible call, finish the operation safely and rotate at the scheduling boundary. If the call blocked, apply the [ordinary renewal rule](#048--preserve-the-cpu-allowance-across-blocking) when the task next runs. An expired turn cannot also count as an [early rotation](#047--allow-one-early-rotation-per-quantum).

**Rationale.** A loop of expensive or denied calls must spend the caller’s allowance. Charging all interrupt handling to the current task would let unrelated device traffic consume the editor’s turn. The kernel already distinguishes both entry paths. The cost is keeping two accounting boundaries consistent when a task blocks or the timer needs rearming.

**Application impact.** For example, 6 ms of editor code and 2 ms of system calls leave 2 ms even if a device handler also runs for 1 ms. The interrupt can still delay the edit. Developers use ordinary grants and can compare the cost of frequent requests with elapsed delays under device load. The kernel handles attribution without application timers or extra authority.

**Current implementation.** The [trap path](../../kernel/task.odin) charges through the return from syscall handling even on denial or parking. Interrupt accounting ends at trap entry. Dispatch scans and idle lie outside the charge. PC has coarse tick accounting. The [Q35 diagnostic](../../tools/test_contention.py) compares keyboard traffic, worker progress, denied calls and scheduler scan time. The normal kernel exposes no tracing operation.

**Release scope.** In [M2](../manual/18-roadmap-and-limits.md#m2--keyboard-input), verify immediate, denied and blocking calls, expiry during a call, device traffic, timer interrupts and wakeup from idle on Q35. Keep existing PC regressions passing.

## 050 · Report each closed endpoint in a wait

**Accepted · Identify each closed endpoint · ABI 16**

For a valid [`WAIT_ANY`](#009--wait-for-readiness-outside-a-call) request, return the ready handles, the closed endpoints and [deadline expiry](#045--wait-for-events-until-an-absolute-deadline) in one observation. A closure alone wakes the waiter. Include every closure visible at that check, whether present at entry or encountered after blocking. A closed endpoint cannot also be ready. A live endpoint whose last descendant has gone can still be ready for a release watch. Observation consumes no event or handle.

**Validation and isolation.** A revoked or disconnected endpoint [retains its slot](#010--copy-request-endpoints-and-move-reply-handles) until its holder closes it. Distinguish that state from a stale handle after local close or reuse. Validate the entire request. Malformed, duplicate, stale or unauthorized entries fail the whole wait with no partial observations. Associate each result only with the [exact handles supplied](#013--track-endpoint-ancestry-and-handle-generations). A result grants no authority over a later occupant of a slot. Recheck authority when performing the operation.

**Rationale.** An aggregate closure flag forces callers with independent bindings to probe for the lost endpoint or tear down healthy bindings. Probes can see later changes. Continuing the bounded scan after finding a closure captures the affected endpoints together. This costs extra result space and requires the runtime to retain the association with the original handles.

**Application impact.** The runtime identifies the failed binding without per-handle probes. The terminal handles loss of [input status](#043--publish-input-status-separately-from-queued-keys) before using ready data or acting on a simultaneous deadline. Discard a buffered Enter, preserve the draft and suspend input until a valid binding and current status are restored. Unrelated work can proceed. An editor uses its existing grant and tests interrupted input and recovery without managing slots or requesting raw keyboard access.

**Current implementation.** [Kernel waits](../../kernel/events.odin) report each closed endpoint alongside ready bits and expiry. The [runtime](../../shared/native/events.odin) matches full handles. The compatibility helper `wait_any` still folds any closure into `CLOSED`. The [terminal](../../user/compositor/terminal_session.odin) uses the detailed interface. It handles [status closure before simultaneous data and expiry](../../tools/test_grid.py#L460) and leaves unrelated grants usable.

**Release scope.** In [M2](../manual/18-roadmap-and-limits.md#m2--keyboard-input), version the wait interface, rebuild clients and verify closure before and during a wait, multiple closures, live readiness with expiry, stale handles and input cancellation. [M7](../manual/18-roadmap-and-limits.md#m7--lifecycle-and-reliability) covers recovery after input service replacement.

## 051 · Return wait results in the private buffer page

**Accepted · A fixed private result record · ABI 16**

`WAIT_ANY` returns status in the usual register. On success the kernel writes a 24-byte record containing the ready mask, closed mask and flags in the caller’s private buffer page. Flag bit zero reports expiry. Keep this area separate from the message, startup staging record, handle list and [child completion](#012--separate-wait-errors-from-process-outcomes). Overwrite every field for both immediate and parked waits. On failure expose no previous or partial result.

**Rationale.** The record avoids consuming every nonnegative bit in the return register and leaves room for additional flags. It uses the existing private page and requires a small copy. Revisit the storage location before supporting concurrent waits in one address space.

**Application impact.** The native runtime copies the record before any other use of the page and associates results with the original full handles. Clients can check readiness, [closure](#050--report-each-closed-endpoint-in-a-wait), expiry and errors without handling masks or page lifetimes. No extra grant is required. Test slot reuse, a failed second wait and unrelated page use with a saved result.

**Current implementation.** [ABI 22](../../shared/abi/abi.odin) reserves bytes 3768–3791. The [kernel](../../kernel/events.odin) clears the record on entry and writes it on successful completion. The [runtime](../../shared/native/events.odin) copies it and retains the submitted handles. [Host and guest checks](../../kernel/events_test.odin) cover both paths.

**Release scope.** [M2](../code/abi.md#waitable-events) includes a versioned ABI, kernel and runtime implementation, rebuilt clients and host and guest checks.

## 052 · Combine synchronous calls with waitable operations

**Accepted · Calls, readiness and bounded submission implemented**

Keep [narrow capabilities](#005--give-applications-narrow-handles) and [service-defined protocols](#007--keep-service-methods-in-user-space) across all communication. Choose the mechanism by who owns the work and who must keep making progress if the peer stops responding.

| Situation | Rule |
|---|---|
| A short request whose caller can safely wait | Keep synchronous CALL, RECEIVE and REPLY. A readiness check cannot bound the following call. |
| The producer owns changing state or queued data | Publish [level-triggered readiness](#009--wait-for-readiness-outside-a-call). The authorized recipient reads when ready. Keep distinct events that must survive, such as [unacknowledged exits](#035--separate-exit-monitoring-from-desktop-recovery-policy), in bounded records at the owner. |
| The caller initiates potentially slow work and must stay responsive | Support optional asynchronous submission with a protected completion the caller can wait on alongside other events. An interactive save is the reference case. |
| Bulk transfers | Require a demonstrated workload benefit before adding a specialized bounded transport. |

**Ownership and failure.** The kernel protects each outstanding request and its completion. Bound outstanding work and storage. Preserve method and reply checks, [delegation and revocation](#013--track-endpoint-ancestry-and-handle-generations) and generation-safe identity through cleanup and slot reuse. A late reply must never reach a new occupant or overwrite a reused caller buffer. Distinguish work rejected before acceptance from accepted work whose outcome is unknown. Abandoning a wait, reaching a deadline or losing a peer cannot establish that the service rolled back an operation. Follow the service's recovery protocol before retrying a [save](#025--publish-complete-saves-and-preserve-volume-bindings).

**Rationale.** A synchronous call gives simple tools bounded transfers and direct results. Retained records let a producer make progress without waiting for a consumer. They cannot by themselves keep an editor responsive when it initiates a save. Optional completions avoid requiring a separate worker task per blocked operation or a mailbox for every short call. The cost is kernel state for request lifetime, cleanup and late replies, plus testing both paths.

**Application impact.** A command can use a blocking save. An editor can request a save with the same document grant, keep its draft editable and process input until completion. The runtime manages IPC storage, wait registration and cleanup. It reports denial, failure, conflict or uncertainty so the application can preserve the draft and decide how to proceed. Test a slow save, a lost reply after publication and a conflicting edit. No additional directory or recovery authority follows from submitting a request.

**Current implementation.** [ABI 22](../code/abi.md#messages-and-services) has synchronous calls, one outstanding reply per server and [waitable readiness](../code/abi.md#waitable-events). [The input service](#042--let-recipients-read-input-when-ready) already uses scoped reads. Init publishes diagnostics and retains one exit per monitored input service and compositor until the desktop acknowledges that instance. [Startup probes](../../user/init/probe.odin) submit one query at a time and include other work in their wait. [Guarded operations](../code/abi.md#waitable-requests) now cover shell preparation and document replacement. The [editor](#072--keep-the-editor-responsive-during-publication) now waits for either input or the next storage completion during a save.

**Release scope.** Use existing readiness and scoped reads for M3 exit reporting. Preserve independent progress through M4–M7, including [init responsiveness](#037--keep-init-minimal-and-responsive). [Decision 064](#064--control-foreground-work-from-preparation-through-completion) applies this rule to foreground cancellation. Require a concrete need before expanding the submission limit or supporting offers.

## 053 · Bound direct handoffs during synchronous calls

**Accepted · Implemented on Q35, tuning open**

Use shorter, equal CPU turns tuned by [hardware profile](hardware-profiles.md#accepted-choices). Allow a short synchronous exchange to continue across a process boundary before resuming ordinary round robin. Set the task quantum and the elapsed time limit on preferential dispatch independently. Neither is an application guarantee.

**Eligibility.** Charge the departing task first. When a successful CALL parks a caller with time left, the scheduler may run the service next if it has accepted this caller or would select it next under the [ordinary RECEIVE order](#057--accept-the-oldest-eligible-call-first). During the exchange a successful REPLY may favor the caller it just woke. Require a runnable partner with CPU time left. Preserve all [method, transfer and reply checks](#005--give-applications-narrow-handles). The preference grants no priority, CPU time or new authority.

**One limit for the entire chain.** At the first handoff save the ordinary scan position after the initiating caller and set one absolute end time. Nested calls, replies and repeated exchanges share that limit. A switch cannot extend it. Include the limit in the [earliest timer wakeup](#046--arm-the-timer-for-the-earliest-required-wakeup). Continue scanning all wait deadlines and all potentially affected readiness sets. End the preference when the limit expires, a deadline wakes a parked waiter, either participant exhausts its allowance or the partner becomes ineligible. Resume ordinary scheduling from the saved position at the next safe scheduling boundary, even if the service is spinning. A stalled call can still block its caller.

**Accounting.** Charge [each participant separately](#049--charge-system-calls-to-the-calling-task). Preserve its balance and [one early rotation per quantum](#047--allow-one-early-rotation-per-quantum) across every block and resumption. Ending a preference cannot grant an extra deadline rotation. Only an [ordinary turn after exhaustion](#048--preserve-the-cpu-allowance-across-blocking) renews the allowance and clears the flag.

**Rationale.** Shorter turns help independently waking tasks such as the input service. Direct handoffs reduce repeated waits behind CPU-bound workers during a sequence of display calls. The costs are more timer interrupts and more ways to delay an unrelated worker. The saved position and shared limit bound how long a chain can bypass ordinary dispatch.

**Application impact.** An editor uses the same document, input and output grants. The kernel chooses the next task without application priority controls. Test typing and focus changes while other tasks compute. Distinguish time waiting for a reply from time ready to run. Keep using [independent progress mechanisms](#052--combine-synchronous-calls-with-waitable-operations) when an unresponsive provider would otherwise freeze the editor.

**Current implementation and scope.** The [scheduler](../../kernel/task.odin) uses a 375 µs turn and a separately tunable 1 ms handoff limit on calibrated Q35. PC keeps periodic 10 ms turns. [Host and guest checks](../../kernel/contention_test.odin) cover nested selection, expiry, exhausted partners, the prior-rotation case and worker progress. The [contention test](../../tools/test_contention.py) measures interactive behavior with two busy workers. Shorter turns limit delays when a handoff ends during a long sequence of display calls. They cost more timer interrupts under load. Keep tuning specific to the measured profile.

**Readiness during dispatch.** Each parked task has already checked its complete wait set. With one CPU and interrupts masked, a [known operation](../../kernel/task.odin#L182) can leave all levels unchanged or affect just one observer. For example, a queued call can make its server’s inbox ready and a value reply can complete its caller’s request. Recheck the affected set and all due waits in full. Use the full scan on device input, return from idle, handle movement, revocation, exit and any unclassified operation. This avoids repeated handle and queue scans during rendering without keeping a readiness cache. Revisit the single-CPU assumption before allowing concurrent kernel entry.

## 054 · Construct related grants from one authorized session

**Accepted · Current input paths implemented**

When a client needs several related capabilities, one trusted issuer constructs the set from a single live provider and an authorized session. Use one shared routine for startup and replacement. Give it that source and the recipient's permitted roles. Derive every required endpoint together and keep the set intact through delivery. A status observer receives only status. Never let an untrusted caller assemble the set or select a sibling session in request bytes.

**Validation and lifetime.** The issuer guarantees common origin. Check the exact method and reply kind of each grant using [endpoint inspection or typed acceptance](../code/abi.md#calls-into-the-kernel). The receiving runtime validates the whole set against the expected route, retains the actual handles and methods, and activates the binding only after all checks succeed. Close partial results on error. Retire the old grants and their delegated copies before reusing a route. Resolve accepted work against the old context. For input, validate the [generation](#040--bind-input-generations-to-authorized-targets) separately and follow [the reconnection rule](#043--publish-input-status-separately-from-queued-keys).

**Granularity.** Use separate grants when permissions, readiness, reply kind, revocation or lifetime differ. Input data and status must remain independently observable. Where all these boundaries coincide, the provider can group operations on one [session-bound endpoint](#018--bind-an-object-and-its-rights-to-each-test-session) and check each action against its stored rights.

**Rationale.** The issuer already has to select the intended session. Constructing the complete set there avoids a sequence of setup calls and leaves service protocols outside the kernel. The cost is trusting that component to select the right source. [Matching methods alone cannot prove common origin](../manual/06-capabilities-and-ipc.md#615-related-session-grants). Reconsider a provider-issued setup handle or kernel comparison if sets must pass through an intermediary that can substitute individual grants.

**Application impact.** An editor uses its input and document handles. Shared code handles method selection, incomplete delivery and cleanup. The editor tests interruption and preservation of its draft. Diagnostics should distinguish a rejected binding from later closure without requiring the application to track window numbers or service instances.

**Current implementation.** [Init](../../user/init/desktop.odin) and a fresh provider call [issue_input](../../shared/native/foreground.odin) with one source and an authorized route. Init grants into a child before startup. A replacement issues from its own receive endpoint and offers all three grants to each session through a private binding grant. The session returns its reader state in the reply to avoid a synchronous call back into the waiting provider. The provider publishes fresh inactive status before serving input. Both [terminal instances](../../user/compositor/terminal_session.odin) and both diagnostic editors inspect all three methods and reply kinds. Each terminal checks that its diagnostic method matches its input route. Reconnection uses the original route even after disconnection. The [foreground code](../../user/compositor/foreground.odin) uses the validated target. The issuer remains responsible for common origin. Normal replacement accepts only the fresh provider protocol. The separate issuer path is confined to the status diagnostic. A missing or mistyped offer, a sibling route or insufficient handles closes every partial copy and leaves the terminal disconnected. [The grid tests](../../tools/test_grid.py#L1448) exercise actual process replacement.

**Release scope.** [M3](../manual/18-roadmap-and-limits.md#m3--window-management) applies the shared construction and validation rule to two live terminals. [M7](../manual/18-roadmap-and-limits.md#m7--lifecycle-and-reliability) verifies service replacement and failure during binding. Keep init responsive. The selection requires no new kernel interface.

## 055 · Let providers group scoped grants for revocation

**Accepted · Independent and scoped filesystem grants implemented**

The [authorized issuer](#054--construct-related-grants-from-one-authorized-session) chooses the lifetime when granting access. The provider enforces that choice for sessions it issues.

| Lifetime | Rule |
|---|---|
| Independent | A picker can give an editor one document and exit. The editor keeps its grant. Revoking an unrelated directory branch leaves this session usable. |
| Scoped | A temporary project grant belongs to a bounded group at the provider. Copies, further delegation and every session issued through that access stay in the group, including nested directories and reopened documents. Recipients cannot promote them to independent access. |

**Authority.** Give the controller a separate right to withdraw the group. Closing a handle, exiting or [revoking one branch](#013--track-endpoint-ancestry-and-handle-generations) retains its existing meaning. Bind group membership to a distinct provider session because the server cannot distinguish copies of one method. Record membership before exposing a result. On exhaustion reject the operation and release partial allocations. Never fall back to independent authority.

**Withdrawal.** Serialize withdrawal with issuance. Stop admitting new work for the group, invalidate its grants and delegated copies, and prevent any late reply from conveying usable authority before acknowledging success. Keep independent sessions and other groups live. A stalled provider leaves withdrawal unconfirmed. Keep retired identities distinct from any replacement while old work can still complete.

**Accepted work.** Resolve previously accepted operations in their original context. Withdrawal cannot recall bytes already read or undo a published save. If the outcome is uncertain, follow [ADR 025](#025--publish-complete-saves-and-preserve-volume-bindings) with fresh authority before retrying. A successful withdrawal confirms the access cutoff alone.

**Rationale.** The provider already selects the object and rights for each open. Tracking related sessions there preserves direct client access and lets one controller end temporary access without tracking every open in a broker. The cost is bounded bookkeeping and dependence on the provider for confirmation. Reconsider kernel enforcement if a single withdrawal must take effect across stalled providers.

**Application impact.** A reviewer uses ordinary handles. The runtime handles closure and cleanup, while an editor preserves its draft, reports lost access and requests fresh authorization. Test an open racing with withdrawal, a save with a lost reply and another editor retaining independent access to the same note.

**Current implementation and scope.** The [filesystem](../../user/filesystem/main.odin) tracks group membership in its existing 24 session slots. A private controller creates a view and a separate value-only withdrawal right. Every open inherits membership. The single request loop finishes publication before accepting withdrawal, revokes each member method and discards staged writes before acknowledging. [Guest checks](../../user/fsprobe/main.odin) cover independent access, two groups and delegated copies. Stress races with stalled I/O, uncertain saves and exhaustion remain post-MVP.

## 056 · Reserve recovery capacity for each supervised role

**Accepted · Implemented for current supervised roles**

**Revisited before M5, decision 3.** Retain per-role recovery capacity. [Protect foreground work independently](#066--protect-one-foreground-command-per-terminal). Service recovery and ordinary commands can need their full allocations at the same time.

**Admission.** [Init](#037--keep-init-minimal-and-responsive) authorizes a bounded allocation for each role whose replacement the system must support. Before first launch, account for task slots, handles, private frames, page tables, monitoring and pending exit records. Include temporary resources needed during construction and replacement. Count the running instance against that allocation and reserve only the additional capacity needed at peak. Check that supported recoveries can overlap without counting the same capacity twice.

**Enforcement.** Each resource owner enforces its limits. Reject an ordinary allocation before it consumes protected capacity. A name, size request or ordinary launch grant conveys no right to the reservation. Preserve unrelated jobs, their waits and pending exits. Report insufficient capacity distinctly from a child that started and failed.

**Lifetime.** Keep the reservation attached to the role through faults, teardown, retry delays and supervisor replacement. Roll back unfinished allocations to the reservation. Start a replacement with a fresh identity, newly authorized grants and [zeroed private memory](#039--allocate-private-memory-separately-at-launch). Never transfer stale handles or reuse an occupied task record. Preserve the [restart limit](#017--supervise-the-shell-in-init). Release the reservation when the role is retired and account for any outstanding records until collected. A [stopped graphical shell](#081--allow-one-user-requested-shell-retry-in-the-original-terminal) and the [shared desktop services](#082--retry-a-stopped-desktop-through-the-boot-devices) keep their reservations while waiting for an explicit retry.

**Rationale.** A shared pool lets unrelated work consume a failed service's former slot while init is waiting to retry. A role reservation lets a healthy service use its own share and protects replacement without a second idle allocation of the same size. The cost is tracking ownership and peak consumption across overlapping lifetimes and failed launches. Application-wide quotas remain a separate question.

**Application impact.** The runtime reports launch refusal separately from process completion. An editor keeps its draft and can offer to retry a helper. Its developer tests both failures without choosing a reserve size or tracking task slots.

**Current implementation.** [ABI 22](../code/abi.md#calls-into-the-kernel) lets only the factory admit or retire a role. [Init](../../user/init/main.odin) computes its page allowance from the image, four page tables, stack, buffer, startup and role-specific mappings. The [kernel](../../kernel/reservation.odin) holds a task record, one init control or wait slot and the unused frame balance. It restores that balance on teardown. Each terminal session, shell, view, display, storage provider, input service, desktop and scene has a distinct key. Init pre-admits the scene and both views by aborting empty reserved builds before accepting ordinary launches. This holds capacity without running a hidden second view. The kernel skips final-generation slots when issuing control handles that must become waits. Before START, [init](../../user/init/reports.odin) checks space for retained routes and the outgoing copy in a single dispatch. A refusal leaves the old report readable. The [serial regressions](../../tools/test.py) exercise shell pressure and construction rollback. An allocation alone cannot replace a failed service. The [scene allowance](../manual/11-graphics-and-display.md#116-memory-budget) includes both window pairs and their page tables. The [two-window budget](../manual/09-init-and-supervision.md#914-recovery-capacity) covers both views and [service replacement with ordinary task slots full](../../tools/test_grid.py#L2669). [Both service exits can remain pending through desktop replacement](../manual/12-terminal-and-input.md#128-recovery). [The lifecycle harness](../../tools/test_lifecycle.py) covers simultaneous reports and supervisor loss with no ordinary frames available. It also checks that neither live workers nor uncollected exits in the ordinary pool can prevent shell recovery or lose another task’s waits.

**Release scope.** Apply the rule to [M3 supervision and compositor allocation](../manual/18-roadmap-and-limits.md#m3--window-management). Verify pressure, overlapping failures, rollback and release under the existing [M7 recovery checks](../manual/18-roadmap-and-limits.md#m7--lifecycle-and-reliability). The selection sets no new machine size, restart count or application quota.

## 057 · Accept the oldest eligible call first

**Accepted · Implemented in ABI 17**

**Rule.** Deliver directly when the receiving task is already waiting in RECEIVE. Otherwise order all queued requests to the same task by the instant the kernel admits each CALL. A different method, endpoint copy, task slot or scheduling handoff gives no precedence. An earlier call that is still pending always wins. Each receiver has its own order.

**Admission and lifetime.** Validate the method, message, offers and reply contract and reserve any required reply slot before taking a ticket. The first successful RECEIVE consumes the ticket. Preserve [one outstanding reply](#005--give-applications-narrow-handles) until completion. A service can await another service while still owing a reply. Keep its incoming ticket counter separate from its own outgoing ticket. [Revocation](#013--track-endpoint-ancestry-and-handle-generations) cancels queued work through the revoked grant. Accepted work keeps its original reply context. Remove departed tasks from consideration and give reused slots no claim on an earlier place.

**Rationale.** A low-numbered client could repeatedly pass an editor already waiting for the same provider. Rotation bounds overtaking but still allows newcomers to pass. Arrival order prevents this overtaking. Two 64-bit fields per task and a bounded scan avoid queue links that would have to survive every cancellation and teardown. The cost is inspecting the entire table even when an early slot is occupied. Revisit the data structure if measurements or a larger task table justify it.

**Application impact.** A tool makes its usual synchronous request through its own grant. It needs no ticket management or retry loop to hold its place. A busy peer cannot rejoin ahead of an already queued request. Services must still handle revocation between readiness and polling. There is no cross-service ordering, CPU priority or response deadline. A stalled provider can still block its clients.

**Implementation and verification.** The [kernel](../../kernel/events.odin) scans the 32 task records for the oldest live ticket. Zero means unqueued. Before overflow it compacts only that receiver's live tickets in order. WAIT_ANY and [handoff eligibility](#053--bound-direct-handoffs-during-synchronous-calls) consult the same selector without consuming a call. [Regression checks](../../user/exercise/order.odin) cover cancellation, slot reuse, wrap, rejected calls, immediate delivery and competing clients. No application interface or release milestone changes.

## 058 · Reject the operation that would close a circular wait

**Accepted · Implemented in ABI 18**

**Rule.** A task cannot block on a peer whose chain of single dependencies leads back to it. Follow queued and accepted CALLs, WAIT and indefinite WAIT_ANY on a single child or pending request. Submission itself never parks the caller. Check every way of adding one of those dependencies. Stop at a runnable peer or any other kind of wait, including finite deadlines, polls, endpoint readiness and multiple wake sources. Count a queued request even if another holder could revoke it. Do not follow incoming reply obligations.

**Admission and failure.** Check authority, arguments, the reply contract and available capacity first. Direct self-calls still return DENIED. Refuse the last operation with DEADLOCK (−10) before reserving a reply slot, exposing offers, assigning a ticket, consuming a wait handle or parking. Clear the failed wait's result. Preserve prior calls, grants, queue order and outstanding replies. Report no identities or path. An observer with the requisite grant can learn that the path returns to itself.

**Rationale.** A shared helper can prevent the common mistake of waiting for a writer that needs its parent to service output. Only the kernel can check an unexpected callback through independently written services. This rule also refuses cycles that an external revocation could break. Prefer predictable refusal to dependence on another actor. Reconsider if an essential protocol requires those cycles, disclosure becomes unacceptable or measured overhead is excessive.

**Application impact.** A parent dedicated to one output stream can use [`rt.capture_output`](../code/abi.md#choosing-output) with its explicit grant and a bounded buffer. Services sharing a receiver must dispatch their own methods. A refused callback leaves the server able to answer its original caller. Change the dependency before retrying. An error forwarded by a service does not establish whether earlier work committed. This rule cannot detect arbitrary hangs or guarantee a reply deadline.

**Implementation and verification.** The [kernel](../../kernel/events.odin) follows at most 32 existing task records while interrupts are masked on one CPU. It stores no separate graph. [Host and guest checks](../../kernel/deadlock_test.odin) cover both arrival orders, nested callbacks, cancellation, alternative wakeups and output collection. The ABI version changes the set of results. Call numbers and record layouts are unchanged.

## 059 · Sample queued key releases before repeating

**Accepted · Implemented**

**Rule.** At repeat expiry, the input service requests one bounded snapshot from the driver through the existing KEY_EVENT grant. Include the prefetched key and completed entries up to one sampled producer position. Preserve order and one generation. A later arrival cannot extend this read. Ordinary reads still take one report. Validate the whole snapshot before applying any event. Process a pending client request, then recheck the current target, hold and deadline before synthesizing at most one repeat.

**Rationale.** Checking one report could miss a Backspace release behind a Shift release. Repeated individual reads can fix that case but take up to 65 calls and include later arrivals. A snapshot costs one request and at most 268 bytes. The driver and service must agree on the format and handle bursts under [queue pressure](#041--keep-controls-responsive-when-input-queues-fill).

**Application impact.** A short tap produces one edit even after a delayed wakeup. Applications use their normal input grants. Only the input service holds the driver grant and decides repeat timing. No application-visible protocol or timer changes.

**Implementation and verification.** The [driver](../../user/keyboard/main.odin) samples a 64-entry Virtio ring. The [private protocol](../../shared/protocol/keyboard.odin) uses an empty request for one report or byte 1 for a snapshot. [Host and Q35 tests](../../tools/test_grid.py#L393) cover release order, a full ring across wrap, malformed batches, cadence and cancellation. This closes the M1 and M2 design review.

## 060 · Activate input after the selected frame

**Accepted · Implemented on the Q35 grid**

**Rule.** Disable delivery before removing the previous focus cue. The desktop selects a [live window](#105--select-windows-by-lifetime) through the current layout grant. The compositor validates the target and issues a single-use request for the selected surface. Only the matching trusted view can claim it through that surface’s paint grant. The compositor starts a [fresh input generation](#040--bind-input-generations-to-authorized-targets) after the display accepts every changed region of that specific frame, before replying to the presenter. Foreground authorization, readiness and loss recovery still apply independently. Discard input received during the gap.

**Lifetime.** An ordinary repaint leaves an outstanding request alone. A successful tagged acquisition binds the request to exactly one frame sequence. Rejection of a stale partial base permits the same request to acquire a full replacement. Cancellation, a failed presentation, a conflicting selection, an accepted layout change, closure or replacement of the paint grant invalidates pending activation. A rejected layout leaves the old scene intact. After service loss, reconnect without a target and require deliberate selection. A late presentation cannot activate a replacement input provider.

**Rationale.** A fresh Enter can reach an invisible target even when all queued keys from the previous interval have been discarded. Waiting for a desktop round trip after drawing introduces another opportunity to lose a key. The compositor already serializes presentation, layout and focus authority. Its added responsibility is to track a pending request through acquisition, cancellation and release. A slow selected view can delay its own activation. [Decision 065](#065--keep-window-control-independent-of-renderer-progress) lets a user supersede that selection and assigns the indicators to the compositor. Display acceptance is the software boundary. The grid offers no physical scanout fence.

**Application impact.** Shells and editors retain their existing input grants and test that drafts survive a switch. The trusted view and services handle presentation identity, input generations and failure recovery once for all terminal clients. The request confers no input rights. Neither the kernel ABI nor the application protocol changes.

**Implementation and verification.** The [scene](../../user/compositor/experiment.odin) commits focus after [display submission](../../user/compositor/grid_chrome.odin). The [view](../../user/compositor/terminal_demo.odin) tags one acquisition independently of the terminal snapshot revision. [Host and Q35 checks](../../tools/test_grid.py#L1407) cover delayed selection, unrelated repaint, cancellation, replay and recovery.

## 061 · Contain repeated view failures

**Accepted · Implemented on the Q35 grid**

**Rule.** Each terminal session retains its own view state and budget of three automatic replacements per boot. A fourth abnormal exit leaves a failed slot in the layout. A failed launch, unexpected exit before attachment or failure to bind the first frame also spends an attempt. A clean requested replacement, deliberate close and service reconstruction preserve the count. Never spend the desktop’s retry budget on an exhausted view. The [desktop](../../user/compositor/desktop.odin) owns view supervision and uses the session’s private control route to commit transitions.

**Isolation.** If the target fails, stop its input. Collect the view, withdraw snapshot descendants, abandon the frozen transfer and retire its paint grant, pending activation and both images. The [compositor](../../user/compositor/grid_scene.odin) draws a trusted message in the same location. The panel accepts no keyboard input. A background failure leaves the healthy sibling’s focus, placement, grants and reader intact. Retain the [role reservation](#056--reserve-recovery-capacity-for-each-supervised-role) and fixed compositor allocation for reuse. The failed process and its live rendering resources are gone.

**Retry and takeover.** Ctrl+T attempts one failed slot before replacing a healthy view. With both down, try the selected slot first and alternate after a failed attempt. The session remains failed until a complete inactive first presentation succeeds. Neither success nor a close and reopen replenishes the automatic budget. Ctrl+] skips failed panels and requires deliberate selection before typing into a replacement. A successor desktop reconstructs open views and failed panels from the surviving sessions. A new compositor receives fresh bindings for the open views only.

**Rationale.** Closing a failed view would reuse the normal detach path but change the layout and interrupt input to the other terminal. The prior escalation restarted both views and consumed a shared retry. Keeping one unavailable slot visible explains the fault and gives the user a direct recovery action. It costs screen space and an extra state to preserve across service replacement. Revisit detachment if retaining placement prevents a usable layout.

**Application impact.** A program continues using its existing output and authorized input grants. Its developer can test an interrupted edit, a background failure and reattachment with the same draft. Services handle restart accounting, trusted messages, withdrawal and fresh bindings. No new application or kernel interface is required.

**Verification.** [Host and Q35 checks](../../tools/test_grid.py#L1222) cover foreground and background faults, failed registration, retries, stale grants, both slots down, supervisor takeover and scene reconstruction. [Decision 065](#065--keep-window-control-independent-of-renderer-progress) covers a stalled renderer. Session loss and shared service exhaustion are separate failure cases.

## 062 · Scope terminal output to the command

**Accepted · Implemented.**

**Rule.** Each shell launch gets its own branch of the terminal WRITE grant. The shell keeps the branch root and withdraws all copies before reporting completion, resuming an interactive parent or printing another prompt. Apply this to ordinary commands, file tools, editors and nested workspaces. Clean up failed launches and waits too. A queued call on a withdrawn handle returns CLOSED. The terminal finishes an accepted write in order before serving the next request.

**Recovery.** [Init](../../user/init/supervisor.odin) retains a separate root per supervised shell slot. Withdraw its descendants on shell loss before publishing diagnostics or retrying, including the final attempt. A live command keeps its output during focus changes, window closure, reattachment and renderer recovery. A command that merely prints takes no input ownership. Cancellation uses the same withdrawal path.

**Rationale.** Closing the shell's copy lets helpers keep writing into the next editable prompt. [Endpoint ancestry](#013--track-endpoint-ancestry-and-handle-generations) already follows copies through launch and process death. One retained handle per terminal and one per active command preserve direct writes and avoid putting the shell in the data path.

**Application impact.** Apps keep calling `rt.write` and handle a closed destination, including a partially accepted prefix. No fallback to a different terminal. The [runtime](../code/abi.md#choosing-output) pairs command launch and collection. An independently granted log or redirected sink follows its own issuer's policy. Renaming a command grant or delegating it again cannot extend its lifetime. See the [withdrawal checks](../../tools/test_grid.py#L1184).

## 063 · Limit process control to authorized commands

**M4 implementation under [019](#019--define-native-tools-by-their-actions), [033](#033--give-each-terminal-one-foreground-job-at-a-time) and [062](#062--scope-terminal-output-to-the-command).** [Verification](../../tools/test_grid.py#L1038)

**Authority.** During construction the creator can derive separate inspection and termination rights to that task. [The kernel](../../kernel/process.odin) enforces both checks and invalidates the grant on abort or exit. It conveys neither memory access nor completion ownership. A wait handle, a foreground controller and a numeric ID are each insufficient to stop a task.

**Desktop policy.** [Init](../../user/init/process.odin) keeps one managed command per terminal, including file utilities and editors. Assign each ID once per boot at [registration](#064--control-foreground-work-from-preparation-through-completion) and fail closed at exhaustion. A desktop shell has separate list and stop endpoints covering both terminals. List only ID, state and program selector. Exclude services, supervising shells, workspace controllers and independently launched helpers. A workspace gets a command launcher for its terminal. Each session gets a cancellation endpoint limited to its own slot. Always match the exact launch. Init retires a remaining managed command on supervised shell loss. A stop grant conveys no authority to inspect or discard the [retained draft](#079--keep-a-private-recovery-copy-in-each-terminal).

**Interaction.** Ctrl+C is a one-shot status change for the active input route. The terminal consumes old status before tracking a new ID. Only the reading shell can bind the ID. Preserve the binding during editor handoff and startup, including while ordinary text is paused. Retire it on disarm or loss of the owning context. The shell collects a distinct `Terminated` result, withdraws output, and resumes its context with a fresh input generation and grants. Drop pending keys even for a stopped command that had only output. A deliberate stop needs no extra refocus. Existing focus and input-loss checks still apply.

**Failure and application impact.** Forced termination works when a command never reads or yields. The kernel releases the victim's resources and resolves blocked dependencies. An accepted request can still take effect. One late reply consumes the server's obligation without moving a handle. [The runtime](../../shared/native/native.odin) closes any unsent transfer and lets the server continue. Applications need no cancellation loop. Authors of mutating operations must account for a missing reply after a commit. Check the stored revision before retrying. A stop neither rolls back changes nor recursively terminates helpers. Revisit the two-slot registry if jobs gain independently managed background processes or multiple users share a desktop.

## 064 · Control foreground work from preparation through completion

**Accepted · Implemented on the graphical path** · [Tests](../../tools/test_grid.py#L919)

**Rule.** Give a user operation an identity before potentially blocking lookup. Keep that identity through launch and execution. The [shell](../../user/shell/operation.odin) registers with init and binds Ctrl+C in its terminal before accessing storage. Init holds a revocable root for preparation and exchanges it for exact task authority when it accepts the launch. Release the root before acquiring the running task grant. Bundled commands also release it before allocation. [Installed commands](#installed-command-execution) keep it during mapping so cancellation can abort the unstarted child. Match every stop against the current ID. A controller such as a workspace relinquishes its preparation slot before taking over the terminal. It gets no desktop administration rights.

**Why.** A child-only stop cannot interrupt a blocked lookup. Cancelling one request alone allows later steps to run. Guard directory traversal, preparation of a single-name creation grant and path completion with one ticket. [Decision 066](#066--protect-one-foreground-command-per-terminal) places publication after launch. Its withdrawal prevents new guarded work and invalidates launch. A focused terminal can cancel during editor startup even while text delivery is paused. Continue to exclude unfocused and lost routes. Disarm before reusing the context and restore the draft on interrupted completion.

**Mechanism.** [ABI 22](../code/abi.md#waitable-requests) protects one request per task, including a bounded message and a reserved destination for a possible handle. It shares receiver order with CALL. Work can be withdrawn before acceptance. After acceptance, detaching the reply can leave an unknown outcome. A completed reply wins. Preserve the original grant checks and discard late answers without transferring authority. Keep command IDs, stages and stop policy in user space. The cost is fixed task storage and temporary handle pressure. Guarded requests need no extra task. Installed launch uses one worker per preparation to isolate package parsing.

**Application impact and limits.** [Runtime helpers](../../shared/native/request.odin) manage the wait and collection. A tool can use the [storage client](../../shared/storage/client.odin) with an explicit guard. An event loop can wait for a request and input together. Never retry a mutation automatically after an unknown result. Check the stored revision or contents first. The grid editor [keeps accepting edits](#072--keep-the-editor-responsive-during-publication) while saving and [protects the draft](#079--keep-a-private-recovery-copy-in-each-terminal) across forced termination. Ordinary calls, including service startup and launch, can still block. Review those dependencies separately.

## 065 · Keep window control independent of renderer progress

**Accepted · Implemented on the Q35 grid** · [Tests](../../tools/test_grid.py#L1342)

**Rule.** A slow renderer can delay its own presentation. Users must still be able to select and use another window. The [desktop](../../user/compositor/desktop.odin) publishes work through two scoped, waitable methods per view. The [view](../../user/compositor/grid_view.odin) fetches its current binding, draws a complete initial frame and acknowledges the binding. Keep one current selection per binding. Reject stale acknowledgements and retire the methods before reuse. A replacement or committed close has its own lifecycle and cannot be discarded as an obsolete repaint.

**Focus and isolation.** The [compositor](../../user/compositor/grid_chrome.odin) draws the header, status, accent and visible caret. Clip client damage below the header and validate caret coordinates. Disable delivery before removing the old cue. Keep [decision 060](#060--activate-input-after-the-selected-frame) in force. A selection still requires a matching tagged presentation through the live surface grant. Only after display acceptance can the compositor activate fresh input. A desktop acknowledgement has no such authority. A superseded write cannot take focus.

**Failure and recovery.** Show a waiting cue after one second on an unanswered selection of an attached view. This is a feedback interval. It neither proves failure nor spends a retry. Switching to another window invalidates the pending selection immediately. Commit a close in the session, withdraw access and release the surface without waiting on the renderer. Collect its exit before reuse and keep a pending reopen tied to the original session even if the user closes its sibling. [Fault recovery](#061--contain-repeated-view-failures) and its independent budgets still apply.

**Why and cost.** A timeout on the old view imposes that delay on unrelated users. A worker per renderer costs a task and a new recovery obligation. Scoped readiness lets one desktop keep processing shortcuts, acknowledgements and exits. The cost is per-view state, an extra acknowledgement on binding and selection, and compositor code for trusted decorations. The scene reuses its existing front and staging images. No new kernel call or polling loop is required.

**Application impact and limits.** Applications keep their existing input and output grants. Test that an interrupted switch preserves the draft and ignores keys from the gap. Window services own the protocol and recovery work. The fixed grid uses nonoverlapping placements. A permanently stuck renderer can still occupy its reserved task slot after detachment. Ordinary replacement requires renderer progress or exit. Calls to the shared compositor, display, input service, sessions and init can still block. This change isolates renderer delays specifically.

## 066 · Protect one foreground command per terminal

**Accepted · Implemented on the Q35 grid** · [Tests](../../tools/test_grid.py#L2604)

**Rule.** Each supervised terminal has enough protected launch capacity for one bounded foreground command. Keep [service recovery reservations](#056--reserve-recovery-capacity-for-each-supervised-role) independent. Only the terminal’s [execution ticket](#064--control-foreground-work-from-preparation-through-completion) can select its share. A copied grant retains the same limit. A program name, public launcher, helper or window cannot select a command reservation. An existing workspace uses the same terminal route. Opening another workspace uses ordinary capacity.

**Admission and lifetime.** Account for a task record, image and launch frames, construction handle, grant transfer, monitor and completion. Validate the image layout before selecting a reservation. For [streamed images](#installed-command-execution), hold the child unstarted until full verification succeeds. Use ordinary capacity for an oversized image. Keep the reservation across shell restart and window closure. Construction failure returns the resources. On exit recover private pages but protect the task record until the wait is collected or abandoned. Never reclaim a live helper or discard an unrelated exit to make room.

**Current implementation.** On the normal graphical path [init](../../user/init/desktop.odin) closes its serial delegation and frame statistics grants after committing to the grid. It uses the existing factory to admit two additional roles before ordinary launches. Each has one control slot and 30 frames, covering the 22 base frames and up to eight rounded image pages including [draft recovery](#079--keep-a-private-recovery-copy-in-each-terminal). The [editor](../manual/13-shell-and-commands.md#138-the-editor) uses filename-only runtime source locations so a longer checkout path cannot push it over the limit. The command name never increases the reservation. [Init](../../user/init/main.odin) derives the key from the validated execution method. It trades the preparation root for task access, accepts one grant at a time and transfers the wait to the command’s caller. No kernel ABI, task table or handle table change is needed. The current bound covers the bundled echo and file tools. A small installed image can use the same reservation. Its loader needs ordinary capacity, so installed startup under total task exhaustion is outside the guarantee. This is a release sizing decision.

**No mutation on refused launch.** The [shell](../../user/shell/namespace.odin) opens an existing document or prepares a grant restricted to one missing child name and kind. Only after startup can the [file tool](../../user/files/main.odin) exercise it. Directory creation consumes its grant without conferring directory access. [ADR 068](#068--publish-new-documents-on-first-save) extends this guarantee through the first document save. An accepted commit may still complete after cancellation.

**Why and cost.** Keeping the desktop alive is insufficient if a user cannot start the tool needed to finish their work. Two independent reservations match the active command model and cost two fewer simultaneous ordinary tasks when both commands are idle. Launching an additional workspace under pressure remains outside the guarantee. Reconsider hierarchical budgets when a multi-process job needs guaranteed admission. Preparing a new name costs one request. This avoids giving the child its parent collection and avoids a cleanup race over a published name.

**Application impact.** Existing programs use the same startup and completion contracts. Tools that create a new name can use [the storage helpers](../../shared/storage/client.odin) without managing task slots. A failed launch cannot publish the name. Once a command starts, storage capacity, conflicts, provider loss and interruption remain distinct outcomes. No general application quota or installed-program policy is selected here.

## 067 · Bind declared actions to caller-selected resources

**Accepted · Implemented for boot applications** · [Tests](../../tools/test_grid.py#L2578)

**Rule.** A declaration describes the action an executable understands. The user or authorized caller selects the object and access mode. An ordinary argument always remains data. Match the selected build and action before starting a process. Never substitute a different app or silently expand a grant to accommodate an update. The provider enforces actual operations. A label describes a role and cannot attest to the authority of an arbitrary offered endpoint.

**Current implementation.** [Boot index v2](../guides/boot-and-memory.md#boot-application-index) carries the read-document v1 declaration alongside the exact immutable image key. The [shell](../../user/shell/namespace.odin) handles `open path with app` in a terminal or workspace. It resolves the path under the current operation ticket and requests a read-only document. The [runtime](../../shared/native/command.odin) offers only command output and that document, with no path argument or parent. Init checks the declaration, roles, arguments and endpoint reply kinds during the existing launch. The app calls `rt.read_document()`. The bundled file tool also supports this action. Termination, cancellation, storage failure and revocation keep their existing semantics.

**Rationale and limits.** A single calling convention would be simpler but could only diagnose a mismatched reader after launch. One extra byte per entry and validation during lookup let us reject incompatible actions before startup. No discovery round trip or app-specific shell rule is needed. No launch-time speedup is claimed. [Installed commands](#installed-command-execution) support output only. Any future document action must be bound to the verified build at launch.

## 068 · Publish new documents on first save

**Accepted · Implemented on the grid and serial path** · [Tests](../../tools/test_grid.py#L2348)

**Rule.** Publish the name, new identity and complete contents in one transaction. Opening an editor, abandoning a draft, a refused launch or a failed staging write leaves no entry from that attempt. Explicitly saving a new empty document publishes revision 1. An unchanged existing document still exits without publishing. Keep [ADR 025](#025--publish-complete-saves-and-preserve-volume-bindings) for existing revisions, barriers and uncertain results.

**Authority and races.** The [shell](../../user/shell/namespace.odin) prepares a grant for one missing name under a particular parent object. Use it for new writes, edits, single-file copies and cross-volume document moves. No sibling access or name reservation. Duplicate grants share one session. On Commit the [provider](../../shared/store/session.odin) rechecks the original parent, absence of the name and available capacity before allocating an identity and updating the parent revision. Success converts the session into access to the new document. A competing creator keeps its entry. Refusal releases staging and leaves the editor’s draft available without access to the winner. Discard and final release free unpublished extents. An accepted commit may finish after a stop. Inspect an uncertain result using fresh authority before another attempt.

**Rationale and cost.** An empty placeholder can outlive a failed copy and prevent retry. Publishing once removes an extra bank write and barrier pair. The trade-off is a possible late name conflict. The editor cannot choose a different name through this grant. Storage wire version 4 retains the first-save protocol introduced in version 2. The v1 disk format and kernel ABI are unchanged. Directories retain explicit creation. Tree copies publish each document separately and can leave a partial tree. Personal installation uses a [separate registration transaction](#durable-personal-registration).

## 069 · Keep the working directory by grant

**Accepted · Implemented for graphical and serial shells** · [Tests](../../tools/test_grid.py#L1730)

**Rule.** Retain the selected binding and the live directory. Resolve relative paths from that directory, including nested paths. Resolve an explicit `@name` from its binding every time. A rename of the directory or its ancestors preserves the working context. Deletion, withdrawal or provider loss requires explicit reselection. Never retry through a remembered spelling or match an ID against a replacement provider.

**Boundaries.** The [shell](../../user/shell/paths.odin) interprets dot components. The [provider](../../shared/store/session.odin) checks ancestry within the original root for parent navigation and name display. Stop at the selected collection, alias or workspace grant. Keep its access limits and revocation group. Build `pwd` only on request from a consistent series of current names. A path string remains a description that can go stale immediately.

**Application.** Use the same starting rules for completion, commands, both operands of a transfer, aliases and workspace creation. Check the resolved parent identities and permissions for rename. Reject recursive copies into the source even through a different alias. Apply [ADR 070](#070--move-documents-atomically-within-a-volume) to transfers between directories on the same volume.

**Rationale and cost.** Looking up a saved prefix can silently redirect work when another terminal reuses the name. Forcing reselection after every rename interrupts valid work. Ordinary child opens need neither ancestor queries nor a grant per ancestor. The shell holds at most two working handles, shared at the root when possible. Parent steps and display pay for a bounded provider walk. A concurrent publication can invalidate a display scan. The [wire protocol](../code/storage.md#protocol) introduced these operations in version 3. They remain available in version 4.

## 070 · Move documents atomically within a volume

**Accepted · Implemented in the graphical and serial shells** · [Tests](../../tools/test_grid.py#L2433)

**Rule.** On one volume, a successful document move changes the parent and name of the selected object in one publication. Preserve its identity, content revision, bytes, save token and existing sessions. An editor can finish its save through the same grant. The new parent authorizes future opens. Existing scoped grants remain in their original withdrawal groups. A directory can still be renamed only inside its own parent.

**Authority.** The [shell](../../user/shell/namespace.odin) requests two narrow grants through the selected writable parents. One fixes the original name, object and revision. The other fixes a vacant destination name. Neither reserves a name or grants directory access. Different bindings and independently scoped grants work without giving a worker a common ancestor. The shell uses volume identity and durability to choose the operation. Only the provider can authorize it.

The worker calls through the first grant and offers the second. [ACCEPT_LOCAL](../code/abi.md#calls-into-the-kernel) authenticates an offer addressed to the receiving task and consumes it without creating a handle. Only the kernel can establish that fact from the endpoint. The [provider](../../user/filesystem/main.odin) resolves both live methods in its own table and enforces their roles. Withdrawal before acceptance prevents use. A stop or withdrawal cannot roll back accepted publication.

**Integrity and recovery.** Recheck both parents, the selected name, identity and revision, and destination vacancy before publishing. Reject any mismatch without replacing a winner. The [v1 engine](../../shared/store/session.odin) advances each affected directory revision once, invalidating both listings. Success consumes both grants across all copies. After interruption recover the complete earlier or later state. A lost acknowledgement requires inspecting both paths before retry. Never fall back to a copy after a failed local move. Across volumes retain [verified copy and explicit removal](#025--publish-complete-saves-and-preserve-volume-bindings).

**Rationale and cost.** A second document can diverge from an open editor and needs free payload space. Updating metadata alone eliminates that extra allocation and verification read. The cost is a new kernel offer check and two short-lived provider sessions whose permissions and lifetimes must be tested together. Native ABI 22 and [storage wire version 4](../code/storage.md#protocol) require a coordinated rebuild. The disk format stays at v1.

## 071 · Let the shell authorize Save As

**Accepted · Implemented for the grid and serial diagnostic** · [Tests](../../tools/test_grid.py#L1800)

**Rule.** Offer Save As during editing and after a failed or uncertain save. The editor keeps the draft, caret, original grant and base revision while the user selects a destination. The [launching shell](../../user/shell/save_as.odin) suggests a sibling name from the original command without querying storage. Only the path the user confirms in the picker authorizes a new name. Use the current shell’s [working directory and explicit bindings](#069--keep-the-working-directory-by-grant), including the limits of a nested workspace. Never grant the editor a directory, collection resolver or foreground controller.

**Publication and recovery.** Return one [pending creation grant](#068--publish-new-documents-on-first-save). Check vacancy through publication, even if the user typed the original path. Publish the selected snapshot at revision 1. If the user [continued editing](#072--keep-the-editor-responsive-during-publication), keep the new document open at that revision. Otherwise exit on success. Show the chosen path and distinguish durable from volatile success. Esc, a collision, a denied destination or a failed write returns to the draft. In those cases Ctrl+S still targets the original. An unknown original result blocks that retry until reconciled. Report an uncertain copy separately. A later success elsewhere resolves neither uncertainty. Stopping the editor preserves [acknowledged edits](#079--keep-a-private-recovery-copy-in-each-terminal) and cannot roll back an accepted commit.

**Input and lifetime.** The [version 2 picker request](../../shared/protocol/save_as.odin) accepts no application-supplied path. The shell uses the offered editor lifetime to guard provider calls after launch. On the grid the shell retains the editor controller and [rotates the active grants](#033--give-each-terminal-one-foreground-job-at-a-time) in both directions. Retire queued input, repeats and delegated copies, and preserve the [tracked command](#064--control-foreground-work-from-preparation-through-completion) for Ctrl+C. The [runtime](../../shared/native/save_as.odin) retrieves the fresh pair even after cancellation. The shell revokes the picker method on command completion. Serial shares its diagnostic byte stream during the synchronous call.

**Rationale and cost.** A suggested sibling handles a simple conflict with one confirmation. An explicit binding also works when the original folder or volume is inaccessible. The shell can reuse its existing resolver and the editor can reuse first publication. No background task, backup store or periodic write is required. The lasting cost is a request handler in the waiting shell and two graphical input handoffs per selection. [Foreground protocol 4](../code/abi.md#graphical-terminal-io) requires a coordinated rebuild. The kernel ABI and disk format are unchanged.

## 072 · Keep the editor responsive during publication

**Accepted · Implemented for the grid and serial editor** · [Tests](../../tools/test_grid.py#L1900)

**Rule.** Publish one immutable snapshot at a time. The [editor](../../user/files/saving.odin) continues to accept navigation and text edits while storage is busy. Show progress during a delay. Close on success if the user has made no further edits. Keep the editor open after further editing, including an edit later undone or refused at a limit. Defer the decision to close until input ready alongside completion has been handled. Never queue a second save, replace the draft by reloading, open another picker or discard changes during publication.

**Identity and recovery.** On confirmed success the snapshot becomes the base at the returned revision. Preserve the live draft and caret. After first publication or [Save As](#071--let-the-shell-authorize-save-as) use the provider’s resulting document grant, even across a rename. A copy becomes the current document only on success. Compare live bytes with the acknowledged snapshot to determine unsaved changes. A failure leaves the previous base and latest draft intact. An unconfirmed commit is [uncertain](#025--publish-complete-saves-and-preserve-volume-bindings). Never claim rollback from a missing reply or a forced stop. Ctrl+C terminates the command immediately. [Recovery](#079--keep-a-private-recovery-copy-in-each-terminal) separates the live text from the snapshot whose commit may still complete.

**Input boundary.** For a normal save on the grid, refresh the continuing editor’s input generation without changing reader, line, tracked command or focus. Drop queued text and repeat state through the driver. Preserve pending cancellation and desktop actions. An inactive terminal cannot reset another terminal’s input. [Save As](#071--let-the-shell-authorize-save-as) already returns a fresh pair. Serial clears queued bytes at the console. Its diagnostic UART has no device generation.

**Rationale and cost.** A delayed provider used to make the editor stop processing input and then discard the queue on success. [Waitable replacement](../../shared/storage/replacement.odin) uses [one existing request slot](#052--combine-synchronous-calls-with-waitable-operations) for Begin, each Write and Commit in turn. The snapshot adds up to 4 KiB of document data on the existing stack per active save. The file tool now requires [one additional image page per protected command](#066--protect-one-foreground-command-per-terminal), or 8 KiB of protected capacity across both terminals. The work stays in the editor, with one extra input boundary for ordinary saves, a feedback deadline and explicit handling of racing events. There is no polling, new worker or background copy service. The input target protocol advances to version 2. The kernel ABI, storage protocol and volume format stay unchanged.

## 073 · Page directory listings with optional literal filters

**Accepted · Implemented** · [Tests](../../tools/test_grid.py#L709)

**Rule.** Open one cursor through an authorized directory. Bind optional literal prefix and suffix bytes and a directory-only constraint at open. Return complete name and type records in bounded pages. Plain listings and recursive copies use the same cursor with no filter. Never expose unrelated directories or confer child access through a match.

**Consistency.** Bind the directory revision, require the next matching offset and signal the end explicitly. [Validate each page](../../shared/storage/listing.odin) before exposing any name. Keep [completion](../../user/shell/path_completion.odin) under its cancellable command ticket until the scan finishes. On cancellation, withdrawal, changed membership, malformed replies or missing termination, discard partial matches and preserve the line and caret. The shell owns quoting, root bindings, printable text, common insertion and previews.

**Rationale and cost.** A request per name delays subsequent input. Plain pages help short names but can hold only one 255-byte name. A selective filter avoids sending those unrelated records. The provider learns the unfinished component on Tab. It receives no command line or shell syntax. Each request scans at most the fixed 256-entry v1 table. A blocked provider can still delay completion. Return at most 456 bytes per page and keep one page per active reader. [Storage wire v5](../code/storage.md#protocol) introduced paging without changing the native ABI or disk format. [Private seals](#private-staging-and-sealing) now use wire v6.

## 074 · Recover the latest committed metadata

**Accepted · Implemented** · [Tests](../../tools/test_storage.py)

**Rule.** An acknowledged save or uninstall must survive the loss of any one metadata block. [Protected v1](../code/storage.md#volume-and-recovery) gives each alternating bank two independently checked roots, twenty page checksums and one page of XOR parity split between the roots. Write new payloads and the inactive bank, flush, write both roots and flush before acknowledging durability. A failed publication still requires remount and reconciliation.

**Recovery.** Establish the latest commitment before checking its bank. Require at least one trustworthy record per slot, including a checked empty marker for an unused slot. Either copy can establish a generation after an interrupted write. Reject conflicting descriptions of the same generation. Reconstruct one bad index page in memory only with both matching fragments. Verify the repaired page, full bank and graph. If the latest state cannot be established, refuse attachment. Never substitute an older bank or reformat on error. Payload damage still disables writes and preserves access to healthy siblings.

**Rationale and cost.** Falling back after a successful publication can undo a save or restore a removed app. Refusing all damaged volumes would make a single lost page an outage. This layout adds two reserved blocks and one write per publication, keeps two barriers and avoids a second bank write. It protects against accidental damage within one block. Loss of the device, concurrent independent faults and deliberate forgery remain outside that guarantee. Use an [offline verified copy](../guides/storage.md#upgrade-an-existing-workspace) for the incompatible layout. Preserve volume and object identities, revision and token history, private seals, installations and bindings. This leaves the planned v2 format separate.

## 075 · Bind update approval to the exact build

**[Implemented](../../user/shell/install.odin) for personal applications.** When a package would replace a different build, the main shell shows the installed revision, both commands, full package SHA-256 fingerprints and requested access. It escapes unsafe command bytes and pages long names. Accept only a fresh `yes` followed by Enter. The optional `--replace` spelling grants no authority. First installs and verified identical retries proceed without a replacement prompt.

**Why.** A pathname can point to another package by the time someone runs a second command. A copied application UUID says nothing about the publisher. Keep the checked document open and the decision in one operation. The fingerprint identifies bytes. Users still need a trustworthy source.

**Enforcement.** The shell owns the [prompt](../../user/shell/confirmation.odin), the input grant and the pending [installation session](../code/storage.md#installation-records). Accept one proposal from the trusted validation worker. Check the candidate, volume, installation object, expected and target revisions and operation token together. Only then give the worker that restricted session. Recheck the original document before staging and publication. The provider verifies the planned seal and rechecks the installation and command at publication. An intervening uninstall and reinstall invalidates the old approval even if the revision number matches.

**Cost and recovery.** A prompt holds a worker, a document grant and a session. It reserves no payload or record pages and blocks no competing installation. Cancellation abandons the plan. Reconcile a lost registration reply by reading inventory. Never replay a replacement automatically. A new attempt that would still change the installation needs fresh approval. [Guest tests](../../tools/test_application.py) exercise two terminals and [provider tests](../../shared/store/registration_test.odin) cover stale and mismatched approvals.

## 076 · Verify document blocks before use

**[Implemented in the v1 store](../../shared/store/volume.odin).** Verify each newly fetched data block before returning any of its bytes, including on an already open document. A revision check detects a competing edit. It cannot detect a bad read of that same revision. [Metadata recovery](#074--recover-the-latest-committed-metadata) protects the committed index. Data checks also cover the interval between mount and the next save.

**Rule.** Check a single-block document against its committed checksum. For larger objects, retain the running checksum at each interior 4 KiB boundary during the whole-object mount scan and during [staged writes](../../shared/store/session.odin). Verify the actual page using its two boundaries and only its logical bytes. Never serve an object whose scan failed. Staged boundaries become reachable only through successful publication of their exclusive extent. Reuse a verified session page only for the same block and revision while the object is healthy. Keep independent SHA-256 verification for [private builds](#private-staging-and-sealing).

**Failure and recovery.** Discard a mismatch and read once more. An unresolved mismatch on committed data quarantines the object, including prior sessions, and makes the volume read-only. Healthy siblings remain accessible. A damaged private seal also disables registry operations. Abandon an invalid unpublished stage without publishing it. Preserve editor drafts on failed reload and allow [Save As](#071--let-the-shell-authorize-save-as) to another writable volume. Never substitute an older revision.

**Cost and limits.** A healthy cache fill adds one checksum over at most 4 KiB and no extra disk transfer. A hit needs no rehash. The provider uses eight bytes per block of workspace, at most 128 KiB for a 64 MiB v1 disk. It reuses the inactive RAM disk buffer. Checkpoint lifetime depends on single-provider serialization and exclusive staging. The current mount already reads all payloads. A format that permits lazy mounting should reconsider persistent block checks. These checks detect accidental corruption and cannot authenticate a malicious disk. The [host tests](../../shared/store/integrity_test.odin) and [graphical scenarios](../../tools/test_grid.py#L2931) cover retry, refusal and draft recovery. No disk or wire migration is needed.

## 077 · Reconcile interrupted editor saves

**Implemented for durable documents.** A missing Commit reply can mean the revision is already on disk. [Keep editing](#072--keep-the-editor-responsive-during-publication) while the [launching shell](../../user/shell/save_recovery.odin) checks the exact operation once. Never replay a write automatically. Confirmed success advances the base to the submitted snapshot. Preserve later changes and their caret. For a confirmed [Save As](#071--let-the-shell-authorize-save-as), subsequent saves follow the new object.

**Authority and evidence.** The shell retains the selected grant and at most one alternative for this job. It starts the transaction and records the provider’s receipt privately, including a [session copy](#079--keep-a-private-recovery-copy-in-each-terminal) on the grid. The editor writes the snapshot directly. The [provider](../../shared/store/save.odin) reserves the high bit of the save token for its own operations, separates live restart attempts and advances the allocation watermark in the same publication. This requires no extra normal-path disk barrier. The cost is a broker round trip, bounded state and gaps in object numbers.

**Recovery.** Resolve a fresh, independently authorized writable collection. Check containment, volume, original object and next revision, length and exact operation token. For first publication, check the original parent and leaf at revision one. Require a successful fresh flush before confirming durability. An unchanged existing revision, or an absent first name whose publication would have advanced the watermark, permits explicit retry. Ambiguous damage, a competing revision, lost authority or a failed check leaves the draft unresolved. A restricted workspace cannot regain a root from a dead grant. Keep Save As available wherever a destination can still be authorized.

**Limits.** Only the latest revision supplies evidence. A complete publication history would answer more questions after later edits, but would require persistent retention and reclamation. The check covers both a live editor and a [restored grid draft](#079--keep-a-private-recovery-copy-in-each-terminal) in the same boot. A restored draft never regains a writer from a receipt. See the [wire contract](../code/storage.md#editor-save-recovery) and [guest tests](../../tools/test_grid.py).

## 078 · Require a live storage barrier before guest power changes

**Implemented on the Q35 grid.** Give each main graphical shell a dedicated power route. A user can run `reboot` or `shutdown` without host intervention. Refuse the request if a foreground operation or a [retained draft](#079--keep-a-private-recovery-copy-in-each-terminal) is pending in either terminal, including a closed window. Never terminate an editor or discard its draft to make the request succeed. Finish or stop other jobs explicitly. Temporary data still disappears on restart.

**Division of responsibility.** The [shell](../../user/shell/power.odin) checks the dedicated temporary slot first so it can report [permanent retirement](#080--allow-guest-power-after-confirmed-temporary-provider-retirement) before taking any holds. It drains providers in slot order under one eight-second deadline. Each [provider](../../user/filesystem/power.odin) serializes the request after earlier work, refuses unfinished staging, flushes durable media and returns a grant that keeps it quiescent. Reject subsequent requests until the final grant closes. A failed step, abandoned reply or shell exit releases the holds. A refusal leaves the system running. A [confirmed final exit of the dedicated RAM provider](#080--allow-guest-power-after-confirmed-temporary-provider-retirement) is the only exception for a configured slot. A missing disk barrier still blocks power. Release earlier holds and keep [healthy volumes usable](../../tools/test_lifecycle.py).

**Final check.** [Init](../../user/init/power.odin) rechecks both command records, retained drafts and the temporary provider’s retirement status. It samples readiness on each required provider directly through the kernel. A restarted provider cannot inherit the former instance's ready state. Init never waits for disk I/O or a reply from a provider. Only init with the factory can invoke the [platform operation](../../kernel/power.odin). The QEMU fixture uses the Q35 reset register and S5 encoding after checking the chipset and firmware timer. Physical machine power control is outside this profile.

**Why hold the barrier.** A flush alone permits a later write before the last device is ready. Blocking init across multiple flushes would also stop independent launches and failure handling. A temporary grant per provider bounds the cost and uses the existing last-copy release mechanism. A failed attempt may briefly refuse other storage work. A general driver shutdown protocol, suspend and application session restoration are separate work.

## 079 · Keep a private recovery copy in each terminal

**Implemented on the graphical grid.** A user can stop a blocked editor immediately and recover the last acknowledged text and caret with `edit` in the same shell context. Offer recovery after Ctrl+C, a remote stop, an editor fault or replacement of the main shell. Use `edit discard draft` to forget the copy explicitly. Refuse another editor in this terminal while a copy is pending. Other commands and the other terminal remain available.

**Ownership and cost.** The [editor](../../user/files/checkpoint.odin) sends the first changed draft in at most nine packets, then only a splice or caret position per change. Wait for acknowledgement before drawing, including while storage is busy. An incomplete first transfer never becomes visible as a recovered document. Seed an unchanged draft before publication too, including an empty first save. This costs an extra synchronous terminal call per subsequent edit or caret move. The [session](../../user/compositor/drafts.odin) already survives both processes. It holds one 4 KiB document and bounded metadata on its existing stack. There is no new service, periodic work or disk write for recovery. The [command reservation](#066--protect-one-foreground-command-per-terminal) grows by one image page per terminal.

**Authority.** Derive separate editor and shell methods from the [foreground controller](#033--give-each-terminal-one-foreground-job-at-a-time). Revoke the editor method when the job retires, including delegated copies. Keep it through a picker rotation. A replacement main shell retains the session identity. A nested workspace must resolve its own draft before normal exit. If that workspace dies, invalidate the owner before reusing the stack slot. The main shell can explicitly discard the orphan but cannot retrieve it. Neither a view, a sibling terminal nor a stop grant can fetch the copy.

**Publication.** Before releasing the writer, the [shell](../../user/shell/save_recovery.odin) records the provider receipt separately from editor text. The terminal holds no filesystem grants. On recovery the shell checks the interrupted snapshot under [independent authority](#077--reconcile-interrupted-editor-saves). Report durable, absent or unknown. Keep earlier uncertainty visible even after a later save. A confirmed snapshot says nothing about subsequent edits. Never replay a write, reopen by path or pass the recovered writer to the new editor. Ctrl+S on the detached draft uses [Save As](#071--let-the-shell-authorize-save-as) with a fresh name.

**Retention and limits.** Clear the copy after successful publication without continued edits, successful reload, unchanged close or deliberate discard. Refuse [guest power changes](#078--require-a-live-storage-barrier-before-guest-power-changes) while either session holds a draft, including the gap between child exit and shell resumption. The copy lasts only for the terminal session. Host reset, terminal loss and power loss can destroy it. Serial diagnostics have no recovery store. See the [private protocol](../code/abi.md#graphical-terminal-io) and [guest scenarios](../../tools/test_grid.py).

## 080 · Allow guest power after confirmed temporary provider retirement

**Implemented on the Q35 grid.** If the dedicated `@temporary` provider has permanently exited, report that loss and allow `shutdown` or `reboot` once the remaining [power checks](#078--require-a-live-storage-barrier-before-guest-power-changes) pass. Keep its collection unavailable until the next boot. Reboot starts a fresh RAM volume.

**Required evidence.** [Init](../../user/init/storage.odin) records the role it launched, its control and watch, the retry count and whether it collected the final exit. Require the dedicated slot outside the disk table and the RAM-only Storage role, which receives no disk grant or driver mapping. Require a collected completion, exhausted retry budget and no remaining control or watch. Closure alone, a stalled service, an unsuccessful last launch and a restart-limit lookup error are insufficient. The main collection provider on a volatile boot also requires a live barrier.

**Why.** Once this RAM process has exited, its temporary files are gone. Waiting for its approval would force a host reset despite healthy disks. Ignoring all temporary providers would also skip live work. The [shell](../../user/shell/power.odin) distinguishes retirement before acquiring holds, without an extra provider request. It may hold one extra endpoint while it drains the earlier slots. [Init independently rechecks the evidence](../../user/init/power.odin) before the platform call. A pending command, a [retained draft](#079--keep-a-private-recovery-copy-in-each-terminal), any missing disk barrier or a failed flush still prevents the transition. Revisit eligibility if temporary storage gains persistent responsibilities.

## 081 · Allow one user-requested shell retry in the original terminal

**Implemented on the Q35 grid.** Stop after the initial shell and [three automatic replacements](#017--supervise-the-shell-in-init). Keep the terminal, [private draft](#079--keep-a-private-recovery-copy-in-each-terminal), output root and [role reservation](#056--reserve-recovery-capacity-for-each-supervised-role). Select the stopped window with Ctrl+]. Press Ctrl+R when the compositor shows `Retry with Ctrl+R` to start one supervised shell in that session. Press Ctrl+] again at the new prompt. Use `edit` to recover the draft with its caret and Save As to choose a fresh destination. The sibling gains no recovery or discard rights. [Guest power guards](#078--require-a-live-storage-barrier-before-guest-power-changes) still cover both sessions.

**Admission.** [Init](../../user/init/supervisor.odin) requires a collected completion or a failed construction that left no running child. Withdraw previous output descendants and retire the managed command. The terminal withdraws the old reader and job controllers. A missing monitor after START leaves replacement disabled. Once the terminal has consumed its last diagnostic, [offer the stopped attempt number](../../user/init/reports.odin) to the current desktop. Consume it once before scheduling the launch. A failure produces a new stop without replenishing automatic retries. Refuse counter wrap. Revoke the desktop method on loss. Its successor can observe remaining offers.

**Deliberate activation.** The [compositor](../../user/compositor/shell_recovery.odin) draws the control above the client area. Only after presentation may a fresh keyboard generation arm the slot-specific action. Discard old text, key holds and repeat events. A focus change disarms it. Clear selection before requesting a retry. Replacing the input service cannot acknowledge a pending shell handoff. The new shell’s first read still requires deliberate focus. A healthy editor keeps Ctrl+R for reload. No shell command, renderer or draft contents can authorize recovery.

**Why.** A permanent stop stranded a private draft and blocked orderly shutdown. The existing shell already handles detached drafts, save reconciliation and destination authorization. Keeping its protected capacity occupied while stopped and adding one desktop endpoint preserves that path under resource pressure. The desktop waits on readiness without polling. The existing fixed report queue suffices because a new attempt requires the previous reports to have drained. A repeatable startup defect could still prevent recovery. Reconsider an independent rescue environment if the normal shell cannot reliably reach a prompt. Serial diagnostics and shared service exhaustion retain their separate policies. See [Q35 scenarios](../../tools/test_lifecycle.py#L352).

## 082 · Retry a stopped desktop through the boot devices

**Rule.** When the grid input service, compositor or desktop supervisor exhausts its [automatic restarts](#035--separate-exit-monitoring-from-desktop-recovery-policy), keep the sessions, applications and [private drafts](#079--keep-a-private-recovery-copy-in-each-terminal) alive. Suspend ordinary input and presentation. Offer one supervised rebuild for a fresh F12 press and release at the boot display’s prompt. Require Ctrl+] to focus a window afterwards. Never spend or replenish another role’s automatic allowance for a deliberate withdrawal.

**Why.** A final warning left people unable to save work that still existed. The boot devices can offer a way back even when all three shared services are gone. They need only fixed messages and a single gesture. Rebuilding the group costs a full redraw and fresh bindings, but eliminates reliance on partially connected survivors. Keeping [reserved capacity](#056--reserve-recovery-capacity-for-each-supervised-role) through the stop leaves less capacity available for other work. No extra process, application recovery API or kernel change is needed.

**Q35 implementation.** [Init](../../user/init/stopped.odin) withdraws the desktop’s authority and submits one [device request](../code/abi.md#graphical-terminal-io) at a time while continuing unrelated supervision. The [keyboard](../../user/keyboard/main.odin) and [display](../../user/display/stopped.odin) revoke ordinary grants, including delegated copies. Init collects all three old instances before offering recovery. Only after the prompt is painted does the driver discard pending input and accept a complete gesture. The [replacement desktop](../../user/compositor/desktop.odin) uses the exact pending service reports and fresh grants. It confirms readiness after the open views attach and it clears focus again. A failed start or monitored exit during reconstruction requires a new offer. See the [limit cases](../../tools/test_lifecycle.py#L91) and [two-document recovery](../../tools/test_lifecycle.py#L647).

**Limits.** This path handles reported exits with surviving sessions and responsive boot devices. A failed keyboard driver disables input for the boot. A lost display, a peer that never responds or a reproducible startup fault can still prevent recovery. Resetting the VM can lose unsaved changes. Reconsider an independent rescue interface if the normal desktop repeatedly cannot reach a usable state.

## 083 · Contain session loss to one terminal

**Rule.** A failed terminal session ends the work owned by that session. Keep the sibling usable, including its applications and [private draft](#079--keep-a-private-recovery-copy-in-each-terminal). Show a trusted warning that unsaved changes may have been lost. Ctrl+1 or Ctrl+2 on the corresponding panel requests one fresh session. Its prompt starts inactive. Require Ctrl+] before typing. Never replay a command or infer that an interrupted write failed.

**Why.** Requiring two live session grants during desktop reconstruction made one session failure strand both windows, even after [emergency desktop recovery](#082--retry-a-stopped-desktop-through-the-boot-devices). Permanently disabling the slot would make users reboot to regain the second terminal. A fresh session restores that capacity without lending the survivor any of its sibling’s authority. The dead session’s private text cannot be recovered by relaunching it. Preserving that text through loss of its owner would require a separate recovery store.

**Current Q35 implementation.** [Init](../../user/init/sessions.odin) watches each reserved session control. [Exit readiness](../code/abi.md#waitable-events) on a started nonessential child permits continued grant issuance until exit. Collection still requires the unique wait. Init withdraws slot-specific launch and diagnostic grants, retires managed work, terminates and collects the old shell and clears its reports. Only a collected session can be omitted from the draft checks. Live jobs, surviving drafts and all required storage barriers still guard power changes.

The [desktop](../../user/compositor/session_recovery.odin) retires the old view and publishes a compositor-owned panel. The input service revokes the affected route before arming the shortcut. The desktop consumes an exact, single-use offer. The successor receives fresh input, snapshot and shell grants. Replacing shared services while a slot is lost restores the panel and binds only live sessions. See [the two guest cases](../../tools/test_lifecycle.py#L749).

**Cost and limits.** Init retains an exact termination grant per graphical shell. It derives action and focus endpoints from the watched input control on demand, freeing two persistent handle slots. Session reservations keep the existing task and frame capacity available during loss. There is no polling or extra copy of draft content. This handles exits. A hung session needs separate detection.

## 084 · Use protected memory objects and bounded copies

**Rule.** Use [one native presentation lifecycle](hardware-profiles.md#surface-buffer-transport) for protected buffer sharing and bounded copies. Allocate a bounded set of reusable, fixed-size, page-backed objects. Charge the actual storage and page tables once against the authorized budget. Keep graphics policy in user space. An application using terminal text I/O needs no memory grants.

**Protection.** Scope every grant to the allocation, recipient and access mode. Allow one writer or read-only consumers. Enforce withdrawal of all write access before publishing shared data. Exclude execution, arbitrary aliases and concurrent writable sharing. Reject stale grants after withdrawal, exit and reuse. Reclaim CPU mappings on task loss. Reuse storage only after every consumer has finished and zero it before reassignment across security contexts. CPU access confers no DMA rights. Keep [device completion and revocation](hardware-profiles.md#gpu-driver-strategy) separate.

**Rationale.** A scroll changes enough pixels to make repeated small synchronous calls costly. A caret edit can be cheaper to copy than to remap. Supporting both keeps the window contract independent of data size and memory placement. Sharing adds permission changes, accounting and failure handling. A common memory object avoids a graphics-specific kernel interface. Automatic transport selection requires [measurements](hardware-profiles.md#evidence-for-each-optimization). Keep buffer counts, mapping technique, device types and transfer sizes out of the application contract.

**MVP scope and status.** The [Q35 diagnostic](../../tools/test_memory_objects.py) exercises [reusable CPU objects](../../kernel/memory_object.odin) and [independent release](#085--release-each-buffer-after-its-last-use) through a test-only factory. Ordinary applications have no object interface. The legacy Bochs path uses [private images](#039--allocate-private-memory-separately-at-launch) and [selective copies](#036--version-terminal-snapshots-and-redraw-changed-regions). The [paired grid](#088--transfer-window-damage-in-bulk) lends protected CPU images to synchronous calls and [waitable requests](#090--keep-output-staging-and-commit-asynchronous). See [ADR 089](#089--verify-presentation-by-displayed-content) for software qualification and its limits. General resizing, file mappings, copy-on-write and a public shared memory API are outside the MVP.

## 085 · Release each buffer after its last use

**Rule.** Track each [allocation](#084--use-protected-memory-objects-and-bounded-copies) independently. Allow one writer. Publish only a complete image, including a valid base for any partial update. Identify work by the current grant generation, allocation and submission sequence. Authenticate the consumer and match its exact outstanding use. Reject stale and duplicate completions, including after replacement. Keep release waitable alongside other events and retain it until collected.

| Event | What it establishes |
|---|---|
| Submitted | The producer finished and the owner has withdrawn write access. |
| Accepted | The consumer validated the handoff and took responsibility for the registered uses. |
| Presented | The backend confirmed its specified display event. State what it can actually observe. |
| Released | The last reader or device operation on this allocation finished. The owner can authorize reuse. |

**Ordering.** A copy can release its source while a separate output is still waiting for presentation. A retained image used for redraw remains protected. Direct scanout can keep reading an image after it first appears. In that case wait for confirmed replacement or retirement. Only the [matching display acknowledgement](#060--activate-input-after-the-selected-frame) can enable input for a pending selection. Release carries no focus authority.

**Recovery.** Withdraw provisional access before discarding a cancelled write or a rejected handoff. After acceptance, cancellation can suppress presentation or activation but cannot release a live reader. Confirm CPU grant withdrawal or task teardown. If acceptance or device completion is uncertain, quarantine the affected storage until completion or safe revocation is proven. Preserve the other window and its recovery capacity. Never substitute a timeout for completion.

**Why.** Holding every source through presentation delays rendering even after a copy has finished. Reusing storage on acceptance can corrupt a slow reader. Tracking exact uses costs bounded state and cleanup per allocation. It lets the same window protocol serve a software copy and a backend that retains scanout buffers. Applications using terminal I/O have no new synchronization duties. Buffer counts, scheduling and device choice remain independent.

**MVP implementation.** The [grid](../../user/compositor/frame.odin) copies paint data and retains its private front image. The scene checks the exact selection after display acceptance, including the fenced switch and flush on the [paired grid](#087--present-complete-images-through-virtio-gpu-2d). This software acknowledgement gives no evidence of physical scanout. A [separate Q35 exercise](../../user/init/frame_probe.odin) uses [CPU leases](../../shared/protocol/frame_lease.odin), real mapping withdrawal, two readers and waitable release. The two-reader bound is local to that exercise. The [paired grid](#088--transfer-window-damage-in-bulk) withdraws a reader on reply or exit. The view resumes after the copy. The [scene](#090--keep-output-staging-and-commit-asynchronous) regains its image after staging and collects device completion independently.

**Asynchronous handoff.** The [kernel](../../kernel/bulk.odin) freezes the writer and binds the loan to an idle request slot before queueing work or waking a reader. Failed submission clears the loan and restores the writer. This ordering allows immediate acceptance. Serialization with cancellation, exit and mapping changes still relies on [single-CPU kernel entry](#004--allocate-at-launch-and-take-turns).

## 086 · Bound each output to one pending presentation

**Rule.** Start with a front and a working image per window. Allow at most one submitted image awaiting presentation per output. Prepare the next one while it waits if [buffer ownership](#085--release-each-buffer-after-its-last-use) permits. Keep the newest logical state per window. Combine ready changes at the next opportunity and use the last valid image for a late window. Do not wait for every window to finish.

**Backpressure.** Defer ordinary redraws before freezing a snapshot or taking storage. Recompute damage against the exact acknowledged base, rebuilding if necessary. Preserve all terminal operations, input order and control requests. Service binding changes, cancellation, recovery and [selection](#060--activate-input-after-the-selected-frame) independently of ordinary redraw permission. A late completion must match the outstanding submission on the same output. Never grant focus on a timer or on buffer release.

**Timing.** Schedule against each output’s own timing feedback and measured preparation time. Use absolute deadlines, skip missed intervals and sleep indefinitely without work. Keep the refresh rate out of the application contract. An estimated clock can limit work but cannot establish when pixels became visible.

**Why.** A queue of old frames can delay a new keystroke by a refresh interval per queued image even when throughput looks good. Two images can leave the writer waiting for a slow reader. If measurements attribute missed deadlines to that wait, compare a spare at the same queue limit. A spare costs memory and may cause unnecessary drawing. A deeper submission queue requires separate justification.

**MVP status.** The [grid](../../user/compositor/experiment.odin) checks a single [output slot](../../user/compositor/frame_schedule.odin) across the two windows before replacing a retained front. The Bochs path uses synchronous display calls. The [paired path](#090--keep-output-staging-and-commit-asynchronous) can group both ready windows into one presentation. The [session](../../user/compositor/terminal_session.odin) retains the latest content while its view is busy. The [paced Q35 test](../../tools/test_frame_schedule.py) additionally gates ordinary reads on estimated deadlines. The boot display has no refresh feedback. Its normal path remains event driven. The [feedback build](#100--qualify-per-output-timing-before-pacing) remains experimental. The qualified guest submits immediately.

## 087 · Present complete images through Virtio-GPU 2D

**Rule.** Use two separately backed resources for the Q35 MVP output. Only the trusted display service may map device registers and DMA memory. Build the next complete image off screen, repairing any stale regions before a partial update. Transfer to the hidden resource, select it and flush. Require a matching fence at each step. Only then acknowledge the [outstanding presentation](#086--bound-each-output-to-one-pending-presentation) and allow reuse of the previous target. [Selection](#060--activate-input-after-the-selected-frame) remains a separate compositor decision.

**Why.** Updating an active resource lets a display reader observe a partially constructed frame even before flush. A second host resource separates construction from presentation at the cost of another backing and explicit repair. Keep the device commands and pixel layout behind the display service so future backends can replace them independently of clients. Retain Bochs for comparison and diagnostics.

**Completion and recovery.** Wait on the queue interrupt with an absolute deadline. Validate the descriptor, response and fence even after a wakeup. Keep both images reserved across uncertain completion. Allow bounded recovery after confirmed device reset with fresh queue state, matching geometry and a full rebuild. Otherwise withhold acknowledgement, stop input and [quarantine](#085--release-each-buffer-after-its-last-use) device memory. Never activate a selection on timeout.

**MVP status.** The [volatile paired grid](../../tools/virtio_grid.py) uses two 8 MiB backings, [one batch per scene operation](../../user/display/scanout_pair.odin) and one reset attempt per boot. It uses [bulk transfers](#088--transfer-window-damage-in-bulk) for window content and [asynchronous batches](#090--keep-output-staging-and-commit-asynchronous) for ordinary frames including trusted decorations. Layout changes and recovery panels still use synchronous tiles. The [MVP kit](#104--ship-one-paired-kit-with-two-host-windows) uses the same paired display for both host windows. Device completion alone cannot establish when the host window or monitor displayed an image. Require sustained visible 60 Hz at 1920 × 1080, input latency measurements and progress under load on the supported graphical path.

## 088 · Transfer window damage in bulk

**Rule.** Keep a complete working image in the view and a retained front for each window in the scene. Use [protected CPU objects](#084--use-protected-memory-objects-and-bounded-copies) and a bounded list of changed rectangles across both the view-to-scene and scene-to-display boundaries. Keep small copies available for sparse updates. Validate the whole request before changing the retained image. A partial update must name the last acknowledged base on the current paint grant. Require a full image on first use or a lost base. Only the compositor places windows, draws the header and caret and [activates input](#060--activate-input-after-the-selected-frame).

**Scrolling.** The bitmap view may reuse pixels only when the exact old grid proves the new content. Include every moved destination in damage. Redraw uncertain cells normally. Keep this optimization local and removable. Retain it only when it improves the time through display acknowledgement. Neither terminal applications nor display drivers need a scrolling operation.

**Why.** A dense scroll can require hundreds of calls for one terminal. One submission per changed body at each boundary bounds that cost. A retained copy lets a stalled view leave a complete window available for relocation or focus changes. It costs memory bandwidth. Copying unchanged margins can also force extra repair on the older output image. Limit the work to changed columns and skip repair only where replacement is certain.

**MVP status.** The [volatile paired grid](../../tools/virtio_grid.py) uses [request-scoped read access](../../kernel/bulk.odin), [local bitmap reuse](../../user/compositor/bulk.odin) and [direct conversion into the hidden output](../../user/display/scanout_pair.odin). The view offers one image. The trusted display service can read both retained fronts while staging [one complete output batch](#090--keep-output-staging-and-commit-asynchronous). No ordinary application gains memory or device rights. The [release guest](#104--ship-one-paired-kit-with-two-host-windows) uses the same transfers. The legacy Bochs configuration retains the original copy path.

## 089 · Verify presentation by displayed content

**Rule.** Qualify one reproducible graphical QEMU configuration for [v0.1.0](#031--freeze-the-v010-mvp) in software. Use the actual interactive host input and display paths on the persistent candidate. Compare with stock QEMU under the same guest load. Keep frontend selection and measurement outside the application contract. Reserve independent physical verification for hardware qualification.

**Acceptance.** Sustain continuous numbered scrolling at 1920 × 1080 for ten minutes at the measured 60 Hz-class rate while typing in the other terminal. Account for every due update through production, host submission and observation as the newest coherent number in the window. Require no skipped production slots or missing numbered updates. Check independent window observations against the recorded host stages. Report long intervals, ambiguous samples and missing observations separately. Reject interrupted runs. Verify typing, focus safety, recovery, idle behavior and useful background progress. Report key-to-window latency including p95, p99 and the number of matched edits. Target 8 ms for guest work at 60 Hz. That budget is separate from the display period and input latency.

**Why.** A guest fence can precede a host redraw. Average throughput can hide successive gaps. Correlating numbered content across independent software observers exposes lost updates even when a driver reports success. A window can still change more than once between physical refreshes and the X11 counter cannot identify scanned content. Software qualification makes a reproducible claim about the VM. It leaves physical delivery, tearing and physical input latency unverified. Require independent evidence before making those claims.

**MVP status.** The [software check passed](../manual/18-roadmap-and-limits.md#181-the-v010-release) for the immediate paired guest on KVM with the [interactive X11 Vulkan window](#103--integrate-the-host-window-with-the-guest-keyboard). The separate 8 ms guest-work target remains unverified.

**Measurement paths.** The [diagnostic](../manual/16-testing.md#measuring-presentation) records guest stages, numbered window samples, changes in the typed cell and available X Present events. It does not prove physical cadence, measure physical input latency or qualify a release frontend. The [installed workload](#096--measure-the-persistent-candidate-with-an-ordinary-application) uses the paired candidate without guest instrumentation. An optional [X11 counter observer](../manual/16-testing.md#comparing-window-updates-with-the-x11-refresh-counter) compares window reads around independent notification receipts. A counter alone cannot identify the image scanned out.

## 090 · Keep output staging and commit asynchronous

**Rule.** Hand a complete, bounded description of the next output to the existing display service. Keep [one presentation outstanding](#086--bound-each-output-to-one-pending-presentation) per output across staging and commit. Include ready windows together without waiting for a late sibling. Retain the newest logical state while busy. Preserve ordered terminal operations and input. Let the scene process control, revocation and focus cancellation during either phase. Keep the last complete output until the switch.

**Ownership.** Release [each source](#085--release-each-buffer-after-its-last-use) after its final read. Authenticate results by the exact request, live binding and per-window sequence. Only a successful device acknowledgement for the current [selection](#060--activate-input-after-the-selected-frame) can enable input. Cancellation removes activation authority immediately. A delayed reader keeps its access until withdrawal. Device loss with uncertain completion requires [quarantine](#087--present-complete-images-through-virtio-gpu-2d). A native flip can retain the submitted allocation until replacement. A firmware copy can report copy completion only.

**Why.** A waitable switch alone still blocks control during a long conversion or copy. Allowing both waits to overlap control work costs a bounded set of completion records and more care during teardown. The two existing images per window suffice for rendering and retention. A deeper queue would preserve obsolete work and add input latency. There is no new application protocol, worker process or GPU requirement.

**MVP status.** The [paired grid](../../user/compositor/async_grid.odin) uses [protected submission](../../kernel/bulk.odin) for staging and a second waitable request for the switch and flush. The [display](../../user/display/scanout_pair.odin) validates every contributor before writing the hidden image. The [delay tests](../../tools/virtio_grid.py) cover both waits and superseded selection. Startup, layout changes, shell status transitions and recovery panels retain synchronous paths. Storage reuse waits for the previous batch to drain. The [persistent fault tests](../../tools/test_paired_mvp.py) combine delayed output with focus changes and lost flush completions with storage activity. The tested configuration passed [software qualification](#089--verify-presentation-by-displayed-content) while scrolling, typing and saving.

## 091 · Qualify graphical performance on KVM

**Rule.** Use Q35 with KVM and the host CPU model for the [60 Hz software release gate](#089--verify-presentation-by-displayed-content). Keep TCG with the max CPU model for portable functional testing and development. Both profiles use the same guest image, one virtual CPU and the same device and storage contracts. Keep accelerator selection in the host launcher. Identify the requested profile, fail visibly if it cannot start and require an explicit choice to change profiles.

**Why.** Hardware virtualization leaves more time in the frame budget for the terminal, storage and other work. Requiring software emulation to meet the same timing goal could favor changes specific to the emulator. KVM requires a compatible x86-64 Linux host and permission to use hardware virtualization. Retaining TCG on the same image lets people exercise functionality on other hosts without maintaining a separate OS port. Neither accelerator can establish which frames reached the monitor.

**MVP status.** The [source and kit launcher](../../tools/mvp_vm.py) and [paired grid](../../tools/virtio_grid.py) default to KVM for interactive use. Functional tests default to TCG. The [acceptance](../../tools/test_mvp.py) and [timing](../../tools/cadence.py) harnesses check KVM activity through QMP. Both the Bochs baseline and the [paired guest](#095--qualify-paired-output-on-a-separate-persistent-candidate) support persistent storage. See the [kit launch policy](#104--ship-one-paired-kit-with-two-host-windows).

## 092 · Test pacing at the final output switch

**Rule.** Keep immediate submission as the default. Test a bounded, interruptible wait after staging and before the [asynchronous commit](#090--keep-output-staging-and-commit-asynchronous). Present the first update after idle immediately. Use absolute deadlines for sustained ordinary updates. Submit late work immediately and skip elapsed slots. Never wake an idle output to run the clock. Keep one outstanding presentation. No timer can acknowledge a switch, release an image or activate input.

**Why.** Irregular submissions can leave a complete image little time to reach the host window. Delaying the renderer can also slow burst editing. Waiting after the final CPU read keeps rendering and source release independent of the estimate. The wait still occupies the output slot and can increase latency. Use [matched content and independent observation](#089--verify-presentation-by-displayed-content) to judge delivery, input response and recovery. More regular guest intervals alone cannot justify enabling it.

**MVP status.** The [volatile paired experiment](../manual/16-testing.md#measuring-presentation) estimates 60 Hz for background body updates only. Focused edits, trusted cues and layout or recovery work bypass the delay. Any incoming call interrupts it. The [clock](../../user/compositor/frame_schedule.odin) is private to the scene. A driver with actual presentation feedback can replace the estimate without changing terminal or application contracts. The persistent kit and normal paired grid have no pacing timer. Physical presentation remains unverified.

## 093 · Trace host delivery by content

**Rule.** Use short, opt-in diagnostics to locate missing updates after guest submission. Keep immediate presentation on [KVM](#091--qualify-graphical-performance-on-kvm) with GTK as the control. Verify the ordered device commands and match the content of the active image, redraw requests, frontend paints and window observations. Count repeated images and changes in the other window separately. Mark incomplete evidence unknown. Check observation overhead with each probe disabled and with both disabled.

**Why.** One guest acknowledgement may precede several redraw requests. Two different images may reach the frontend before it paints either. A window sampler can also miss short-lived content. Comparing counts or timestamps from unrelated clocks cannot distinguish these cases. Host instrumentation adds work and can change the timing under investigation. Keep it local to the measurement process and outside guest contracts and release dependencies.

**MVP status.** The [host diagnostic](../manual/16-testing.md#tracing-host-delivery) checks Virtio-GPU 2D commands, GTK redraws, Cairo sources and X11 samples on the volatile paired grid. It requires a compatible host build. The [persistent diagnostic](#097--trace-the-installed-workload-on-the-host) uses the same command and paint checks. A GTK frame counter or a successful paint cannot prove physical presentation. The [software check](#089--verify-presentation-by-displayed-content) uses the interactive window.

## 094 · Keep OpenGL on the QEMU host

**Rule.** Evaluate stock QEMU SDL with host OpenGL against GTK with GL disabled. Hold the [KVM profile](#091--qualify-graphical-performance-on-kvm), guest image, [Virtio-GPU 2D device](#087--present-complete-images-through-virtio-gpu-2d) and immediate submission fixed. Keep GL contexts, libraries and instrumentation on the host. The [first accelerated Zosimos compositor](hardware-profiles.md#graphics-api-and-vulkan-baseline) remains Vulkan-first.

**Why.** A host GPU can draw each image quickly while the frontend combines updates before drawing. Compare distinct window content, interval tails, input response, guest acknowledgement, CPU use and idle cost. Reverse run order and disable each observer independently. A host timer, renderer name or swap call alone cannot establish visible delivery. Keeping this choice in QEMU allows the host path to change without altering applications, the OS graphics contract or recovery.

**MVP status.** The [opt-in comparison](../manual/16-testing.md#comparing-host-opengl) uses the volatile paired grid. GTK remains the control. The [kit](#104--ship-one-paired-kit-with-two-host-windows) uses GL off for both GTK and the QEMU D-Bus display.

## 095 · Qualify paired output on a separate persistent candidate

**Rule.** Exercise [paired scanout](#087--present-complete-images-through-virtio-gpu-2d) on the complete persistent MVP before changing the default. Use one build and packaging path with separate guest binaries, archives and workspaces. Bind the display choice to the workspace on the host. Refuse mismatches before replacing the boot image. Older workspaces without a display field keep Bochs. Use immediate KVM/GTK with host GL off as the graphical control. Keep the paired Q35 output at 1920 × 1080 across reboot and device reset.

**Why.** A volatile grid cannot exercise a durable save during display loss or verify a reboot into an installed application. Separate workspaces protect existing disks and make returning to Bochs a launch choice. The temporary extra build and disk also avoid a live device handover with uncertain DMA ownership. The host window can change the preferred size. Reserving two fixed images bounds memory use and keeps the workload reproducible.

**MVP status.** The [shared launcher](../../tools/mvp_vm.py) selects a single device. The candidate retains the same disk format, application rights and [one-reset limit](#087--present-complete-images-through-virtio-gpu-2d). A lost flush reply can leave a visible focus cue without an acknowledged selection. Keep input parked after driver loss and the backing memory quarantined until reboot. The paired profile passed [persistent acceptance and fault checks](../manual/16-testing.md#persistent-paired-display) and [interactive software qualification](#089--verify-presentation-by-displayed-content). [ADR 104](#104--ship-one-paired-kit-with-two-host-windows) made it the single release kit.

## 096 · Measure the persistent candidate with an ordinary application

**Rule.** Generate demand on the [persistent candidate](#095--qualify-paired-output-on-a-separate-persistent-candidate) with a separately installed, output-only program. Use disposable data disks and keep the boot image unchanged. Generate distinct numbered lines on absolute deadlines at the measured target rate. Skip expired slots and report them. Distinguish application writes, display completion, host window samples and independent physical observations. Keep [instrumented replays](#093--trace-host-delivery-by-content) available for diagnosis.

**Why.** An installed application exercises the ordinary output path while the other terminal accepts edits and saves. A special kernel or shell can change scheduling and timing. A producer can also run late or wait for its output. Timing the producer and marking its content helps identify those cases without introducing a graphics API, new permission or release-only measurement code. The cost is less information about internal stages in the main run.

**MVP status.** [Scrollbench](../../examples/scrollbench/main.odin) reports successful writes, skipped slots, late starts and writes crossing the next deadline. The [harness](../manual/16-testing.md#installed-application-workload) checks both terminal images, saved revisions and installed package identity. Optional X11 sampling can recover a timing flag from retained rows. Only the newest number identifies a newly observed update. Use the [software criteria](#089--verify-presentation-by-displayed-content) for the interactive candidate.

## 097 · Trace the installed workload on the host

**Rule.** Reuse the [bounded QEMU and GTK trace](#093--trace-host-delivery-by-content) on the [installed workload](#096--measure-the-persistent-candidate-with-an-ordinary-application). Match numbered writes, images selected for scanout, redraw requests and paint sources. Make X11 sampling optional. Record the availability of the test window and exclude incomplete runs. Compare against the same workload with each observer disabled and with both disabled. Leave the guest, grants and ordinary launchers unchanged.

**Why.** A missing number in a window sample has several possible causes. The terminal may combine updates, GTK may replace a selected image before painting or the observer may miss a paint. Tracing those stages separately can locate a gap without changing guest timing through additional guest instrumentation. Tracing still adds host work. Keep conflicting evidence unknown and preserve [software qualification](#089--verify-presentation-by-displayed-content).

**MVP status.** The [paired workload harness](../../tools/mvp_cadence.py) enables a short trace around the timed stream. The [analyzer](../../tools/host_delivery.py) checks alternating resources and ties the producer's late-start marks to the same content across observations. The [comparison](../manual/16-testing.md#tracing-the-installed-workload) leaves physical timing unverified.

## 098 · Evaluate a separate host presenter

**Rule.** Give stock QEMU the first opportunity to pass [visible qualification](#089--verify-presentation-by-displayed-content) at the measured target rate. When the stock paths fall short, test a separate host presenter with the same [persistent paired guest](#095--qualify-paired-output-on-a-separate-persistent-candidate). Keep the guest, application, device, scheduling and release kits unchanged. Preserve each complete submitted image through its last reader. Bound outstanding presentation to one, except for [the latest-ready trial](#102--bound-latest-ready-presentation-on-the-host). Allow the latest unsent state to replace older work and count the resulting losses. Keep host feedback separate from device acknowledgement and focus authorization.

**Why.** A host redraw can replace an image before paint. Moving presentation to a separate process lets us identify precisely which complete image the window system accepted. Copying at the handoff costs time and memory but avoids extending a guest buffer's lifetime. Prepare the next upload without blocking input on a refresh. A dedicated presenter adds a new dependency and failure mode. Prefer stock QEMU if it passes. Require a measured improvement and the same software and recovery checks before promoting any alternative.

**MVP status.** The [opt-in experiment](../manual/16-testing.md#testing-a-separate-host-presenter) connects to a private QEMU D-Bus display peer. Its [receiver](../../tools/presenter.c) copies each switched image before replying. The [X11 worker](../../tools/present_x11.h) uses separate completion and release events. The diagnostic windows use QMP input. The [interactive candidate](#103--integrate-the-host-window-with-the-guest-keyboard) uses the private console keyboard. Keep immediate KVM/GTK as the control. The [interactive Vulkan window](#103--integrate-the-host-window-with-the-guest-keyboard) supersedes this diagnostic for the kit.

## 099 · Screen host Vulkan before interactive qualification

**Rule.** Keep the [paired guest](#095--qualify-paired-output-on-a-separate-persistent-candidate), application and QEMU 2D display unchanged. Compare a host Vulkan worker on the [private display connection](#098--evaluate-a-separate-host-presenter) with immediate KVM/GTK under the same demand. Allow at most one submitted presentation awaiting feedback in the FIFO control. The [latest-ready experiment](#102--bound-latest-ready-presentation-on-the-host) tests a separate host-only exception. Preserve the latest complete unsent state. Track transfer release, presentation wait and the reported timing stage by serial. Keep host and driver clocks separate.

**Why.** An explicit presentation ID lets us connect a numbered screen update to driver feedback. Neither a completed upload nor a wait establishes what reached the user. A separate worker adds a full image copy, device requirements and another process to recover. Stop before interactive integration if updates are lost or typing latency regresses. Prefer stock QEMU if it independently passes the same checks.

**MVP status.** The [opt-in host test](../manual/16-testing.md#testing-host-vulkan) uses a [FIFO swapchain](../../tools/present_vulkan.h) and benchmark input through QMP. The FIFO experiment stays outside the kit. There is no guest graphics API change. Promotion requires an interactive input path, focus and failure recovery, ordinary kit acceptance and [software qualification](#089--verify-presentation-by-displayed-content). The later interactive path passed the software check.

## 100 · Qualify per-output timing before pacing

**Rule.** Keep [output scheduling](#086--bound-each-output-to-one-pending-presentation) independent of the device and host. A backend may estimate the next refresh in guest monotonic time with an uncertainty and a short lifetime. Check the source, exchange identity, clock agreement and freshness. Discard unusable estimates immediately. Only consider using them with measured preparation costs after testing their accuracy under load. Keep input, cancellation and recovery responsive, with no timing work while idle. A hint cannot acknowledge presentation, release an image or authorize [input](#060--activate-input-after-the-selected-frame).

**Why.** The paired 2D device can finish a flush well before the window shows the result. A host clock can drift relative to the guest, and the host can replace images. A single shared sample avoids a queue and an additional interrupt. Using the existing flush to compare clocks limits new work but leaves uncertainty about time spent on the two sides of the exchange. An inaccurate deadline can add a full refresh to typing.

**MVP status.** The [separate timing build](../manual/16-testing.md#testing-display-timing-feedback) maps two private pages only for the trusted display service. The [host provider](../../tools/present_clock.h) calibrates Vulkan reports and the [guest](../../user/display/timing.odin) computes predictions for replay. The immediate build records [selection plans](#101--select-ready-windows-before-staging) without waiting. The optional keyboard comparison still enters through the virtual keyboard. This experiment leaves the kit, native ABI and application interfaces unchanged.

## 101 · Select ready windows before staging

**Rule.** Give each output one interruptible opportunity to combine ready windows before [staging](#090--keep-output-staging-and-commit-asynchronous). A background paint may wait until an absolute cutoff derived from [fresh timing feedback](#100--qualify-per-output-timing-before-pacing) and recent preparation costs. An arriving focused paint can join it and ends the wait. Submit immediately for controls, drains, idle restart, a missed cutoff or unusable advice. Preserve [one pending presentation](#086--bound-each-output-to-one-pending-presentation), exact base acknowledgement, revocation and input order. The hint confers no authority.

**Why.** After staging, the scene can no longer include an edit in the prepared image. Waiting until the expected display time can also miss the earlier point when the backend takes its next image. Combining changes before submission can save a transfer, but an unnecessary delay can make typing slower. Keep prediction, actual delivery and physical observation separate.

**MVP status.** The [experimental compositor](../../user/compositor/deadline.odin) tests a cutoff before the next estimated selection opportunity. It reserves the recent 95th percentile of preparation time, clock uncertainty and a safety margin. Limit any requested hold to half a period. The [display service](../../user/display/timing.odin) estimates offset and rate from up to 256 bounded exchanges. The [provider](../../tools/present_clock.h) estimates phase from four consecutive reports. These are test parameters. The experiment combined more updates but did not sustain delivery or reliably reduce typing latency. [Compare both builds](../manual/16-testing.md#testing-display-timing-feedback) on the same workload. The kit retains immediate submission.

## 102 · Bound latest-ready presentation on the host

**Rule.** Keep [one pending output in the guest](#086--bound-each-output-to-one-pending-presentation) with immediate scheduling. For an isolated host trial, allow at most two outstanding presentation requests on a FIFO latest-ready swapchain and one replaceable complete unsent image. Give the queue one owner. Separate the wait for each presentation from the transfer fence that releases its source. Reuse a presentation semaphore only after reacquiring the associated image and synchronizing acquisition. Preserve guest input, selection, release and recovery independently of host timing.

**Why.** An edit can arrive while an earlier presentation is pending. A second submission can make newer content eligible for the same refresh. [Latest-ready presentation](https://docs.vulkan.org/refpages/latest/refpages/source/VkPresentModeKHR.html) can also supersede a numbered update. A [completed wait](https://docs.vulkan.org/refpages/latest/refpages/source/vkWaitForPresent2KHR.html) alone cannot establish display. Count missing content before submission, unavailable timing and absent window observations separately.

**MVP status.** The [host experiment](../manual/16-testing.md#testing-bounded-latest-ready-presentation) uses the same installed application, guest image and input as the immediate FIFO and GTK controls. The matched comparison closed optimization. Both latest-ready window trials retained the numbered updates and improved typing against FIFO. Window sampling and driver reports cannot establish physical delivery. The [interactive window](#103--integrate-the-host-window-with-the-guest-keyboard) uses this policy.

## 103 · Integrate the host window with the guest keyboard

**Rule.** Use a separate native-scale Vulkan window with [bounded latest-ready presentation](#102--bound-latest-ready-presentation-on-the-host) on the paired guest. Forward physical key edges through the private QEMU console keyboard only while the window is mapped, focused and armed by a fresh native presentation. On focus loss release forwarded keys. Suppress keys already held on entry until released. Keep layout, repeat, cancellation, F12 recovery and [focus activation](#060--activate-input-after-the-selected-frame) in the guest. Neither host focus nor a host presentation report can select a guest recipient.

**Recovery.** Keep the launcher in charge of QEMU and its private monitor. A lost presenter gets one automatic replacement on the same paused VM. Attach a fresh display peer before resuming. Discard the old connection and its input state. A further failure requires an explicit reconnect or forced stop. A normal window close explains how to shut down in the guest. Preserve guest decisions about running jobs, unsaved work and durable saves.

**Why.** QMP typing bypasses host window focus and release handling. The [QEMU keyboard interface](https://www.qemu.org/docs/master/interop/dbus-display.html#org-qemu-display1-keyboard-interface) accepts independent press and release events. Keeping them on a separate thread allows key releases during a presentation wait. Replacing the failed window retains an in-memory draft and the current disk session. Restarting the VM would discard that work. This costs an additional host process, XKB support and explicit recovery handling.

**MVP status.** The [session controller](../../tools/interactive.py) and [window](../../tools/present_input.h) serve both the source build and the [kit](#104--ship-one-paired-kit-with-two-host-windows). [Interactive checks](../manual/16-testing.md#testing-the-interactive-vulkan-window) use a disposable paired kit. The normal launcher has no injected keyboard or benchmark recording. The immediate paired guest with KVM and the interactive X11 Vulkan presenter passed [software qualification](#089--verify-presentation-by-displayed-content) on the tested host. This result covers the measured build and window path. It leaves physical delivery unverified. The [packaged kit](#104--ship-one-paired-kit-with-two-host-windows) also passed acceptance and interactive recovery checks.

## 104 · Ship one paired kit with two host windows

**Rule.** Default to KVM and the [interactive Vulkan presenter](#103--integrate-the-host-window-with-the-guest-keyboard). Allow explicit GTK compatibility on KVM and use GTK for TCG. Report startup failures and let the user change profiles. A running VM follows the existing reconnect policy. Keep one immediate Virtio-GPU 2D guest, one disk format and one workspace lock across both windows. Preserve old Bochs workspaces separately.

**Why.** The Vulkan path passed [software qualification](#089--verify-presentation-by-displayed-content) on the tested host. It adds X11, driver and runtime library requirements. GTK keeps the same files accessible on hosts without those dependencies. Automatic fallback would hide the loss of the tested performance profile. Switching windows after shutdown avoids a live change of display and keyboard ownership.

**MVP status.** The [kit builder](../../tools/mvp.py) includes the host binary, session controller and [shared launcher](../../tools/mvp_vm.py) alongside fresh images and the [guide](../guides/getting-started.md). The [archive checks](../../tools/test_mvp.py) compare packaged files with the build. The [interactive workflow](../../tools/test_interactive.py) exercises the extracted presenter. The guest ABI and application rights are unchanged.

## 105 · Select windows by lifetime

**Accepted · Scene-owned window identity and display-confirmed activation.** The session scene controller owns window identity independently of a process, surface, buffer, placement and input route. One application can own several windows. A reference names one lifetime within a live scene. Check the caller's grant separately. A closed window or replacement owner gets no prior input rights. Reconstruct after controller loss with fresh grants and deliberate selection.

**Selection.** Keep clear, keyboard selection by identity and hit testing separate. Keyboard navigation may reveal a covered window. Using a point inside its rectangle could select its neighbor. For pointer input use confirmed stacking, clips and transforms. Withhold ambiguous presses during an output change. Keep hover, stacking, keyboard focus, pending activation and gesture ownership independent. Bind a gesture to its original recipient until completion or cancellation. The controller owns trusted frame controls. Shells propose policy subject to [HW-14](hardware-profiles.md#window-focus-and-keyboard-input). Background clients can request attention. Launch activation requires a short-lived, single-use grant from a recent user action.

**Activation.** Revoke old delivery before changing the cue. Keep navigation and cancellation independent of paint. Require [confirmation of the selected frame](#060--activate-input-after-the-selected-frame), current authority and a fresh [input generation](#040--bind-input-generations-to-authorized-targets). A superseded display completion can change pixels but cannot activate its recipient. Withhold delivery on uncertain output and discard intervening input. This can cost the first keystroke during rapid switching. Use retained content for trusted focus changes as the desktop evolves. Use stronger presentation evidence where reliable. A frozen label can outlive its route.

**Implementation.** The [two-window grid](../../user/compositor/selection.odin) issues a scene-local name on first paint binding. A new view of the same window keeps its name. Detach, session loss or takeover retires it. A new scene has its own endpoint namespace. The [desktop](../../user/compositor/desktop.odin) selects by name. The [routing diagnostic](../../user/compositor/routing_probe.odin) also exercises point requests, revoked grants and reuse. The selected view still supplies a tagged frame. Dynamic windows, pointer gestures, independent cue activation from retained content and application activation grants remain future work. The guest display acknowledgement does not establish physical visibility.
