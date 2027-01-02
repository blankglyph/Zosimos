# 18 · Roadmap and limits

This chapter describes the [v0.1.0](https://github.com/blankglyph/Zosimos/releases/tag/v0.1.0) release, the behavior demonstrated in QEMU and the limits of the prototype. The [v0.2.0 goal](#187-v020-windowing-desktop) requires resource-limited launches of terminals and installed applications, everyday editing and storage, runtime memory growth and return, multicore execution and multiple displays.

### Which desktop are you using?

| Environment | What you can use |
|---|---|
| Published v0.1.0 | Two fixed-size terminals, keyboard control, the built-in `edit` command and installed output-only commands. |
| Current `make run-mvp` or a kit built from source | [Two floating terminals](../guides/desktop.md) with scrollback, overlap, move, resize, minimize, maximize and restore. Use the keyboard or the absolute pointer in Vulkan and Zosimos GTK. QEMU’s own GTK window is keyboard only. |
| v0.2.0 goal | Open terminals and independent Notepads as resources allow. The [desktop, storage, memory, kernel and platform exercises](#187-v020-windowing-desktop) are required and open. |

The banner and native ABI version alone cannot distinguish these builds. Keep each [workspace with its own launcher](../guides/getting-started.md).

## 18.1 The v0.1.0 release

[ADR 031](../design/decisions.md#031--freeze-the-v010-mvp) defines a single-user, keyboard-driven graphical terminal system in an x86-64 QEMU VM. The released Q35 guest uses one active CPU, software rendering and a virtual keyboard with COM1 disconnected. Host tools build the boot image and the example application.

The [persistent grid](../../tools/test_grid.py#L1639) supports two terminals and durable document editing. [Application tests](../../tools/test_application.py) cover installation, execution after a host-driven restart and removal. The main graphical shells support [guest shutdown and reboot](../design/decisions.md#078--require-a-live-storage-barrier-before-guest-power-changes).

The [paired Virtio-GPU display](11-graphics-and-display.md#paired-scanout) stages a complete image before switching. The [60 Hz software check](../design/decisions.md#089--verify-presentation-by-displayed-content) passed on the tested KVM host with the interactive X11 Vulkan window. At 1920 × 1080 and 59,973 mHz demand, the [ten-minute workload](16-testing.md#testing-the-interactive-vulkan-window) accounted for all 35,984 numbered updates, 1,800 edits and 150 saved revisions.

The 95th and 99th percentiles from synthetic key input to a matching window sample were 9.870 and 14.198 ms. There were 26 gaps above 25 ms between sampled updates, with a maximum of 33.526 ms. These results leave physical delivery, tearing, physical keyboard latency and the separate 8 ms guest-work target unverified. GTK and TCG carry no performance guarantee.

## 18.2 System behavior

### M1 · Graphical terminal

The Q35 image boots straight to the grid terminal without COM1, runs the supervised shell and the file commands, edits the line through the separate line grant, and keeps the session, the unfinished command and its caret through view replacement. A shell failure restores a prompt. See [normal grid boot](../../tools/test_grid.py#L399).

### M2 · Keyboard input

The [normal Q35 grid](../../tools/test_grid.py#L399) uses a dedicated input service with scoped reads, independent status, named shortcuts, repeat and overflow handling. Init watches the input service control for exit. The [ABI 22 wait operations](../../kernel/events_test.odin) implement absolute deadlines and simultaneous readiness, closure and expiry. Q35 schedules one-shot wakeups and preserves CPU allowances across blocking.

The [foreground checks](../../tools/test_grid.py) exercise editor, nested workspace and shell changes. [Status and readiness checks](../../tools/test_grid.py#L565) cover pending Enter, lost grants, fresh authorization and competing reads. The [repeat measurements](../../tools/test_grid.py#L523) compare ordinary key holds with supplied device repeats. The [contention test](../../tools/test_contention.py) covers dispatch, CPU accounting and keyboard traffic. The [two-window diagnostic](../../tools/test_grid.py#L3031) verifies independent input grants and single delivery with the virtual keyboard. It uses line editors. The normal image runs two full shell sessions.

Typing `echo hello` in the [normal QEMU window](../../tools/test_grid.py#L399) produces exactly one `hello` and a new prompt with serial disconnected.

### M3 · Window management

On the [fixed Q35 grid](../../tools/test_grid.py#L602), Ctrl+Enter displays both 44 × 8 terminals and Ctrl+] switches focus. On the current paired desktop that grid size is the starting point. The session [checks a resize](../../user/compositor/session_size.odin) before accepting the new dimensions. Each shell and [each view](../../tools/test_grid.py#L1327) has its own restart budget. The [desktop can restart](../../tools/test_grid.py#L738) and rebuild both views from the surviving session records.

[Both terminals survive service faults](../../tools/test_grid.py#L1553) with their running applications and wrapped commands intact. Ctrl+] restores delivery after recovery. [Ctrl+W releases a view](../../tools/test_grid.py#L2870) and Ctrl+Enter reopens it without restarting the program. [Version 6 snapshots](../../shared/terminal/revision_test.odin) keep content revisions across reads and window changes. [Selective redraw](../../user/compositor/damage_test.odin) updates changed cells and focus indicators through composition and display.

### M4 · Shell and process control

The shell supports quoted arguments, command exit and fault reports, [scoped command output](../../tools/test_grid.py#L1289), [graphical editing and recall](../../tools/test_grid.py#L927) and command-specific help. [Tab completes commands, help topics and paths](../../tools/test_grid.py#L842) in the graphical shell.

[Clear the current grid](../../tools/test_grid.py#L990) with `clear`. [Failure messages](../../tools/test_grid.py#L973) explain how to correct commands and recover from failed launches.

Each graphical terminal enforces [one foreground job](../../tools/test_grid.py#L1217) with a separate context for the shell, each `workspace` and `edit`. Returning to a suspended shell gives it fresh grants.

[Ctrl+C, ps and stop](../../tools/test_grid.py#L1143) interrupt [preparation](../../tools/test_grid.py#L1024), CPU-bound and blocked commands. The shell collects a distinct termination result and restores fresh input rights.

### M5 · Storage and editing

[In-place editing](../../tools/test_grid.py#L1753) supports printable ASCII with LF and CRLF within 4 KiB and 256 characters per line. Users can change existing lines, resolve conflicts by reloading, free space and retry, or discard their edits.

A [first save](../../tools/test_grid.py#L2464) publishes the name and complete contents together. A cold restart reopened two edited project documents. A [private draft](../design/decisions.md#079--keep-a-private-recovery-copy-in-each-terminal) survives editor loss in a running terminal. It cannot survive a reset. [Interrupted saves](../../tools/test_grid.py#L2638) recovered complete revisions.

### M6 · Local applications

The [local application guide](../guides/local-applications.md) shows how to build and transfer a package independently of the boot image. The guest validates the manifest and executable without running the program. It seals a private copy, then registers the build for the current user.

The [application tests](../../tools/test_application.py) cover cold restarts, updates and provider recovery. Running commands keep their original builds. Removing a registration preserves user documents. [Browsing `@applications` and keeping two versions](#application-versions-exercise) are v0.2.0 requirements.

### M7 · Lifecycle and reliability

An installed command can fault without losing a draft in another window. The [lifecycle scenarios](../../tools/test_lifecycle.py) cover shell and service replacement with ordinary task slots, handles or frames exhausted. They verify that unrelated work can finish, waits remain collectible and the user sees a failure when a retry budget runs out. A [stopped grid shell](../design/decisions.md#081--allow-one-user-requested-shell-retry-in-the-original-terminal) can be retried manually in the same session. After shared desktop service exhaustion, [press and release F12](../design/decisions.md#082--retry-a-stopped-desktop-through-the-boot-devices) at the warning. If the [recovery screen](12-terminal-and-input.md#full-screen-recovery-messages) asks for F11, release the keys and press F11 once to confirm the rebuild. Display driver restart is limited to the serial framebuffer diagnostic.

The [grid tests](../../tools/test_grid.py) exercise guest reboot, reopening a saved document, loss of temporary data and guest power-off in one QEMU process. They also cover refusal with an active editor, a retained draft, a failed flush and an unresponsive provider. After [confirmed retirement of the temporary provider](../design/decisions.md#080--allow-guest-power-after-confirmed-temporary-provider-retirement), guest power remains available if every other check passes. On a full volume, a failed save preserves both the previous revision and the editable draft. The user can free space in the other window and retry.

### M8 · Release preparation

Follow [Getting started](../guides/getting-started.md) to boot the kit or run `make run-mvp` from source. Each [acceptance run](#185-acceptance-test) keeps one [execution profile](../guides/getting-started.md#choose-an-execution-profile) throughout. The software performance result applies to the tested KVM and Vulkan configuration. TCG supports functional regression on the same image. Its results depend on the VM settings and the [trusted device assumptions](15-security-model.md).

## 18.3 Known issues

| Issue | Effect |
|---|---|
| Unresponsive devices | [Boot queries](../../user/init/probe.odin) have deadlines. Serial fallback requires a usable UART. The VM without COM1 needs working graphical devices for interaction. |
| Recovery limits | Each failed view has its own retry panel. Shared desktop recovery requires both boot drivers. [Session loss](../design/decisions.md#083--contain-session-loss-to-one-terminal) allows starting fresh in the failed slot. A persistent startup fault can still prevent access. Reset can lose unsaved drafts. |
| Shaped and flowing text still uses full frames | Reflow or shaping can change ink outside one cell. The fixed bitmap grid uses [selective redraw](../../user/compositor/damage_test.odin). |
| Window limit | The [paired desktop](11-graphics-and-display.md#116-memory-budget) has two terminal slots and, when resources allow, one installed [window application](../guides/local-applications.md#open-field-beside-two-terminals). A smaller profile can retain only the terminals or use the fixed grid. Output commands cannot create windows. |
| Closing immediately after a cancelled resize | After Escape, wait for the restored frame before closing the view. If you close it immediately, reopening can show the last accepted width. The terminal keeps its draft. |
| Layout recovery | [Scene recovery](../design/decisions.md#129--checkpoint-the-layout-that-reached-the-display) uses the latest confirmed arrangement available to the supervisor. A failure before the latest update reaches it can lose a recent change of position. |
| Display loss | If paired setup fails, check the [launcher report](../guides/getting-started.md#if-the-desktop-never-appears) even if the guest window stays blank. During [presentation](11-graphics-and-display.md#paired-scanout) the driver can reset the device once per boot. After another failure the last frame can still show a teal title bar and text cursor while input is parked. A current paired launcher [warns outside the guest](../design/decisions.md#165--warn-outside-a-failed-guest-display) when it learns the display has stopped. [F12 recovery](../guides/getting-started.md#recovery) needs a working display driver. |

## 18.4 Fixed limits

| Area | Limit |
|---|---|
| CPUs | 1 (others ignored) |
| RAM | The paired guest starts with 2 GiB. Conventional RAM above 1 MiB can include high frames. Early metadata and trusted DMA need low pages. |
| Tasks | 32 including init |
| Handle slots | 32 per task (slot 0 unused, slot 1 self) |
| Program image | 2,019,328 bytes, eight load segments |
| Stack | 64 KiB with a guard page |
| Boot bundle, kernel file | 4 MiB each |
| IPC payload | 512 bytes. Eight offered endpoints per call. |
| Readiness | 32 asserted methods per service |
| WAIT_ANY | 32 list entries, 31 usable slots. Relative millisecond waits or absolute monotonic nanoseconds. |
| Launch | Selector 1–255 bytes, up to 255 arguments of 0–255 bytes, everything (including labels) within 512 bytes |
| Grant labels | 1–31 bytes, eight per launch |
| Diagnostic label | 32 bytes |
| Console and terminal I/O | 256 bytes per READ or WRITE, 512-byte queues |
| Shell line | 256 printable ASCII bytes, 128 words |
| Shell restarts | 3 automatic replacements per shell per boot, plus [manual retry on the grid](09-init-and-supervision.md#99-shell-supervision) |
| Terminal | Starts at 44 columns × 8 rows. Each row holds up to 480 bytes. On the paired desktop, [64 rows](../../shared/terminal/display.odin) are shared between the live grid and volatile [scrollback](../../shared/terminal/history.odin), leaving up to 56 history rows at the starting size. |
| Floating terminal frame | [652 × 316 to 1,152 × 768 pixels](../../shared/protocol/floating.odin), subject to a separate area limit of 786,432 pixels and room for the retained text and editable line. |
| Storage | 456 bytes per request, 24 sessions per provider, 256 entries and 16,384 blocks per v1 volume, one contiguous extent per document, one outstanding device request per volume, 3 provider restarts |
| Devices | [Profiled QEMU devices](10-devices-and-drivers.md#102-device-grants). On paired Q35 the numbers identify roles. Fixed-slot diagnostics use bus 0 slots 4 (Bochs), 5–7 (storage), 8 (GPU), 9 (keyboard) and 11 (pointer diagnostic). See the [paired addresses and spare roles](appendix-a-reference-tables.md#pci-functions). |
| Display | Two 8 MiB device backings on the paired grid. Up to 64 MiB for Bochs. 165 RGB pixels per packed PRESENT tile. |

## 18.5 Acceptance test

Run `make test-mvp` for the persistent Virtio-GPU guest or [`make test-mvp-paired`](16-testing.md#persistent-paired-display) to include fault tests. Each runs two fresh passes through the [automated scenario](../../tools/test_mvp.py). Each pass covers all 16 steps in a single run with COM1 disconnected. Use the QEMU keyboard and visible output, the same boot image and data volume throughout, a separately compiled example program and a command that can be made unresponsive.

1. Boot Zosimos in QEMU.
2. Reach the graphical `zosimos>` prompt automatically.
3. Type `echo hello`. Verify `hello` and a fresh prompt.
4. Create a project directory on persistent storage.
5. Create a text document there and edit an existing line.
6. Save it, wait for durable confirmation and retain the expected contents.
7. Open a second terminal while the first remains visible.
8. Switch focus between them with the keyboard. Verify only the focused shell receives each command.
9. Install the separately compiled native application from its local package.
10. Run the installed command and check its output.
11. Start a misbehaving program and terminate it with authorized controls.
12. Verify both terminals respond and a new command completes.
13. Reboot from inside Zosimos and wait for the graphical prompt.
14. Reopen the saved document and compare the exact contents with step 6.
15. Run the installed command again without reinstalling and verify the same result.
16. Shut down from the guest and verify clean power-off.

**Release checks.** Repeat the full scenario reliably, pass the supporting checks for removal, failure recovery and isolation, and run `make -B test`, `make test-q35`, `make test-storage`, `make test-display`, `make test-terminal-session` and `make test-grid` in sequence. Record the VM configuration and results for each run. Separate diagnostic passes cannot close this test.

## 18.6 Outside the release scope

| Area | Features outside v0.1.0 |
|---|---|
| Terminal and desktop | Incremental snapshots, full text shaping, fonts and fallback, advanced Unicode layout, application-defined resizing, persistent scrollback, concurrent views of one session, desktop shells, screen capture, remote access |
| Graphics and hardware | Shared surfaces, accelerated composition, [general-purpose GPU compute and media acceleration](../design/hardware-profiles.md#hardware-acceleration), multiple monitors, physical hardware, production DMA and interrupt isolation |
| Drivers and networking | USB and physical keyboards, hot-plug, general driver recovery, networking, Wi-Fi, Bluetooth, audio |
| Storage | Filesystem v2: metadata pages, B+ trees, migration |
| Init and recovery | Move remaining subsystem policy out of init, broader supervision, hang detection |
| System updates | [Voluntary network updates](../design/decisions.md#122--keep-system-updates-voluntary) and offline rollback |
| Applications | [Repository search and installation](../design/decisions.md#application-sources), automatic updates, retention beyond [one previous build](../guides/local-applications.md#restore-a-previous-build), [side-by-side installations in v0.2.0](#application-versions-exercise), relocation, managed profiles, multiple users and authentication |
| Kernel and power | SMP, growing private memory after launch, demand paging, swap, ARM and mobile ports, suspend and power management |
| Userland | Background jobs, multiprocess job control, on-device application development, rebuilding the OS locally, third-party ports, optional isolated Linux, POSIX or Windows compatibility |

## 18.7 v0.2.0 windowing desktop

**Planned.** Launch multiple instances of one Notepad installation in independent movable, resizable windows on the software-rendered Q35 desktop. Create a plain-text file or open one from guest storage, edit it with the keyboard and mouse, then save it in place or under a new name. The [bundled terminal editor](13-shell-and-commands.md#138-the-editor) remains available.

[The release target](../design/decisions.md#166--bound-v020-to-one-desktop-and-an-installed-editor) is one workspace across the [paired Q35 configurations](../design/hardware-profiles.md#paired-desktop-configurations). Require both single-CPU and multicore operation, with one and multiple guest displays. Use a read-only boot image and a separate writable data image. Keep the [paired host choices](../design/decisions.md#104--ship-one-paired-kit-with-two-host-windows) and keyboard recovery.

The [desktop controls](../guides/desktop.md) and the experimental [Field client](../../examples/field/main.odin) cover parts of the release journey. Window access and access to a selected document require [separate permissions](../design/decisions.md#169--keep-one-exact-native-abi-and-version-application-interfaces-separately).

| Milestone | Release goal | Current scope |
|---|---|---|
| M9 · Mouse and cursor | Follow one software cursor. Hover, focus, double-click, scroll and drag a selection across an edge. Cancel a gesture or regain focus without a stuck key or click. | [Pointer controls](../../tools/test_input_controls.py) cover terminal focus and cancellation. Wheel scrolling and dragging the scroll bar work. Application text selection remains open. |
| M10 · Window management | Overlap, move and resize floating windows with the mouse or keyboard. Minimize, maximize, restore, close and switch with Alt+Tab. Retrieve every window even when the task strip overflows. Move windows across displays. A refused resize leaves usable content. | The [floating pair](../../tools/test_floating.py), [keyboard controls](../../tools/test_window_controls.py), [switching and retrieval](../../tools/test_tasks.py) and [Field beside both terminals](../../tools/test_window_scene.py) exercise these paths. |
| M11 · Graphical applications | Build and install Notepad separately. Start more terminals and graphical instances while resources permit. Use common interfaces to draw, receive scoped input, resize, close and access selected files. Each instance has one main window and one current document. | Field exercises [selected document access](../../tools/test_window_document.py). Its [save](../../examples/field/selected.odin) waits for storage. [Notepad](../guides/local-applications.md#try-notepad) opens, edits and saves small text files asynchronously. Repeat the [installed exercise](../../tools/test_notepad_release.py) on the release build. |
| M12 · Toolkit and desktop | Use the launcher, menus, file picker, shortcuts and keyboard-accessible dialogs. See focus and unsaved changes. Scroll, select, cut, copy, paste and undo multiline edits. Support deliberate text paste between applications. | The [native controls](#native-controls-for-notepad) are planned. Field paints its own content. |

### Desktop capacity exercise

**Required and open.** Use [resource-based admission](../design/decisions.md#191--admit-terminals-and-applications-by-available-resources) on one installed kit. Counts below expose old limits. They do not set new maximums.

1. Install Notepad once. Open at least five live terminals, several independent Notepads and a different installed graphical program together. Repeat in reverse order. Run different commands, leave distinct drafts and start a save. Use New Window on the running app. Verify a new editable document, confirmed focus and the untouched original. Exercise Focus and New Document separately.
2. Exceed the visible task strip. Distinguish instances, including identical file names, and reach every window by keyboard and pointer. Switch, minimize, restore, resize and close a middle window. Block a client, cancel another close and reattach a detached terminal with its original job. Check each terminal's foreground command guarantee. Delayed input, file grants and replies must never reach a replacement.
3. Vary one real resource at a time with headroom elsewhere. Hold other work constant and launch terminals until a refusal. Record the limiting owner, available share, committed and temporary costs, protected reserves and live instances. Increase the binding resource without recompiling and demonstrate more working terminals. Repeat the comparison for Notepads, then mix the two. Account for any earlier failure. A larger constant or an unexplained full table fails this check.
4. At pressure, verify an actionable refusal and no partial launch. Save an existing draft, keep another task progressing and recover the desktop. Detach and restore a session, then end it deliberately. Close an editor while an old frame is still in use. Verify release after last use, retry without restarting, and repeat cancellation, crash and reuse without losing capacity.
5. Open the same revision twice. A conflicting save must preserve the winning file and the other draft. Resolve shutdown across all instances, including a pending save and a cancelled shutdown. Reboot, reopen the files, compare exact saved contents and launch from the same installation again.

### Everyday limits exercise

Use the same kit with competing jobs and unsaved work. Cross each prototype threshold with adequate resources, then exercise a real limit. These thresholds are regression cases. Use available capacity as demand grows. Where history needs a retention policy, distinguish its adjustable default from exhaustion. Verify that granting more room permits more useful work without rebuilding. Record what the user saw, which owner enforced it, how other work progressed and what survived retry and restart.

| Area | Required result |
|---|---|
| Tasks, handles and memory | Sustain more than 32 tasks including services, more than 32 usable handles in an ordinary task and more than 48 private growth reservations. Demonstrate useful growth past the current 64 MiB charge with sufficient backing and grant. Check cancellation, zeroed reuse, private accounting, reserved recovery and refusal at a smaller grant. Retain the [runtime checks](#runtime-memory-exercise). |
| Launch and storage records | Keep multiple launches of a build alive during update, pruning and rollback. Exceed 24 live sessions on one storage provider. Close clients in different orders and verify exact build retention, independent access and eventual reclamation. |
| Terminals and shell | Scroll back through more than 64 rows independently of viewport size. Recall beyond 32 commands and execute a command longer than 256 bytes intact. Keep history within a declared budget. Resize, detach and return without mixing input or losing the current line. |
| Text and undo | Open, edit and save UTF-8 text with non-ASCII characters in both editors. Exceed the 256-byte Notepad preview, the 4 KiB terminal editor buffer and 256-character lines. Read a consistent revision beyond its preview. Undo and redo more than 64 changes in Notepad with room in its history budget. Check long selections, memory refusal and unsupported input without truncation or silent replacement. |
| Text transfer | Copy terminal output to Notepad and text between instances by deliberate user action. Exercise keyboard and pointer paths. Refuse unintended reads, stale focus and a cancelled transfer. Preserve both drafts and keep private editing available. |
| File selection | Open and Save As in authorized nested folders and locations beyond `@projects`. Grant only the selected object or creation target to the requesting instance. Cancel, change the target during selection and check a conflicting writer. |
| Window size | Resize and maximize beyond 960 × 576 content pixels where the work area and budget permit. Check clipping, hit testing and confirmed input. On refusal keep the last usable image, controls and mapping. |
| Folder copy | Copy a tree with a file deeper than six levels using bounded work per step. Verify every entry and byte. Interrupt and exhaust space separately. Identify the cause and any incomplete destination. Retry or clean up safely without overwriting unrelated entries. |
| Volume capacity and layout | Use more than 256 entries and more than 64 MiB of storage on a suitable data image. Save a file when usable free space is sufficient but no single contiguous run fits. Distinguish metadata, space and session limits. Verify contents and allocation after interruption and reboot. Preserve existing v1 data and provide a tested recovery or transfer path before changing formats. Refuse unsupported writes. |

### Multicore and multiple displays

Use the [paired configurations](../design/hardware-profiles.md#paired-desktop-configurations). Retain one-CPU contention and one-display recovery. Repeat the mixed desktop workload with simultaneous user tasks on separate guest cores and distinct content on two guest displays together. Record overlapping execution, migration, timer and idle wakeups, preserved register state, consistent charges and safe reuse after mapping withdrawal. Cancel work on one core while another edits and saves.

Move a window between different work areas, maximize it, switch across displays and confirm which client receives keys and clicks. Disconnect the focused output mid-gesture during a save. Cancel stale input, recover all windows on the surviving display, restore the output and check fresh focus. Verify unrelated progress, protected return, saved contents after reboot and the existing kernel stop and display recovery behavior. Preserve the data image across compatible configuration changes.

### Paired kernel checks

Repeat both checks on the v0.2.0 release kit. Use the normal paired launcher with an unsaved edit and a second active terminal. Keep controlled fault tests separate from ordinary desktop results.

- **Fatal kernel stop.** In the [paired test](../../tools/test_kernel_stop.py) after the first prompt, check that the launcher reports a handled fatal stop even with COM1 disconnected. The last image is stale. Do not assume that an outstanding save succeeded or retry it automatically. Verify the last acknowledged work after a deliberate restart. Compare a [display failure](../design/decisions.md#165--warn-outside-a-failed-guest-display) with the guest still running.
- **Spurious interrupts.** Keep primary PIC vector 39 and local APIC vector 255 distinct from device delivery and faults. [Exercise both returns](../../tools/test_spurious.py) during active work, verify boot timeout and idle retry under controlled delivery, preserve the next deadline and input, then save and reopen after restart. Keep IRQ7 and the IRQ2 cascade masked. General routing, including the secondary PIC, and hardware error policy remain later work.

**Later recovery work.** Detection of an unexpected reset cannot prevent it. Review control of the full reboot lifecycle separately, including a recognized disk and a one-boot disk. If the handler cannot run, even a fatal stop may go unreported. Independent hardware reporting, hang detection, crash reports, dumps, traces with symbols and restoration of application state require their own recovery and privacy policies. See [hardware errors](../design/topics/b-hardware/41-hardware-errors-and-device-health.md).

### Runtime memory exercise

**Required for v0.2.0 and still open.** Run this exercise and the [Notepad exercise](#release-exercise) on the same paired kit. Keep swap off. The [launch allocation](04-memory.md#growth-and-memory-pressure) stays fixed. The [installed private operations test](../../tools/test_memory_growth.py) exercises growth and interior return directly. The [installed Odin heap test](../../tools/test_memory_heap.py) covers the ordinary allocator path separately and checks every stored line offset in the live index. The [recovery check](../../tools/test_memory_recovery.py) repeats refusal and retry with no spare backing and stops a sparse worker beside an unsaved draft. Repeat all three with the release build and retain the editor checks below. The following checks require a program to acquire and return additional backing after it starts.

1. Install an ordinary Odin command. In another terminal, edit a document and leave it unsaved. Use the application allocator to build a small line index and then grow it to 600,000 eight-byte offsets (4,800,000 bytes). Generate the input inside the command. Compare every offset with an independent reference and demonstrate live backing beyond 4 MiB.
2. Exhaust the permitted allocation. A failed resize must explain the limit and preserve the original table. Interrupt a partially prepared increase separately and check that its provisional resources return. Release part of the table while the process continues. Verify returned capacity at the OS, retry and check the result.
3. Control placement inside one private growth reservation. Fill both ends and the middle with distinct data. At zero spare allocation capacity return one eligible interior page. Also return a span that leaves one page table partly occupied and empties another. Verify inaccessible holes in a disposable client, retained addresses, intact neighbors, actual returned backing and correct table charges. Check that returning a mix of backed pages and holes skips the holes. Repeat the return without a second refund.
4. Refuse a fresh commitment spanning live pages and holes without changing either. Separately force insufficient capacity for a valid recommit. Restore capacity and retry at the same addresses. Verify zeroes and writable pages, reject an obsolete return and regenerate the original contents. Decommit the entire range and demonstrate reuse of the same reservation before explicitly releasing it.
5. Separately use the ordinary installed allocator to make three large allocations. Fill all three. Free the second and verify that eligible pages return to the OS while the other two keep their addresses and contents. Exercise the allocator’s documented trim or pressure path if needed. Allocation order alone cannot prove that a hole was created in one reservation.
6. Exercise an ordinary launch and a fitting ticketed command with protected launch credit. Verify each charge returns to its own budget. Repeat under cancellation, application failure and normal exit, including a crash and an exit with a hole still open. Check frame and page-table balances, reserved capacity and cleared pages on reassignment. Confirm that another application cannot read the first application's private data. While under pressure, recover a supervised service and keep both terminals usable.
7. Verify that the neighboring edit stays visible and editable. Save it, reboot, compare the saved document and an unrelated file byte for byte, and rerun the installed command.

Verify [allocator selection](../design/decisions.md#choosing-an-application-allocator) in an installed program. Build a control that omits the supplied heap and check the binary. Compare the nil context, a custom allocator and explicit SDK selection. Verify no growth reservation or backing before first demand. Switch scope with a live array and a slice. Check correct release, a detectable owner mismatch, failure on a first request and no fallback to a second allocator. Keep the original failure diagnostic available across cleanup.

Force a short append and a failed map insert. Detect incomplete output even when a fixed buffer fills without a heap event. Also complete and verify a smaller retry after a failed speculative request. For an incomplete edit or save, retain the draft, undo state, submitted revision and prior saved file. Verify a deliberate retry and the cold contents. A diagnostic alone cannot prove completeness.

Test the [supplied heap](../design/decisions.md#organizing-the-supplied-heap) with competing direct reservations. Force a fragmented first reservation, expansion into a second, reuse and final release. Keep old addresses intact. Distinguish lost headroom, exhausted records and a backing limit. Check zero spare storage on return, bounded reclamation followed by one useful retry, and refusal when no pages are idle. Compare dense and sparse cleanup beside an active editor.

Exercise [both resize policies](../design/decisions.md#growing-and-shrinking-private-allocations). Compare requesting capacity explicitly and appending naturally. Record the sizes the allocator actually receives. Force in-place growth, a movable replacement and a stable refusal at the end of a span. Check a failed replacement under pressure, the original address and contents, peak overlap and eventual release. Shrink capacity at zero spare memory and check cleared regrowth. A change in length alone cannot establish return to the OS.

Also check [kernel-selected placement](../design/decisions.md#placement-of-private-reservations) through the installed program. Verify independent aligned ranges in the new high window, stable addresses through full decommit, and distinct refusals for unsupported options, a missing gap, a limit, exhausted records and insufficient backing. Account for directory pages on first use, rollback and final release. Keep the address check in the platform test so the package works at other bases.

Check [request freshness](../design/decisions.md#freshness-within-a-private-reservation) across recommit, queued allocator reuse and cancellation. Keep the revision captured before delay. A stale request cannot touch the new contents. Verify that stopped work retires before a slot returns to use.

Check [commitment tracking](../design/decisions.md#tracking-committed-private-pages) with an interrupted first insertion into a new leaf and directory. Verify that the program cannot use unfinished pages and that all provisional charges return. With two reservations in one table, return the final page of one and check the other. Return the last live entry and reconcile both table levels. Include scattered single-page returns and measure input progress during cleanup.

The 4 MiB threshold exceeds the current extra launch allowance. It specifies a test workload. Also verify the larger grants in the [everyday limits exercise](#everyday-limits-exercise). Keep [the rest of the memory policy](../design/decisions.md#175--back-committed-memory-and-reclaim-idle-caches-by-agreement), including cache discard and protected residency, for later qualification.

### Application versions exercise

**Required for v0.2.0 and still open.** Use the ordinary offline desktop and one personal home volume. Today [`apps`](../guides/local-applications.md#install-and-check-a-build) lists one installation per product. [Restore](../guides/local-applications.md#restore-a-previous-build) changes which build starts next within that installation.

1. Install two distinguishable builds of the same editor from different folders. Keep the same application UUID and command. Choose to install the second alongside the first. Delete the installers. Find both through [`@applications`](../design/decisions.md#local-installations-in-v020) by keyboard and pointer. Compare the terminal, app manager and launcher.
2. Choose the newer installation as the default and explicitly open the older one. Run both together. Edit different documents, keep one draft unsaved and run an independent terminal command. Confirm which build each window uses.
3. Update and restore only the newer installation. Interrupt a change and recover offline. Verify the running instances keep their exact builds and access. Save the draft, prune unused builds and restart. Check both choices, the default, the exact builds and saved bytes.
4. Remove the older installation while the newer one is in use. Verify the survivor and its rollback history. Check that the default still works when the other installation is removed. Reject an obsolete selection even if the command is still present. Repeat with a terminal tool whose two builds print different results. An ambiguous request must explain the choices without running an arbitrary build.

### Native controls for Notepad

[ADR 180](../design/decisions.md#180--use-an-immediate-mode-api-with-selectively-retained-state) selects an event-driven, immediate-mode API. Each time the interface needs an update, the application describes its controls from the current document. The library keeps enough state to preserve focus and the editor's place. For example, changing the width of a menu must leave the same text selected.

[Field with ordered input](08-native-runtime-and-apps.md#ordered-window-input) exercises the application boundary. The [first installed Notepad](../../tools/test_notepad.py) supports one Save action through a button, menu and shortcut. It can keep editing during a pending save. Its [optional library](../../shared/controls/frame.odin) uses stable keys and the confirmed layout. [Control checks](../../tools/test_notepad_controls.py) resize and reorder the toolbar while preserving focus and selection, reject a click on Save queued before Discard appeared in the same place, and check saved contents after reboot. The [local clipboard and editing history](../../examples/notepad/history.odin) support multiline replacement and keyboard undo and redo. The [on-demand picker](../../tools/test_picker.py) supports Open and creation under a new name in `@projects`. The [document workflow](../../tools/test_notepad_lifecycle.py) exercises New, replacement after review, automatic continuation after a confirmed save and failure recovery. Run these with all release exercises on the same candidate.

For v0.2.0, build the controls needed for these release exercises.

- **Commands and feedback.** Share actions between buttons, menus and keyboard shortcuts. Show focus, unavailable actions, unsaved changes, save progress and errors. Keep every operation reachable at the smallest supported size.
- **Text editing.** Use the same line layout for drawing, caret placement, selection and scrolling. Keep the editor usable by keyboard and pointer. Preserve the draft when input or a replacement file exceeds supported limits.
- **Dialogs.** Let the trusted picker authorize Open and Save As. [Choose the next document first](../design/decisions.md#181--select-a-replacement-before-resolving-unsaved-work). If the current draft has changes, offer Save, Discard and Cancel inside the editor with Cancel focused. Keep the original draft and its valid access until the replacement succeeds. Return focus on cancellation.
- **Filenames.** [Enter a known name or browse on demand](../design/decisions.md#184--combine-exact-filename-entry-with-optional-browsing). Make similar names distinguishable. Support all 255 bytes of a name and let users inspect it in full. Keep focus and allow correction on overflow. Never approve a truncated prefix or a replacement file.
- **Document access.** Request Open or Save As through the [independent system picker](../design/decisions.md#185--run-the-system-picker-independently-of-the-file-manager). Keep the editor responsive while waiting. Cancel unfinished choices on picker loss and retain valid access to the current document. The standalone file manager comes later.

Layout and painting can repeat while one save is pending. Retrying a frame must never repeat the save. The compositor keeps the title buttons and taskbar. Other clients can continue to use the [native window API](../../shared/native/window.odin) directly.

### Release exercise

Run the following five steps with the [installed editor and two terminals](../../tools/test_notepad_release.py). This is the minimum editing workload. Also run the [capacity](#desktop-capacity-exercise), [everyday limits](#everyday-limits-exercise), [platform](#multicore-and-multiple-displays), [memory](#runtime-memory-exercise) and [kernel](#paired-kernel-checks) checks.

1. Open two terminals and the installed Notepad. Create a multiline note, save it as `note.txt`, close it and open it again.
2. Overlap the windows, drag one across another and resize it from an edge and a corner. Check that the content follows the new size. Switch by mouse and keyboard and verify that only the focused window receives typing.
3. Edit the note and save in place. Make another change and use **Save As** to create `copy.txt`. Check that the original still contains the first edit.
4. Make an unsaved edit. Cancel a close request and verify the draft remains. Try opening an unsupported file and choose **Discard**. Verify that the failed Open leaves the current draft editable and able to save to its original file. If a save fails, explain why and keep the draft available for retry or **Save As**.
5. Stall and crash another application while the note is unsaved. Finish editing in Notepad and save. Reboot Zosimos, relaunch Notepad without reinstalling it and verify the exact contents of both files.

**Allocation during editing.** The [installed editor test](../../tools/test_notepad_history.py) checks the first expansions of undo storage on the application heap. Notepad grows the history in steps of 4, 8, 16, 32 and 64 slots. The current application accepts up to 256 bytes of printable ASCII and line feeds. For larger UTF-8 documents, check each part of a read against the selected content identity, define line-ending behavior, bound layout by the viewport and budget undo by bytes. Compare snapshots with change records and shared chunks. Keep the following checks for release. With a save delayed, make another edit and request a larger working buffer through an ordinary editor action. Force the increase to fail. Check the explanation, draft, selection, undo and keyboard control. Only the submitted revision may become saved. Free capacity, retry the edit, save and verify the exact file after restart. Repeat under pressure from the independent [indexer](#runtime-memory-exercise). Include the [paired kernel checks](#paired-kernel-checks) on the same candidate.

Preserve the [v0.1.0 workflow](#185-acceptance-test) as regression coverage. Verify [focus and recovery](../design/hardware-profiles.md#window-focus-and-keyboard-input) during interrupted gestures and service replacement. The previous keyboard timing results do not establish pointer performance.

Extend the [Notepad checks](../../tools/test_notepad.py) to the full [Field progress exercise](../../tools/test_window_progress.py) and to optional work. During a delayed save, [deny access to spare requests](../design/decisions.md#186--protect-interactive-progress-during-slow-operations). Verify that typing appears and a close request can be cancelled before the save finishes. Only the submitted revision can become saved. Preserve subsequent edits on conflict or uncertain completion and avoid an automatic retry. Deny unrelated files, input and pixels. Repeat the failure with Notepad stopped and verify both terminal drafts. Check renderer recovery and safe cleanup. After an update, remove the installer and reboot offline. [Restore the previous build](../design/decisions.md#182--restore-the-previous-application-build-offline) and switch back. Verify newer work remains readable. Verify ordinary response under contention and a clean shutdown.

Snapping, tiling, extra workspaces, richer clipboard formats and drag-and-drop, game input qualification and a general toolkit can follow. Keep working device checks and refusal of unsupported writes. [Moving an installation](../design/hardware-profiles.md#moving-an-installation), shared system and data drives, native storage boot and a wider hardware matrix remain separate goals. The paired guest still requires trusted DMA drivers.

## 18.8 Odin application development

Today, use the [host build instructions](../guides/local-applications.md) to create an application package. Zosimos itself will continue to use the [official Odin toolchain](02-build-and-run.md#21-toolchain).

[ADR 167](../design/decisions.md#167--use-a-custom-odin-compiler-for-applications-only) selects a custom compiler written in Odin for applications only. The goal is to edit a project on Zosimos, build and install it offline, correct a source error and run the revised program while retaining the previous working build. This workflow is planned for after v0.2.0.
