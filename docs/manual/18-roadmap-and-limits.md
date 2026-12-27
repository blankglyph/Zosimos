# 18 · Roadmap and limits

This chapter describes the [v0.1.0](https://github.com/blankglyph/Zosimos/releases/tag/v0.1.0) release, the behavior demonstrated in QEMU and the limits of the prototype. The [v0.2.0 goal](#187-v020-windowing-desktop) is to run a basic native Notepad on the Zosimos desktop.

## 18.1 The v0.1.0 release

[ADR 031](../design/decisions.md#031--freeze-the-v010-mvp) defines a single-user, keyboard-driven graphical terminal system in an x86-64 QEMU VM. The released Q35 guest uses one active CPU, software rendering and a virtual keyboard with COM1 disconnected. Host tools build the boot image and the example application.

The [persistent grid](../../tools/test_grid.py#L1557) supports two terminals and durable document editing. [Application tests](../../tools/test_application.py) cover installation, execution after a host-driven restart and removal. The main graphical shells support [guest shutdown and reboot](../design/decisions.md#078--require-a-live-storage-barrier-before-guest-power-changes).

The [paired Virtio-GPU display](11-graphics-and-display.md#paired-scanout) stages a complete image before switching. The [60 Hz software check](../design/decisions.md#089--verify-presentation-by-displayed-content) passed on the tested KVM host with the interactive X11 Vulkan window. At 1920 × 1080 and 59,973 mHz demand, the [ten-minute workload](16-testing.md#testing-the-interactive-vulkan-window) accounted for all 35,984 numbered updates, 1,800 edits and 150 saved revisions.

The 95th and 99th percentiles from synthetic key input to a matching window sample were 9.870 and 14.198 ms. There were 26 gaps above 25 ms between sampled updates, with a maximum of 33.526 ms. These results leave physical delivery, tearing, physical keyboard latency and the separate 8 ms guest-work target unverified. GTK and TCG carry no performance guarantee.

## 18.2 System behavior

### M1 · Graphical terminal

The Q35 image boots straight to the grid terminal without COM1, runs the supervised shell and the file commands, edits the line through the separate line grant, and keeps the session, the unfinished command and its caret through view replacement. A shell failure restores a prompt. See [normal grid boot](../../tools/test_grid.py#L317).

### M2 · Keyboard input

The [normal Q35 grid](../../tools/test_grid.py#L317) uses a dedicated input service with scoped reads, independent status, named shortcuts, repeat and overflow handling. Init watches the input service control for exit. The [ABI 22 wait operations](../../kernel/events_test.odin) implement absolute deadlines and simultaneous readiness, closure and expiry. Q35 schedules one-shot wakeups and preserves CPU allowances across blocking.

The [foreground checks](../../tools/test_grid.py) exercise editor, nested workspace and shell changes. [Status and readiness checks](../../tools/test_grid.py#L483) cover pending Enter, lost grants, fresh authorization and competing reads. The [repeat measurements](../../tools/test_grid.py#L441) compare ordinary key holds with supplied device repeats. The [contention test](../../tools/test_contention.py) covers dispatch, CPU accounting and keyboard traffic. The [two-window diagnostic](../../tools/test_grid.py#L2939) verifies independent input grants and single delivery with the virtual keyboard. It uses line editors. The normal image runs two full shell sessions.

Typing `echo hello` in the [normal QEMU window](../../tools/test_grid.py#L317) produces exactly one `hello` and a new prompt with serial disconnected.

### M3 · Window management

On [normal Q35](../../tools/test_grid.py#L520), Ctrl+Enter displays both 44 × 8 terminals and Ctrl+] switches focus. Each shell and [each view](../../tools/test_grid.py#L1245) has its own restart budget. The [desktop can restart](../../tools/test_grid.py#L656) and rebuild both views from the surviving session records.

[Both terminals survive service faults](../../tools/test_grid.py#L1471) with their running applications and wrapped commands intact. Ctrl+] restores delivery after recovery. [Ctrl+W releases a view](../../tools/test_grid.py#L2778) and Ctrl+Enter reopens it without restarting the program. [Version 6 snapshots](../../shared/terminal/revision_test.odin) keep content revisions across reads and window changes. [Selective redraw](../../user/compositor/damage_test.odin) updates changed cells and focus indicators through composition and display.

### M4 · Shell and process control

The shell supports quoted arguments, command exit and fault reports, [scoped command output](../../tools/test_grid.py#L1207), [graphical editing and recall](../../tools/test_grid.py#L845) and command-specific help. [Tab completes commands, help topics and paths](../../tools/test_grid.py#L760) in the graphical shell.

[Clear the current grid](../../tools/test_grid.py#L908) with `clear`. [Failure messages](../../tools/test_grid.py#L891) explain how to correct commands and recover from failed launches.

Each graphical terminal enforces [one foreground job](../../tools/test_grid.py#L1135) with a separate context for the shell, each `workspace` and `edit`. Returning to a suspended shell gives it fresh grants.

[Ctrl+C, ps and stop](../../tools/test_grid.py#L1061) interrupt [preparation](../../tools/test_grid.py#L942), CPU-bound and blocked commands. The shell collects a distinct termination result and restores fresh input rights.

### M5 · Storage and editing

[In-place editing](../../tools/test_grid.py#L1671) supports printable ASCII with LF and CRLF within 4 KiB and 256 characters per line. Users can change existing lines, resolve conflicts by reloading, free space and retry, or discard their edits.

A [first save](../../tools/test_grid.py#L2377) publishes the name and complete contents together. A cold restart reopened two edited project documents. A [private draft](../design/decisions.md#079--keep-a-private-recovery-copy-in-each-terminal) survives editor loss in a running terminal. It cannot survive a reset. [Interrupted saves](../../tools/test_grid.py#L2551) recovered complete revisions.

### M6 · Local applications

The [local application guide](../guides/local-applications.md) shows how to build and transfer a package independently of the boot image. The guest validates the manifest and executable without running the program. It seals a private copy, then registers the build for the current user.

The [application tests](../../tools/test_application.py) cover cold restarts, updates and provider recovery. Running commands keep their original builds. Removing a registration preserves user documents.

### M7 · Lifecycle and reliability

An installed command can fault without losing a draft in another window. The [lifecycle scenarios](../../tools/test_lifecycle.py) cover shell and service replacement with ordinary task slots, handles or frames exhausted. They verify that unrelated work can finish, waits remain collectible and the user sees a failure when a retry budget runs out. A [stopped grid shell](../design/decisions.md#081--allow-one-user-requested-shell-retry-in-the-original-terminal) can be retried manually in the same session. After shared desktop service exhaustion, [press and release F12](../design/decisions.md#082--retry-a-stopped-desktop-through-the-boot-devices) at the warning to request one rebuild. Display driver restart is limited to the serial framebuffer diagnostic.

The [grid tests](../../tools/test_grid.py) exercise guest reboot, reopening a saved document, loss of temporary data and guest power-off in one QEMU process. They also cover refusal with an active editor, a retained draft, a failed flush and an unresponsive provider. After [confirmed retirement of the temporary provider](../design/decisions.md#080--allow-guest-power-after-confirmed-temporary-provider-retirement), guest power remains available if every other check passes. On a full volume, a failed save preserves both the previous revision and the editable draft. The user can free space in the other window and retry.

### M8 · Release preparation

Follow [Getting started](../guides/getting-started.md) to boot the kit or run `make run-mvp` from source. Each [acceptance run](#185-acceptance-test) keeps one [execution profile](../guides/getting-started.md#choose-an-execution-profile) throughout. The software performance result applies to the tested KVM and Vulkan configuration. TCG supports functional regression on the same image. Its results depend on the VM settings and the [trusted device assumptions](15-security-model.md).

## 18.3 Known issues

| Issue | Effect |
|---|---|
| Unresponsive devices | [Boot queries](../../user/init/probe.odin) have deadlines. Serial fallback requires a usable UART. The VM without COM1 needs working graphical devices for interaction. |
| Recovery limits | Each failed view has its own retry panel. Shared desktop recovery requires both boot drivers. [Session loss](../design/decisions.md#083--contain-session-loss-to-one-terminal) allows starting fresh in the failed slot. A persistent startup fault can still prevent access. Reset can lose unsaved drafts. |
| Shaped and flowing text still uses full frames | Reflow or shaping can change ink outside one cell. The fixed bitmap grid uses [selective redraw](../../user/compositor/damage_test.odin). |
| Two-window limit | The [paired grid](11-graphics-and-display.md#116-memory-budget) splits four images between the scene and two views. The Bochs compositor reserves both pairs even when empty. A third window returns `NO_SPACE`. |
| Display loss | If paired setup fails, check the [launcher report](../guides/getting-started.md#if-the-desktop-never-appears) even if the guest window stays blank. During [presentation](11-graphics-and-display.md#paired-scanout) the driver can reset the device once per boot. After another failure the last frame can still say **Focused** while input is parked. [F12 recovery](../guides/getting-started.md#recovery) needs a working display driver. |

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
| Terminal | 44 × 8 grid, 480 bytes per row, 64 stored rows maximum, no scrollback |
| Storage | 456 bytes per request, 24 sessions per provider, 256 entries and 16,384 blocks per v1 volume, one contiguous extent per document, one outstanding device request per volume, 3 provider restarts |
| Devices | [Profiled QEMU devices](10-devices-and-drivers.md#102-device-grants). On paired Q35 the numbers identify roles. Fixed-slot diagnostics use bus 0 slots 4 (Bochs), 5–7 (storage), 8 (GPU), 9 (keyboard) and 11 (pointer diagnostic). |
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
| Applications | [Repository search and installation](../design/decisions.md#application-sources), automatic updates, rollback, side-by-side installations, relocation, managed profiles, multiple users and authentication |
| Kernel and power | SMP, growing private memory after launch, demand paging, swap, ARM and mobile ports, suspend and power management |
| Userland | Background jobs, multiprocess job control, self-hosting, third-party ports, optional isolated Linux, POSIX or Windows compatibility |

## 18.7 v0.2.0 windowing desktop

**Planned.** Launch Notepad in its own movable, resizable window on the software-rendered Q35 desktop. Create a plain-text file or open one from guest storage, edit it with the keyboard and mouse, then save it in place or under a new name. The [bundled terminal editor](13-shell-and-commands.md#138-the-editor) remains available. The current [package format](../../shared/application/package.odin) supports output only.

[The release target](../design/decisions.md#166--bound-v020-to-one-desktop-and-an-installed-editor) is one workspace and one native-size display on paired Q35 with one active guest CPU. Use a read-only boot image and a separate writable data image. Keep the [paired host choices](../design/decisions.md#104--ship-one-paired-kit-with-two-host-windows) and keyboard recovery.

| Milestone | What the user should be able to do |
|---|---|
| M9 · Mouse and cursor | Follow one software cursor. Hover, focus, double-click, scroll and drag a selection across an edge. Cancel a gesture or regain focus without a stuck key or click. |
| M10 · Window management | Overlap, move and resize floating windows with the mouse or keyboard. Minimize, maximize, restore, close and switch with Alt+Tab. Retrieve a minimized window from the taskbar. A refused resize leaves usable content. |
| M11 · Graphical applications | Build and install Notepad separately. Use common interfaces to draw, receive scoped input, resize, close and access selected files. Each instance has one main window and one current document. |
| M12 · Toolkit and desktop | Use the launcher, menus, file picker, shortcuts and keyboard-accessible dialogs. See focus and unsaved changes. Scroll, select, cut, copy, paste and undo multiline edits. Copy and paste stay within the instance. |

### Release exercise

1. Open two terminals and the installed Notepad. Create a multiline note, save it as `note.txt`, close it and open it again.
2. Overlap the windows, drag one across another and resize it from an edge and a corner. Check that the content follows the new size. Switch by mouse and keyboard and verify that only the focused window receives typing.
3. Edit the note and save in place. Make another change and use **Save As** to create `copy.txt`. Check that the original still contains the first edit.
4. Make an unsaved edit. Cancel a close request and verify the draft remains. If a save fails, explain why and keep the draft available for retry or **Save As**.
5. Stall and crash another application while the note is unsaved. Finish editing in Notepad and save. Reboot Zosimos, relaunch Notepad without reinstalling it and verify the exact contents of both files.

Preserve the [v0.1.0 workflow](#185-acceptance-test) as regression coverage. Verify [focus and recovery](../design/hardware-profiles.md#window-focus-and-keyboard-input) during interrupted gestures and service replacement. The previous keyboard timing results do not establish pointer performance.

During a delayed save, keep typing. Only the submitted revision can become saved. Preserve subsequent edits on conflict or uncertain completion and avoid an automatic retry. Deny unrelated files, input and pixels. Repeat the failure with Notepad stopped and verify both terminal drafts. Check renderer recovery, safe cleanup, update and rollback without losing the last usable build. Verify ordinary response under contention and a clean shutdown.

Snapping, tiling, extra workspaces, cross-application clipboard and drag-and-drop, game input qualification and a general toolkit can follow. Keep working device checks and refusal of unsupported writes. [Moving an installation](../design/hardware-profiles.md#moving-an-installation), shared system and data drives, native storage boot and a wider hardware matrix remain separate goals. The paired guest still requires trusted DMA drivers.
