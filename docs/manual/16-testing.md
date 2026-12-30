# 16 · Testing

[Host tests](#162-host-tests) run Odin code and Python tools directly on the development machine. They can check a page table entry or a disk record in detail. [Guest scenarios](#163-the-guest-test-harness) boot Zosimos in QEMU and check behavior through serial output, captured pixels, power events and disk contents. A normal boot checks how the components work together. Special images can also replace a service or force a failure at a specific point.

## Whole-system testing

For every feature, add or extend a repeatable scenario that reaches the changed behavior through a normal OS caller. Pick an existing task that shares a resource or service with it. Run both together and check what the user sees, what each participant may access and whether unrelated work continues. Interrupt the shared operation with a relevant stall, cancellation, failure or resource limit. Verify recovery and any durable result after restart. For boot features, include a working boot and the observable outcome when a prerequisite is absent.

Run the feature scenario and `make test-system` against the same revision. The shared test covers the current paired desktop. Passing it alone says nothing about a feature it never invokes. Use the same installation across the steps of each scenario. Keep host checks and controlled guest fault injection for precise failures. Record which paths run only in special images. Keep the feature open until its normal path and interaction with the rest of the OS have passed. Record build, configuration, command, expected and actual behavior and remaining limits.

The [shared scenario](../../tools/test_system.py) boots a fresh extraction of the paired kit. Check guest key repeat and release. Install an app, leave a draft in one terminal and block the app in the other. Cancel Save As, refuse a name collision and save a copy before stopping the app. Reboot from inside Zosimos. Read both files and run the installed app again. [Change the machine](#moving-the-same-installation), edit the copy on NVMe and shut down. In a separate boot with only an unrelated data volume, require write refusal, unchanged disk bytes and working temporary storage. Return to Virtio with the real volume. Check the screen, guest power events, boot image, volume, both file identities and bytes, and the installed build. This uses a separate read-only boot disk and a fixed data slot. It measures functional behavior only.

### Checking the paired desktop

To exercise the floating windows on the same source as the baseline, run the targets in sequence.

```sh
make -j1 test-system test-floating test-window-controls test-tasks
```

Follow [the two-terminal exercise](../guides/desktop.md#try-two-unfinished-commands) when comparing the pixels with the expected behavior. The [floating cases](../../tools/test_floating.py) cover overlap, late paint and a fallback to fixed windows. The [control cases](../../tools/test_window_controls.py) include refusals and keyboard-only operation. The [task cases](../../tools/test_tasks.py) check both windows minimized, reopening and recovery while a save is in progress. These three focused targets run separately from the [regression plan](../../tools/regression_cases.txt).

For a functional check with a blocked installed command, use a separate invocation of `make -j1 test-system test-offline-functional test-retirement`. Save the complete Make transcript and exit status. Run `python3 tools/offline_functional_report.py LOG EXIT_CODE` with those values. The [checker](../../tools/offline_functional_report.py) expects 34 system results, 12 offline results and three retirement results. Each suite uses its own installation of the same kit. The [regression reporter](#functional-regression-report) requires a separate kit batch with `test-offline`.

### Input and recovery

The [focus cases](../../tools/test_input_selection.py) check the ordinary click and a delayed answer for the same window, a different window, an expired choice and a switch during a save. Require the actual press and intervening Enter in the same unresolved question. A missed overlap leaves the case inconclusive. Check both drafts and the number of commands submitted. Require disk progress on both sides of the other terminal’s command, then check the volume, object, revision and bytes after a cold boot.

In the shared test, press the scroll arrow, move horizontally and return before releasing. Four pixels still count as a click. Five pixels start a drag, so returning to the same spot must leave the history in place. The test checks typing with Shift held and released during both gestures.

Run `make test-shortened-draft` to [exercise all three scroll controls](../../tools/test_shortened_draft.py) after a seven-row command shrinks. The guest checks the caret, cancellation of a held drag, independent typing and one durable save in the other terminal, followed by a cold read.

Run `make test-input-layout` to check [pointer identification](../../tools/test_input_layout.py) on six disposable Q35 layouts. With only a spare, conflicting port labels, two unmarked candidates or a tablet and mouse in either order, both terminals must show **Pointer offline** and keep their keyboard focus rules. With an empty spare port, the primary must work until its driver exits. In each case, finish a command, save the other terminal’s draft once and cold boot the ordinary layout to read the edit, run the installed app and point again.

Run `python3 tools/test_input_dispatch.py` to [replay input delivery](../../tools/test_input_dispatch.py) on the host. One case holds Enter and a letter behind a wheel step until the scene answers. It checks the default six records per turn, then splits the same example at different boundaries. The internal build settings `INPUT_SCENE_LIMIT` and `INPUT_READER_LIMIT` each accept one to six records. They limit work per question or read while keeping the packet formats fixed. The [system test](../../tools/test_system.py) also scrolls back with the wheel and submits a visible draft while the other terminal retains its saved result.

Use `python3 -B tools/test_r3.py NEW_DIRECTORY` to compare [queue layouts](../../tools/r3_queue.odin) on the host. Choose an unused local directory. The [replay](../../tools/test_r3.py) checks the [storage cost](../../tools/r3_layout.py) of each reader, including padding, then applies the same input histories to the shared reserve and fixed rings. Run `python3 -B tools/r3_delivery.py --ordering --candidate all --budget all` to check [delivery and cancellation](../../tools/r3_delivery.py) at the same budgets. Add a separate `python3 -B tools/r3_delivery.py --ordering --negative` run to confirm the harness rejects broken adapters. These traces use synthetic times. Measure response on the running guest separately.

Run `make test-input-controls` for [cancellation during a pending click](../../tools/test_input_controls.py). The first two cases check that Escape discards an Enter waiting for the scene, whether the click points at the same terminal or its neighbor. A third case stops a waiting command with Ctrl+C. The old click must leave focus alone if the shell has already resumed with a new input grant.

Two more cases pause the right terminal after it copies a wheel step. Ctrl+C must stop the waiting command on the left and the shell must accept a fresh letter before the right terminal resumes. The wheel step applies once if the pointer stays connected and is discarded if the pointer leaves. Clicking the inactive scroll arrow selects the right terminal. The next complete click scrolls exactly one row. Check both commands and reopen the saved file after a cold start.

The next six cases use the paired window link to report pointer departure, focus loss or a window reset. For each click destination, check that Enter is still waiting on the original question when the guest reads the notice. Require the lost-input warning, both drafts and deliberate recovery. Each case checks a fresh action and a cold read. A missed overlap remains inconclusive. Run [the trace checks](../../tools/test_input_selection_host.py) on the host to validate the evidence format.

The final three cases drag the scrollbar with two drafts open. The same motion returns to live output in the uninterrupted case. After a late pointer reply or driver exit, the earlier rows must stay put through F11 recovery and the old release. Only a fresh drag may return to live output. Holding Shift across the interruption and releasing it during recovery checks that typing continues in the right terminal. The left terminal saves its own draft and reads it back after a cold start.

The [recovery cases](../../tools/test_input_recovery.py) interrupt a held drag at the scene and a pending selection at the desktop supervisor. Hold Shift through replacement, check that the old button release has no effect, resume deliberately and type a lowercase letter before releasing Shift. Verify the independent command, fresh click, save and cold read.

Close a window while dragging its scrollbar. Reopen it under the held button. The old release and the first focus click must preserve the scroll position. Require a fresh drag and a single command on that terminal. Separately, pause the inactive terminal after it copies a wheel event and before it rechecks status. Keep typing in the other terminal, then close it to move the reader to the center. Neither the copied event nor a new wheel step over empty desktop may scroll the moved terminal. Check one newly aimed wheel step, both drafts, the saved revision and the cold read.

Also send a wheel step while closing the left terminal. Confirm that the input service signals the pending question before the display switches, and the scene collects it afterwards. Require an empty hit for that report. A fresh wheel step at the very same pixel should scroll the newly centered terminal once. Restore the pair and verify both drafts and the saved data after restart.

The [window lifetime cases](../../tools/test_input_reuse.py) check both shell exit watches before and after a window disappears. Hiding a terminal must preserve both watches. Starting a fresh right terminal must replace only the right shell’s watch. Check again after typing in both terminals. The [kernel tests](../../kernel/process_test.odin) also check that both watches can be created and collected with no spare handle, even when one shell exits early.

### Functional regression report

From the development checkout, choose a new directory under the ignored output tree. The [reporter](../../tools/regression.py) copies the Git working files, including pending and nonignored new files, into a local snapshot. Review the input list with `git ls-files -co --exclude-standard` first. Keep private material out of the source set. Reserve scratch space for all active batches and retries. Disk use depends on the host filesystem and how many failed builds need to be retained.

```sh
python3 tools/regression.py run docs/outputs/regression-01 --jobs 4
python3 tools/regression.py verify docs/outputs/regression-01
```

The [case plan](../../tools/regression_cases.txt) covers 30 functional targets. Each batch has its own build directory. The default is one lane. With up to four lanes, the standalone display and contention batches run alone after the others. The system, offline and retirement checks share one invocation. They must use the same shipped kit and three independent installations. The seven kit reports in the ordinary batch must agree too. To compare installations with [distinct identities](../guides/storage.md#set-up-back-up-and-repair-a-kit), [each script](../../tools/test_mvp.py) puts the shipped identity back into a copy of its boot image and compares that with the ZIP. Keep interactive, timing and hardware qualification separate.

Every attempt retains its start record, Make log and working copy. The final JSON records observed labels, log lines, identity evidence, selected artifact hashes and the batch verdict. A PASS line can describe an intermediate check. Require the complete ordered sequence, successful Make exit and unchanged sources. Verification reads the latest attempt of every batch. A missing final record leaves the batch open. To repeat a failed batch on the same snapshot, run `python3 tools/regression.py retry docs/outputs/regression-01 kit` with the reported batch name. Earlier evidence stays available. Use a new run for changed sources.

When a scenario changes, review the expected labels and [reporting checks](../../tools/test_regression.py) alongside the assertions. Keep measurements separate from case identity. Preserve [independent evidence](../design/decisions.md#155--preserve-independent-evidence-for-each-regression-case) for each variation, including the split 512 MiB and flat 96 and 256 MiB pressure runs.

#### Screenshot storage

[Capture](../../tools/test_display.py) checks the original pixels in memory. It saves each extra frame as `build/display-*.ppm.gz` with lossless gzip compression. Repeated identical captures at the same path need no rewrite. A new observation replaces the previous file only after a complete write. The twelve required pressure frames retain their plain PPM paths and independent hashes. For an interrupted batch or standalone Make run, use `gzip -dc build/display-system-start-save.ppm.gz > /tmp/example.ppm` with an unused output path. Old loose PPM files from earlier builds can still be present.

During `run` and `retry`, the reporter [packs extra screenshots](../../tools/regression_frames.py) as **each Make batch finishes**. It records the original PPM names in `result.json`, reads back and compares every restored byte and syncs `work/build/display-frames.zip` before removing the individual captures. A failed batch keeps its own archive and failure record. An interrupted attempt with no final result keeps its individual files.

Only a newly verified batch discards rebuildable compiler products and diagnostic images directly under its own `work/build`. It keeps frozen inputs, required artifacts, logs, timelines and packaged kits. Failed builds retain their binaries and disks. Standalone runs keep their individual captures.

#### Test disks and write measurements

[Disposable fixtures](../../tools/fixture_io.py) stream the kit’s disk images to new independent files, omitting zero blocks. Use `copy_image` for a fresh disk and `copy_entry` in a new tree. Use `restore_image` for a deliberate overwrite of the same file. The [provisioning checks](../../tools/test_provision.py) compare every extracted member with ordinary ZIP extraction. The [installation journey](../../tools/test_installations.py) checks both complete image digests after interrupted setup and a clean boot. The [launcher](../../tools/provision.py) reserves the full space for each replacement before omitting zero writes. The restore tests still run the real backup and restore commands.

The host uses one temporary file at a time per sampling operation for screen dumps, memory reads and simulated power-cut states. It prefers `/dev/shm` for samples up to 32 MiB with another 32 MiB free and falls back to the test filesystem. This is a placement check, not a memory reservation. Guest volumes, filesystem identity, synchronization, cold reopens and restore operations stay on the original storage path.

Each `run` or `retry` reports one `writes-*.json` interval across the selected batches from the start of execution through cleanup. Linux `write_bytes` counts writes charged to the reporter and its waited-for children. Subtract `cancelled_write_bytes` for an estimate after dirty pages were discarded. `device_bytes` measures all writes to the output device during that interval, including other programs. Delayed writes can fall outside the interval. Neither measure counts flash wear directly. Unsupported counters are omitted. These measurements do not affect test verdicts.

`verify` and `incident` are read-only. To resume screenshot cleanup after a storage error, run `compact` with the matching reporter. It checks the latest attempts, skips unfinished ones, and refuses to overwrite a conflicting ZIP. It never removes build products from an existing report. An incomplete report still returns failure even when its screenshots were successfully archived. Use the saved `source/tools/regression.py` when the checkout has moved on.

```sh
python3 tools/regression.py compact docs/outputs/regression-01
python3 -m zipfile -l docs/outputs/regression-01/kit/attempt-0001/work/build/display-frames.zip
python3 -m zipfile -e docs/outputs/regression-01/kit/attempt-0001/work/build/display-frames.zip build/kit-frames
```

### Locating an interruption

The [timeline](../../tools/regression_timeline.py) runs automatically with the reporter. The following commands read local records without launching tests or sending data. The first looks across reports directly under the default output directory. Supply a particular run directory to narrow the search. Replace the example timestamp with the time of the interruption, including its UTC offset or Z.

```sh
python3 tools/regression.py incident
python3 tools/regression.py incident --at 2026-12-23T23:05:00-06:00
python3 tools/regression.py incident docs/outputs/regression-01 --at 2026-12-23T23:05:00-06:00 --support
```

Check every entry under `recent`. Follow the local Make log at `start_line` for the last recognized scenario or `suite_line` for the last script. Some scenarios report only a result. The latest start and result can describe different work. Check `first_error` even if Make continued to another target. Each attempt has a separate `events.jsonl` with UTC observation times, elapsed milliseconds and log line numbers. A heartbeat every five seconds during silence shows the host observer was running. Only attempts seen within ten seconds without a closing record appear as recent. Older open attempts appear under `unfinished`. Check the last three closed attempts and the counts of unreadable and missing journals as well.

Timestamps reflect when the observer read complete lines. Buffering or an abrupt stop can leave a gap. Direct Make runs and older reports have no journal. An empty list cannot rule out other activity. Use `verify` for the verdict, including the journal integrity check.

If an external notice interrupted the work, stop the affected action. Preserve the exact notice, time, timezone and conversation reference separately. Compare the recorded work with its authorized scope before deciding on remediation. Overlap alone cannot establish a cause or a policy violation. The `--support` view includes only timing, short identifiers, event categories, states and counts. Review it before sharing. Keep source snapshots, raw logs and guest data local.

## 16.1 Suites

Run [decision lookup](../../CONTRIBUTING.md) before implementation. Both `make test` and `make test-system` include `make check-decisions`. It checks the records, subsystem indexes and links, then [tests the contributor workflow](../../tools/test_decisions.py) in a temporary tree. The [shared journey](../../tools/test_system.py) also checks that its test entry leads back to the rules for the behavior it exercises. This host check cannot establish guest behavior.

Run the suites one after another from the repository root. They share `build/` and its log files.

| Command | Runs | Machine |
|---|---|---|
| `make test-activation` | [Selection](../../tools/test_activation.py) interrupted at four boundaries, executable and ring verification, withdrawal, polling at minimum capacity and a bridged keyboard | Paired Q35 TCG, GDB, GNU binutils |
| `make test-pressure` | [Normal desktop](../../tools/test_pressure.py) with no spare frames, a held display read, service loss, refocus, save and cold reopen | Paired Q35 TCG, GDB, GNU binutils |
| `make test-offline-functional` | [Interrupted save beside a blocked `greet --wait`](../../tools/test_offline_functional.py) and the offline recovery controls. See the [standalone transcript check](#checking-the-paired-desktop). | Q35 TCG, disposable installations |
| `make test-offline` | [Paired recovery](../../tools/test_offline.py) during an interrupted save, independent work, relocated devices, missing dependencies, storage refusal and coordinator versus owner loss | Q35 TCG, disposable images, GDB, GNU binutils, local Unix sockets |
| `make test-boot` | [Paired startup and refusal](../../tools/test_boot.py), timer admission, GPU expiry, input isolation, storage progress and a saved edit beside a worker, then [startup across RAM sizes](../../tools/test_startup_memory.py) | Q35 TCG, GDB, GNU binutils, local Unix sockets |
| `make test-system` | [Whole-system baseline](#whole-system-testing) with two terminals, a blocked installed app, Save As, guest reboot and cold moves on one installation | QEMU Q35, TCG |
| `make test-floating` | [Paired terminal movement and resize](../../tools/test_floating.py) with a full pixel reference, both drafts, save and cold reopen, late paint, worker and scene exits, input withdrawal and the small-memory fallback. Run on the same kit as `test-system`. | QEMU Q35, TCG, GDB and binutils |
| `make test-tasks` | [Floating terminal retrieval and recovery](../../tools/test_tasks.py) on the paired kit. Release Maximize over the adjacent Close button and check both drafts survive with unchanged geometry. Compare complete frames for raised and held title buttons, cancellation by pointer departure or Escape, whole-entry taskbar selection, both directions of switching, cancellation, close and reuse, both minimized, keyboard-only access and reduced work area. Tap Alt+Tab or release an existing highlight before and after a delayed background close reaches the screen. Check two fresh edits, both drafts after reopening, a valid switch and unchanged disks. During [view replacement](../../tools/test_selection.py), select the waiting terminal with and without a refused close. Check fresh typing on the focused terminal, then verify a deliberate switch in both directions. Hold Ctrl through the first confirmed switch and tap ] again. Compare the refused step with a single tap, a fresh Ctrl press, observer detachment and a ready peer. Keep Ctrl down across two refusals and switch once the peer returns. Check both edits separately, each caret and both disk hashes. Interrupt a drag and a resize, refuse an oversized request beside a pending save, check exact data and cold reads, then shut down. | QEMU Q35, TCG, GDB and binutils |
| `make -j1 test-window-continuity` | [Field during a delayed save](../../tools/test_window_continuity.py), both input queues, loss and recovery, close and transfer, refused file changes, grant retirement and cold contents. | Paired Q35 TCG, GDB, one guest at a time |
| `make -j1 test-window-resume` | [Field after a pause](../../tools/test_window_resume.py). Compare uninterrupted and cancelled typing and clicks, return to the same window, close, both rename orders, preservation of the original writer, menu refusal during Save and both files after restart. | Paired Q35 TCG, GDB, one guest at a time |
| `make -j1 test-installed-window` | [Field](../guides/local-applications.md#open-field-beside-two-terminals), two builds, selection and revocation, pending saves, refusals, reactivation and [owner recovery](../../tools/test_window_recovery.py). Includes separate reader and application diagnostics. | Paired Q35 TCG, GDB, one guest at a time |
| `make test-start-menu` | [Start menu](../../tools/test_start_menu.py) beside an unsaved edit and a second terminal draft. Dismiss the menu, refuse shutdown, save, shut down, check the file after restart and repeat with no windows. Check temporary work with the data disk absent. | QEMU Q35, TCG |
| `make test-window-scene` | [Installed window controls](../../tools/test_window_scene.py) beside two terminal drafts. Check the eight-pixel border and follow its colour from the title to both bottom corners before and after focus. Send both button edges together. Check the recessed button before each maximize, restore, minimize and close action. Retrieve the minimized client. Cancel a close from an inactive title bar, reopen the client, resize it to the minimum and check that both terminal commands still run. | QEMU Q35, TCG |
| `make test-window-controls` | [Paired menu and keyboard navigation](../../tools/test_window_controls.py) with and without pointing devices. Check full images through focus loss, both drafts, off-screen requests, size limits, a held close and three cycles of complete overlap, refusal, retirement and reuse. Compare free and reserved frames, tasks and occupied handles at each matching state. Delay the outgoing pair and the centered survivor separately. Check the complete cursor before further movement, then use the menu in place or release the old drag and start a fresh one. | QEMU Q35, TCG, GDB and binutils |
| `make test-shortened-draft` | [Review after Backspace](../../tools/test_shortened_draft.py), interrupted drag, sibling edit and cold read | QEMU Q35, TCG |
| `make test-input-layout` | [Missing, ambiguous or mismatched pointers](../../tools/test_input_layout.py), empty spare port, continued keyboard editing and cold recovery | QEMU Q35, TCG, GDB and binutils |
| `make test-input-controls` | [Escape, Ctrl+C and focus loss](../../tools/test_input_controls.py) during pending scene decisions, independent control while a reader is paused, click ownership, pointer recovery during a drag and cold reads | QEMU Q35, TCG, GDB and binutils |
| `make test-standby-order` | [Keyboard recovery](../../tools/test_standby_order.py) with three storage controllers, an open editor and a waiting installed command. Check a pending pointer decision, an active replacement, cancellation and cold reads on all three volumes | QEMU Q35, TCG, GDB and binutils |
| `make test-standby-delays` | [Busy keyboard recovery](../../tools/test_standby_order.py) on the same three drives. A brief stall must keep the original keyboard. A persistent stall with the spare pointer active must offer the protected keyboard even without unreserved pages. Check both drafts, cancel a partial F12 and reopen all saves cold. | QEMU Q35, TCG, GDB and binutils |
| `make test-input-reverse` | [Scripted recovery](../../tools/test_input_reverse.py) starting with keyboard loss and an interrupted F12 press | Host, Odin |
| `make test-retirement` | [Late delivery](../../tools/test_retirement.py) after keyboard, pointer and display driver exits. Check pending interrupts, quarantined pages, both spares and a cold read after display loss during a save | QEMU Q35, TCG with plug-in support, matching qemu-plugin.h, GLib headers, pkg-config, C compiler, GDB and binutils |
| `make test-mvp` | [Profile checks](../../tools/test_profiles.py) and two complete [acceptance runs](18-roadmap-and-limits.md#185-acceptance-test) from fresh extractions of the boot kit | QEMU Q35 |
| `make test-mvp-paired` | [Persistent paired display](#persistent-paired-display) with the same profile checks and acceptance workflow, then delayed output and lost completions | QEMU Q35 |
| `make test-mvp-gtk-functional` | Private GTK, host cursor visibility, input, presenter replacement, display loss during save and cold reopen without the motion burst or backlog trials | QEMU Q35 TCG, GTK 3, Weston, Xwayland, libX11, libXfixes, libXtst and GDB |
| `make test-mvp-gtk-capture` | [Relative mouse recovery](../../tools/test_capture_recovery.py) on a private desktop. Check idle release, early and held F10, F9, a delayed renewal, both driver replacements, window loss during a press, fresh clicks in both terminals, typing and cold saves | QEMU Q35 TCG, GTK 3, Weston, Xwayland, libX11, libXtst and GDB |
| `make test-mvp-gtk-recovery` | [Keyboard-only recovery](../../tools/test_fallback_recovery.py) on a private QEMU GTK desktop. Switch away with F12 held or release it outside, hold F11 early and check ordinary confirmation. Verify both prompts, explicit focus, both saves and cold reads | QEMU Q35 TCG, GTK 3, Weston, Xwayland, libX11, libXtst and GDB |
| `make test-mvp-gtk-focus` | [Two focus returns](../../tools/test_focus_return.py) while Return and Shift are held, released away or awaiting a reply. Check the warning, deliberate return, one submission, the other editor and cold reads. Missing the pending reply makes the result inconclusive | QEMU Q35 TCG, GTK 3, Weston, Xwayland, libX11 and libXtst |
| `make test-mvp-gtk` | [Paired GTK and private relative VM](#testing-the-interactive-vulkan-window), pointer, focus loss, paused guest and save | QEMU Q35 TCG, GTK 3, Weston, Xwayland, libX11 and libXtst |
| `make test-mvp-vulkan` | [Packaged interactive window](#testing-the-interactive-vulkan-window), focus, remap, reconnection and guest reboot | Linux X11, KVM, Vulkan, QEMU D-Bus display |
| `make test-mvp-timing` | [Timing feedback](#testing-display-timing-feedback) with immediate and scheduled guests | Host and QEMU Q35 |
| `make test-store-v2` | The v2 record codec host tests | Host |
| `make test-block` | [Command encoding](../../user/block/drives_test.odin), [grant bounds](../../user/block/range_test.odin), [disk layouts](../../user/block/layout_test.odin) and [survey seals](../../user/block/survey_test.odin) | Host |
| `make test-drives` | [Drive checks](../../tools/test_drives.py) below the desktop on Virtio, SATA and NVMe. Recorded, changed and unidentified drives, several SATA ports and NVMe namespaces on one controller, GPT partitions with intact neighbors, and drives that refuse or cannot flush. Serial diagnostic images. | QEMU Q35, TCG, `sfdisk` |
| `make test-binding` | Which file, drive and partition may hold this installation’s data, on the ordinary kit. [Launcher records](../../tools/test_pairing.py), [setting up unpacked kits](../../tools/test_provision.py), [several installations from one ZIP](../../tools/test_installations.py), [recording older workspaces](../../tools/test_legacy.py), [converting those from before v0.1.0](../../tools/test_convert.py) and [working in them](../../tools/test_older.py), [a killed launcher, copies and restores](../../tools/test_workspace.py), [copies beside the original](../../tools/test_copies.py), [choosing an unrecognized disk](../../tools/test_choice.py), [unlocking it through the launcher](../../tools/test_release.py), [keeping it](../../tools/test_keep.py), [restoring a whole workspace](../../tools/test_restore.py), [several volumes behind one controller](../../tools/test_shared.py) and [power loss or a lost drive at each step of a save](../../tools/test_power_cut.py). | Linux host with ext4, XFS, Btrfs or tmpfs, QEMU Q35, TCG, GDB, `sfdisk` |
| `make test-sata` | The extracted kit and its launcher with the data disk behind a [separate SATA controller](../../tools/test_sata.py). Setup, choosing, keeping and the next automatic start, with one disk and with four on the controller. The same interruptions, failures and restores as on Virtio, and an ordinary Virtio start beside every kind of SATA hardware. | Linux host as for `test-binding`, QEMU Q35, TCG |
| `make test-hardware-move` | [Cold move and return](#moving-the-same-installation) with one installation and three cold boots | QEMU Q35, TCG |
| `make test-hardware-move-matrix` | [One hardware change at a time](#moving-the-same-installation) with one installation and seven cold boots | QEMU Q35, TCG |
| `make test-uefi` | Six [UEFI boots](../../tools/test_uefi.py) including a GRUB retry, two direct clone selections, an unsupported route and a separate boot manager selecting the second clone | QEMU PC, TCG |
| `make test` | The [standard host packages](#162-host-tests), including `test-store-v2` and `test-block`, then **15** guest scenarios | Host, then QEMU PC |
| `make test-q35` | The same suite with `-machine q35,pit=off,hpet=off`, plus a [timer setup check](#163-the-guest-test-harness) on the first boot | QEMU Q35 |
| `make test-slow-save` | Repeat the [grid Save As check](../../tools/test_grid.py) and [system baseline](../../tools/test_system.py) with the data disk limited to 30 writes per second during the Save As journeys. Check both terminal screens, file identities and exact saved bytes. | QEMU Q35, TCG |
| `make test-files` | Check the editor action bar, editing and snapshot rules. On Linux, [record the calls](../../user/files/save_order_test.odin) from writer collection through receipt acknowledgement to the first Write or empty Commit. | Host |
| `make test-save-recovery` | Includes `make test-files`. [Paired storage](../../tools/test_save_recovery.py) with repeated sector errors, two missed read replies, reconnect, interrupted grant delivery and a full rescue destination. Stop and restore the draft after a refused first save or rescue. Check the older warning before any key after two unanswered saves. A damaged document makes the volume read-only. The healthy note stays readable, its draft is rescued and the disk stays unchanged. Uses controlled driver and shell variants for missed replies and delivery failures. Normal cold boots verify exact contents. | QEMU Q35, TCG |
| `make test-storage` | `test-block`, [**31** storage scenarios](../../tools/test_storage.py) including eight address checks at 2 and 16 TiB, [moves between disks](../../tools/test_migrate.py) stopped at every step with eight starts of the workspaces they leave, twelve starts of [older and converted grid and serial workspaces](../../tools/test_older.py) and offline checks for provisioning, placement, integrity and export | Host, QEMU PC and Q35 |
| `make test-memory-objects` | [Protected CPU mappings](04-memory.md#protected-cpu-objects), [partial allocation, cancellation and owner reuse](../../user/init/object_probe.odin), exclusive writes, revocation, capacity, [waitable release after the last reader](../../user/init/frame_probe.odin), [three-source composition, grant rollback and renderer recovery with a retained output](../../user/init/render_probe.odin), [whole-set reservation, rollback and protected capacity under pressure](../../user/init/budget_probe.odin) and cleanup | QEMU Q35, one CPU |
| `make test-pci` | [Fourteen guest boots](../../tools/test_pci.py) comparing PCI inventories with QMP, downstream and identical tablets, duplicate claims, abort, DMA quarantine, interrupt budget refusal, oversized and repeated activation, interrupt reopening, pixel reassignment, selection, ties, stalls, wrong replies, simulated replacement of the selected or an unrelated function, keyboard input, serial screen fallback after premature readiness and [coordinator loss with live input and a retained driver exit](10-devices-and-drivers.md#driver-supervision) | QEMU Q35, one CPU, TCG |
| `make test-pointer` | Seven [report tests](../../user/pointer/report_test.odin) and ten [virtual pointer boots](#virtual-pointer) | QEMU Q35, one CPU, TCG |
| `make test-frame-schedule` | [Estimated 60 Hz redraw deadlines](../../tools/test_frame_schedule.py), burst edits, scrolls, two windows, replacement and explicit refocus | QEMU Q35, one CPU, headless |
| `make test-display` | **16** display scenarios with QMP screen capture | QEMU Q35 |
| `make test-mvp-cadence` | [Installed application workload](#installed-application-workload) with a disposable volume and unchanged paired boot image | Host and QEMU Q35 |
| `make measure-mvp-cadence` | The same workload with KVM, GTK and optional window sampling | Linux desktop, QEMU Q35 |
| `make measure-mvp-host` | [Trace the installed workload](#tracing-the-installed-workload) through QEMU and GTK, with optional window sampling | Linux desktop, GTK 3, QEMU Q35 |
| `make measure-mvp-present` | [Separate host presenter](#testing-a-separate-host-presenter) on the paired guest | Linux X11, QEMU D-Bus display, Q35 |
| `make measure-mvp-vulkan` | [Host Vulkan timing](#testing-host-vulkan) on the same guest | Linux X11, Vulkan, QEMU D-Bus display, Q35 |
| `make measure-mvp-latest` | [Latest-ready presenter](#testing-bounded-latest-ready-presentation) with QMP input | Linux X11, Vulkan, QEMU D-Bus display |
| `make measure-mvp-interactive` | [Interactive presenter](#testing-the-interactive-vulkan-window) with X11 input and optional refresh observations | Linux X11, Vulkan, QEMU D-Bus display |
| `make measure-mvp-timing`, `make measure-mvp-scheduled` | [Compare feedback and scheduling](#testing-display-timing-feedback) on disposable guest builds | Linux X11, Vulkan, QEMU D-Bus display |
| `make test-cadence` | Timing analysis, a numbered two-window stream with immediate and paced output, delayed focus and device loss | Host and Q35, one CPU |
| `make measure-cadence` | [Guest and window measurements](#measuring-presentation) with GTK and SDL | X11 desktop, Q35, one CPU |
| `make measure-host` | [Correlate QEMU commands, GTK redraws, Cairo paints and X11 samples](#tracing-host-delivery) | Linux X11, GTK 3, Q35, one CPU |
| `make measure-host-gl` | [Compare GTK and SDL with host OpenGL](#comparing-host-opengl) | Linux X11, GTK 3, SDL2, host GL, Q35, one CPU |
| `make test-virtio-grid` | [Paired kernel tests](#paired-kernel-tests) and **10** [paired grid scenarios](../../tools/virtio_grid.py) with delayed staging and commit, device timeouts, reset, withheld reset acknowledgement, detach, desktop retry, focus, concurrent scrolling and typing, renderer stalls, editing and session recovery | QEMU Q35, one CPU |
| `make test-terminal-session` | Detachable session and view | QEMU Q35 |
| `make test-grid` | **74** graphical scenarios without a serial port, driven by QMP key events | QEMU Q35 |
| `make test-lifecycle` | **24** [guest scenarios](../../tools/test_lifecycle.py) covering stalled peers, partial allocation, service and input recovery, exhausted resources and installed application faults | QEMU Q35 |
| `make test-running-builds` | [Installed tasks](../../tools/test_running_builds.py) during preparation, detach, provider loss, replacement, pruning, rollback and shutdown | Paired Q35 |
| `make test-registration-versions` | [Registration compatibility](../../tools/test_registration_versions.py) across the ordinary kit and an output-only comparison writer, including failed publication, damage, ambiguous identity and conflicting active or previous builds through cold restart | Paired Q35 |
| `python3 -B tools/test_copies.py --older-record` | After building the paired kit, check [launch advice](../../tools/test_copies.py) with a missing drive and an older boot record, then restore the current record and launch from the unchanged disk | Paired Q35 |
| `make test-local-app` | [Package checks](../../tools/test_application.py) and 53 guest scenarios including [metadata recovery](../../tools/test_storage.py) | Host, then QEMU Q35 |
| `make test-recovery` | [Storage recovery](../../tools/test_recovery.py) beside an installed worker, including late checks, a second save after "Not saved", a three-page read after replacement, driver loss, an interrupt after driver retirement and power refusal | Q35 TCG, GDB, GNU binutils, QEMU tracing, local Unix sockets |
| `make test-compute` | [Save, repeat a key and cancel](../../tools/test_compute.py) beside an installed CPU-bound application, then reject a late save as evidence of overlap | QEMU Q35, TCG, one CPU |
| `make test-terminal-shaping` | Optional HarfBuzz view | QEMU Q35 |

A failing scenario raises an error with the tail of the transcript and makes the target exit nonzero. Scenarios with a serial port write their full transcript to `build/NAME.log`. Display and grid tests also keep [lossless screen captures](#screenshot-storage). QEMU prefers a memory-backed file because it captures in the thread that also delivers guest timers.

The optional `make test-uefi` adds `sfdisk` and `grub-mkstandalone` with x86_64-efi modules to the usual build tools. It wraps the FAT volume in a temporary GPT disk for direct boot. A second VM starts GRUB, rejects a Zosimos image missing its kernel and boots a good copy on the other disk without a reset. Both runs check a shell command. The test uses only temporary disk images and a private GRUB configuration. See [booting through a menu](03-boot.md#booting-through-a-menu) for the limits of this setup.

The [acceptance harness](../../tools/test_mvp.py) checks the kit inventory, guide and launcher, scans both images for debug data and local paths, and compares every sector of the initial volume with a freshly provisioned copy containing only the example. It types through the Virtio keyboard and compares the rendered terminal cells and focus indicators. Each run keeps the same QEMU process and disk through guest reboot. QMP reports the reasons for reset and shutdown. After exit the harness checks the unchanged boot image, verifies the data volume and compares the saved bytes and installed build digest.

Run `make -j1 test-activation test-pressure test-system test-offline test-retirement` in one isolated build. Compare the `Shipped kit` lines. They must be identical. The pressure test withholds only unreserved frames between submissions on the ordinary kit. The 96 MiB boot checks occupied physical 64 MiB and the short keyboard. The 512 MiB boot splits RAM at 256 MiB with the remainder above 4 GiB. [Translation inspection](../../tools/test_layout.py) checks real supervisor and user permissions, high front pages, low DMA and unmapped holes. Compare the old and replacement fronts while the read is still outstanding. The separate object guest exercises partial resize rollback, leaf reclamation and zeroing.

Run `make test-boot` in a separate build before the shared baseline. It uses a fresh kit and disposable volume. [Layout checks](../../tools/boot_layout/main.odin) guard the debugger offsets. The test relinks symbols and compares flat images before injecting faults through a private QEMU socket. It masks processor features individually and tests missing calibration input, a frozen reference and a masked timer. It distinguishes a suppressed notification from an unrung doorbell and a stale fence. It also delays receive and reply separately and collects a real reply at expiry. It faults each driver on return from its successful probe reply. The admission operation must identify the failed role without publishing BA. The test checks cleanup and repeats display loss with COM1 present. It separately faults the first display transfer and keyboard stream reset after admission. It exhausts desktop retries and holds both shells before their first read. A focused prompt with sleeping readers must leave the warning armed and discard early input. It checks launcher notices, guest task and IRQ state, held pages, disk bytes after attempted input and real COM1 input on a separate boot. The successful guest must confirm the first prompt separately from admission on both boots. A recovered boot must run the compute journey below with timer interrupts captured in the worker. These are controlled faults on the ordinary kit. The tests do not qualify physical devices or establish timing limits.

The same target then runs [startup memory](../../tools/test_startup_memory.py) without a debugger. It boots the ordinary kit at every MiB from 80 to 87 and at 64 MiB. Each must report CE before admission, name memory in the launcher notice, leave the GPU untouched and return every desktop hold while storage keeps running. It then closes in on the first size that starts. Every size tried must either refuse this way or reach a prompt that accepts input. Admission followed by a halt fails the test. The `limit` cases repeat this with no data disk and with two identical ones. The notice must name the disk (C9 or CA) rather than memory (CD), since more memory cannot help. At 88 MiB the two-terminal release workflow must also install and launch the greeting app, cancel it while waiting, reboot and read the same revision after a cold start. To run this case alone with the paired kit and example packages built, use `python3 tools/test_startup_memory.py application`. Complete draft, escape, save and cold reopen journeys run at 88 MiB, 96 MiB, 256 MiB and 2 GiB. The sizes follow today's images and set no requirement. Three debugger cases withhold DMA pages or general frames at 2 GiB to check the same report before and after the display attaches. `make test-offline` does this for the disk driver and requires CD with a working desktop.

The `storage` case holds the persistent provider after its first mount. With no serial console, the display probe expires (B8). Typing a write command must leave the held provider and disk counters unchanged. After the provider exits, init must replace it in the same reserved slots. Require a newer control generation, additional block completions, fresh data reads and a return to the service loop within the host test timeout. Both images must stay unchanged. This checks independent progress through replacement. It does not establish that an editor can reopen a document after a storage failure.

The [retirement test](../../tools/test_retirement.py) runs the paired drivers. A [single-CPU timing plug-in](../../tools/test_retirement_window.c) lets a real key or button release arrive during teardown. For the GPU, debugger steps keep a real transfer interrupt waiting across the driver's scheduled exit. In each case, first verify ordinary delivery sets the pending flag. Then check the vector waiting after quarantine, its arrival and its acknowledgement without new pending work. Check pages again after the surviving work finishes, including any grouped pages returned by the desktop. After display loss, keyboard input must leave the disk unchanged. Check the surviving save and the absence of the unsubmitted file on cold boot, then run the same command with a visible prompt. These controlled timings do not establish how often a race occurs or how a physical device behaves.

Run `make test-recovery` separately on disposable images. To repeat a schedule after building, pass case names to `python3 tools/test_recovery.py`, for example `crash root late`, with the same QEMU and firmware environment. The test compares the pre-write receipt, both panes, child exit, block activity, guest power events and stopped volume. The debugger delays individual boundaries on the paired binaries. The wake cases hold the Virtio doorbell until the driver parks, suppress the device notification or one timer arm, and check ring completion and the interrupt trace. A keyboard event may supply an independent wake. The `driver-irq` case faults the block driver after the disk completes its real request but before the CPU takes the interrupt. The kernel must quarantine the driver's grant first, then discard the interrupt when it arrives in another task. The case also requires an ordinary completion to be accepted beforehand, and the keyboard, worker and other terminal to continue. These are controlled faults and the elapsed host times include debugger stops.

Run `make test-compute` separately. It installs a [finite worker](../../examples/compute/main.odin) in a temporary paired workspace. One pane must show a durable save while the other still shows the first run in progress. While that run continues, one press in the first terminal must produce repeated letters and release must stop them. The test switches focus, cancels the worker and checks that the original terminal kept the exact line. It submits that line, checks the reply and uses both shells again. A second run must finish with the expected result. After reboot the test verifies the document and installation. A control waits for the worker to finish before saving. The save must succeed and the overlap check must reject it. This checks visible progress on one CPU. It cannot identify the interrupt that let the save proceed.

The [release checks](18-roadmap-and-limits.md#185-acceptance-test) require `make -B test`, `make test-q35`, `make test-storage`, `make test-display`, `make test-terminal-session` and `make test-grid` to pass in sequence. The targets repeat the host tests across machine profiles and include offline storage checks. Run `make test-local-app` separately for the M6 package checks and `make test-lifecycle` for the M7 failures. Run `make test-terminal-shaping` for the optional HarfBuzz case.

## 16.2 Host tests

For the current development registration format, run these two host checks from the checkout root. They use Odin and disposable fixtures.

```sh
python3 -B tools/test_registration_compatibility.py
python3 -B tools/test_registration_preservation.py
```

The [compatibility test](../../tools/test_registration_compatibility.py) reads images from the [guest store library](../../shared/store/compatibility_test.odin) with the offline reader. The [preservation test](../../tools/test_registration_preservation.py) checks that importing a document preserves both registrations and their builds, and that a conflicting claim blocks the import. See also the [registration rules](../../shared/store/qualified_test.odin) and [build lifetime tests](../../user/init/builds_test.odin). The paired guest tests are `make test-running-builds` and `make test-registration-versions`.

Run `make test-present-input` with the paired presenter development libraries to check [keyboard and click cancellation](../../tools/test_present_input.c) without a desktop or VM. The test supplies X events, a simulated clock and scripted replies to the presenter. It checks key edges and interruption reports, including a held Return across expiry, overflow and a close message. Run `build/test-present-input repeat-close` to isolate that case. Use `build/test-present-input native-edges` to check all four corners and an outside release. Run `python3 tools/test_cursor.py` for the [clipped pixel checks](../../tools/test_cursor.py). Use the [interactive guest tests](../../tools/test_interactive.py) to check the visible draft and deliberate submission.

The [boot bundle tests](../../tools/test_bundle.py) run under `make test` and `make test-q35`. Run `python3 tools/test_bundle.py` alone to check aliases, boot roles, automatic workspace inclusion and the 4 MiB archive limit without building a guest. The tests use synthetic programs and intercept calls to mtools.

Odin host tests live next to the code in `*_test.odin` files and are marked `@(test)`. They exercise contextless procedures used by the guest and isolated models such as shared reset preparation.

| Package | Covers |
|---|---|
| `kernel` | [Private handoff and origin relay](../../kernel/boot_test.odin), [Resource budgets, MSI-X regions and activation](../../kernel/pci_resources_test.odin), [PCI claims, owner queries, independent grants, local reset checks and late interrupts](../../kernel/pci_claim_test.odin), [PCI topology, limits, boot observations and stale lifetimes](../../kernel/pci_test.odin), [Concurrent requests, pool limits and wait cycles](../../kernel/concurrent_request_test.odin), [Memory object rights and costs](../../kernel/memory_object_test.odin), watched controls, local offer authentication, waitable requests and protected replies, Task rights, interrupted IPC, handoff limits, private page limits and overlap, role admission, wait snapshots, [relative and absolute interrupt waits across tick boundaries](../../kernel/clock_test.odin), deadlines, one-shot alarms, CPU accounting, IPC delivery, ticket lifetime and circular waits, capability transfer and cleanup, lifetime and revocation, readiness, completion records, boot display page bounds, Virtio-GPU range packing, [UEFI memory descriptor layout, stride and type width](../../kernel/memory_map_test.odin) |
| `loader` | [Fragmented backing and rollback on Linux](../../loader/placement_test.odin), [Bounded paths, exact parents and changed media](../../loader/origin_test.odin), [ACPI discovery, checksums, malformed entries, memory-map bounds and repeated handoff attempts](../../loader/acpi_test.odin) with synthetic tables, GOP mode validation: padding, colour orders, addresses above 4 GiB, invalid modes |
| `shared/drivers` | [Coordinator restarts, owner loss, raced replies and retained exits](../../shared/drivers/supervision_test.odin), [Resource plans and fallback modes](../../shared/drivers/resources_test.odin), [shared reset preparation and cleanup](../../shared/drivers/reset_test.odin), [driver matching](../../shared/drivers/match_test.odin), permissions, ordering, revision ranges, capacity, malformed candidates and grant checks |
| `shared/image` | ELF load-region rules, tar names and lengths |
| `shared/catalog` | Index validation, exact lookup and action matching |
| `shared/application` | Whole-package hashing, split headers, invalid load plans and read-only revision checks |
| `shared/protocol` | [Layout supersession and worker loss](../../shared/protocol/layout_work_test.odin), [Frame leases and stale releases](../../shared/protocol/frame_lease_test.odin), Save As requests, input routes, exit acknowledgements, launch encoding limits, grant labels, document roles and offers |
| `shared/gesture` | [Delayed hits, retired layouts and target lifetimes](../../shared/gesture/layout_test.odin), [Click identity, timing, drag thresholds, cancellation and stale events](../../shared/gesture/gesture_test.odin) |
| `shared/render` | [Resize marks and bounds](../../shared/render/resize_test.odin), [Independent grants, cropped layers, validated rendering jobs and exact completion](../../shared/render/job_test.odin), [desktop resource limits and protected operations](../../shared/render/budget_test.odin), [final pixels, damage repair and exact output confirmation](../../shared/render/output_test.odin), [fractional cursor projection and bounds](../../shared/render/cursor_test.odin) |
| `shared/storage` | Wire format, name rules, replacement sequencing, acknowledgement loss and listing page validation |
| `shared/store` | [Lost save receipts](../../shared/store/save_test.odin), [Verified reads, incomplete mount scans and damage containment](../../shared/store/integrity_test.odin), one-time update approval, competing replacements, protected metadata, refusal of ambiguous roots, uninstall authority, reference tracking and interrupted removal, installed selection, live build retention, installation recovery, operation tokens, live references, interrupted cleanup, private seals, storage readback, interrupted sealing, filtered directory pages, revision changes, atomic moves, stale selections, interrupted move recovery, confined parent traversal, consistent ancestry, single-name grants, competing creators, parent replacement, staging cleanup and 26 cut points under three failure models for first saves and replacements |
| `shared/store_v2` | Record encoders and decoders, canonical forms, overflow, promotion |
| `shared/terminal` | Fresh input, text model, wrapping, line editing, clearing the grid, sessions, [content revisions and snapshot recovery](../../shared/terminal/revision_test.odin), flow layout, renderer, queues |
| `shared/shape` | Shaping interface with a test backend |
| `user/shell` | Escaped update names, Save As suggestions, relative and explicit path parsing, command ID parsing, history, draft restoration, quoting, parse and launch diagnostics, help scope, grid width, completion context, ambiguity, suffix preservation and line limits |
| `user/init` | Session start offers, installed image plans, packet offsets and zero-fill, ticket and image size checks, independent deadlines, active waits, exact service instances, exhausted retry budgets and explicit shell and desktop recovery |
| `user/block` | [Layout and partition checks](../../user/block/layout_test.odin), [grant bounds, permissions, sector formats](../../user/block/range_test.odin) and [NVMe command encoding](../../user/block/drives_test.odin) for 64-bit sector and DMA addresses, boundary values and overflow rejection |
| `user/origin` | [Direct boot routes](../../user/origin/main_test.odin), matching copies, incomplete paths and conflicting geometry |
| `user/keyboard` | Bounded ring reads, wraparound, discard, invalid completions, fresh F12 and separate F11 confirmation without a focus link |
| `user/pointer` | [Absolute axes, signed reversals, click ordering and malformed or overflowing reports](../../user/pointer/report_test.odin) |
| `user/files` | Continued editing during saves, line navigation, splitting, joining, clipping, byte preservation and input limits |
| `shared/tiling` | [Settings, split recovery and malformed records](../../shared/tiling/recovery_test.odin), [Visible dividers and collapsed branches](../../shared/tiling/splits_test.odin), [Monocle sizing and rejection](../../shared/tiling/monocle_test.odin), [Shared divider limits](../../shared/tiling/divider_test.odin), [Recursive edits, local collapse, suggestions and undo](../../shared/tiling/splits_test.odin), [Master layouts, grids, size limits and proposal validation](../../shared/tiling/tiling_test.odin) |
| `examples/window-layout` | [Independent layout, monocle selection, built-in settings and recursive replay](../../examples/window-layout/main_test.odin) in the [host preview](../guides/window-layout.md) |
| `user/compositor` | [Checkpoint isolation, fallback and late redraw](../../user/compositor/layout_recovery_test.odin), [Keyboard move, resize, cancellation and direct actions](../../user/compositor/adjust_test.odin), [Minimization, promotion, recursive restore and floating fallback](../../user/compositor/minimize_test.odin), [Maximize, restore, coverage and monocle switching](../../user/compositor/maximize_test.odin), [Switcher scope, shared lifetimes, display loss and deferred reveal](../../user/compositor/switch_scope_test.odin), [Alt+Tab order, cancellation, lost targets and restore](../../user/compositor/switcher_test.odin), [Explicit floating pairs, suspension, unlinking and cancellation](../../user/compositor/divider_test.odin), [Tile order, policy replacement, scaled controls and floating exceptions](../../user/compositor/tiles_test.odin), [Session mode switching, workspace memory and stale proposals](../../user/compositor/layout_mode_test.odin), [Adaptive previews and presentation masks](../../user/compositor/resize_preview_test.odin), [Partial placement, visible pixels, damage and targeting](../../user/compositor/placement_test.odin), [Window lifetime, stalled owners and stale close replies](../../user/compositor/lifetime_test.odin), [Stationary releases, reflow and captured aim](../../user/compositor/pointer_boundary_test.odin), [Move, resize, cancellation and confirmation](../../user/compositor/geometry_test.odin), [Drag continuity, host interruption and game recapture](../../user/compositor/pointer_boundary_test.odin), [mixed queue order, motion compression and overflow](../../user/compositor/event_queue_test.odin), [focus clicks, held motion, pending layouts and scroll permissions](../../user/compositor/targeting_test.odin), [cursor clipping, overlay repair and targeting](../../user/compositor/cursor_test.odin), [retained fronts and row moves](../../user/compositor/bulk_test.odin), [Output ownership and redraw deadlines](../../user/compositor/frame_schedule_test.odin), [selection and display acknowledgement](../../user/compositor/frame_test.odin), armed session shortcuts, Picker handoff, input refresh, stale view acknowledgements, header clipping, caret validation, cancellation while text is paused, Ctrl+C at capacity, command tracking, [Nested job contexts, capacity and recovery](../../tools/test_grid.py#L1177), single-press Tab delivery, [Full and selective pixel comparison](../../user/compositor/damage_test.odin), staging repair, surface retirement, slot reuse, layout validation, frame separation, expiry snapshots, scoped input methods, focus handoffs and cancellation, US keymap, repeat, overflow, layout recovery |
| `user/display` | [Timing feedback](../../user/display/timing_test.odin), fixed paired mode, two-window batches, partial repair, bulk body bounds, PRESENT validation, paired backing ranges, alternating damage, Virtio-GPU command validation, recovery packets and stop transitions |
| `user/exercise` | Object session bindings |

### Paired kernel tests

The paired configuration adds kernel tests for lending memory to readers. The frame reuse cases depend on Linux host mappings. `make test-virtio-grid` runs them before its guest scenarios. To run them alone, create `build/` and use:

```sh
odin test kernel -collection:os=shared -define:GPU_GRID=true -define:ODIN_TEST_THREADS=1 -out:build/bulk-kernel-tests
```

- **[Loans](../../kernel/bulk_test.odin), four tests.** Withdrawal, cancellation, lost readers and owners, and task slot reuse during a live read.
- **[Frame reuse](../../kernel/bulk_reuse_test.odin), five tests, Linux only.** Cancel a 600-page buffer at several points or complete it, then require exactly its frames back, zeroed.
- **[Orphaned reads](../../kernel/bulk_reuse_test.odin), two tests, Linux only.** End an owner while a reader still holds its 600-page buffer, then take every other free frame. Require the reader's bytes to stay intact until it replies late or exits, then exactly the buffer's frames back, zeroed.
- **[Loan capacity](../../kernel/bulk_reuse_test.odin), two tests, Linux only.** Lend a reserved owner's 323-page buffer with one frame too few, then with exactly enough. Require the refusal to change nothing, and a reply or reader exit to return the extra capacity once and restore the living owner's write access.
- **[Reserved orphans](../../kernel/bulk_reuse_test.odin), two tests, Linux only.** End a reserved owner, with its own address space, while a reader still holds its 323-page buffer. Require its whole credit to be available to a replacement at once, without touching the frames still being read, then exactly the buffer's frames back when the reader replies late or exits.
- **[Refused publication](../../kernel/bulk_reuse_test.odin), one test, Linux only.** Inject a conflicting directory entry just before the last step. Require a complete rollback, then a working retry.

These tests replace kernel globals such as the free list, so keep `ODIN_TEST_THREADS=1`. Each Linux-only case maps its own frame pool at an unused host address between 16 and 256 MiB above 4 GiB. If none is free, the case fails and says that it did not run. Page tables here are ordinary host data. The tests check the entries that the kernel writes. They cannot show that a CPU enforces them.

## 16.3 The guest test harness

[`tools/test.py`](../../tools/test.py) boots an image with the Makefile's `QEMU_FLAGS` and talks to COM1 through a pipe:

- `boot(name, image, devices)` starts QEMU, records the transcript to `build/NAME.log` and terminates the VM afterwards.
- `Serial.expect(text)` waits up to 15 seconds for an exact byte sequence.
- `Serial.command(line, expected)` sends a line and compares **everything** printed up to the next prompt, including the shell's own echo of the typed line, against the expected transcript.
- `Serial.quiet()` asserts that nothing more is printed, for example after the shell restart budget is exhausted.
- [`make_image`](../../tools/bundle.py) builds a variant image with any selection of programs, so a scenario can add probes, rename programs or substitute a test build for a boot role.

`make test-q35` runs the harness with `--local-timer`. In the `normal` scenario it then reads the log up to `Zosimos kernel: starting init` and fails at once if `Zosimos kernel: Q35 local timer` is missing. The message [confirms setup only](03-boot.md#310-interrupt-controllers-and-timers). The `events` guest waits for a [25 ms deadline](../../user/events/main.odin) before the host sends input. The harness runs this check before `scheduler` so a missing wakeup is easier to diagnose. The `preemption passed` message and the host’s check of worker output establish overlap. Both [workers](../../user/spin/main.odin) make system calls, so they can switch even with timer interrupts masked. `make test` does not pass the option, because the PC profile uses the PIT.

The 15 guest scenarios in `make test` cover the following cases.

| Scenario | Image | Checks |
|---|---|---|
| `normal` | `zosimos.img` | `help`, `echo` variants, backspace, empty and whitespace lines, unknown commands, a maximum-length line, quoting, guidance for oversized lines and unsupported input, serial response to `clear` |
| `isolation` | Variant with `probe`, `fault`, `spin` and two 255-byte selectors | A 256-byte command with a selector and 127 arguments, the `probe` access checks, exact selector matching, private keys not launchable, argument preservation, signed exit codes from −2⁶³ to 2⁶³ − 1, four fault probes each followed by a working command |
| `events` | `events` as the shell | Wait snapshots, slot reuse, deadline and idle clock checks, WAIT_ANY on input and child exit, delayed writers, a blocking read consuming exactly one byte |
| `scheduler` | Test init, `exercise` as the shell | [Private launch memory](../../kernel/private_test.odin), reserved frame rollback, a full diagnostic log, silent child collection and two pending exits acknowledged exactly once, 255-argument launch, overlap of two busy workers, [oldest-first delivery with three callers](../../user/exercise/order.odin), a reply at handle capacity, 64 child cycles reclaiming frames and handles, structured completion, capability transfer, named grants and partial I/O with a 700-byte write, branch revocation, explicit and silent output, [refused callbacks and output capture](../../kernel/deadlock_test.odin), object session isolation |
| `recovery` | Recovery shell and init | Clean exit, fault and error exit each restart the shell. A surviving worker loses shell output and launches `echo` through an independent grant, including after retry exhaustion. |
| `recovery-capacity-live`, `recovery-capacity-exits` | Recovery shell, init and pressure worker | The worker cannot take the shell slot while holding live or exited children. A new prompt accepts input. |
| `unread-reports` | Console ignoring INIT_LOG | Three shell replacements and independent echo launches succeed while diagnostics remain unread. |
| `crash-loop` | `fault` as the shell | Exactly four `init: shell faulted` lines, then `restarts disabled` and silence |
| `missing-shell` | No shell | Four `shell start failed` lines, then silence |
| `shell-reclaim` | Stress init | Twenty shell lifetimes return the free-frame count to its baseline |
| `fatal-console`, `fatal-init` | `fault` as the role | `essential service failed: console` or `: init` |
| `missing`, `corrupt` | No kernel, flipped bundle bit | `loader: missing or unreadable kernel`, `loader: damaged boot bundle` |

### Workspace and disk selection

These checks cover different points in the [storage path](14-storage.md#148-placement-and-host-tools). An application reading the right document on one boot cannot establish how the launcher would handle a replacement disk.

| Check | What it establishes |
|---|---|
| [Host pairing](../../tools/test_pairing.py) | How the host recognizes an image and handles copied, replaced, restored or interrupted workspaces. It writes a backup over the files in use in four ways and kills a session at each step of its records. |
| [New installations](../../tools/test_provision.py) | How a copy of a kit gets its own identity on the host. It is stopped before every step, stopped again during the recovery, cancelled, given full disks and started by several programs at once. Used, damaged, copied and mixed workspaces must keep the identity they have. It also restores the original boot image and refuses others. A stand-in replaces QEMU, and all but one case use a small kit made by the same builder code. |
| [Several installations](../../tools/test_installations.py) | What a person sees with copies of one ZIP in the packaged desktop. Each has its own documents and its own build of the same app. Disks, backups and boot images are exchanged and put back, a damaged boot image starts from its recovery copy, and a first start is interrupted. |
| [Restored workspaces](../../tools/test_restore.py) | What a person sees after copying a backup of the whole folder over a workspace with newer work, also after a lost session. The removed app and document stay out of reach until the disk is chosen. Then it is used once, asked about again, kept, moved and opened by itself. The same after newer work that was saved for one boot only, and when the copy kept before a wrong restore is put back. A silent start fails these cases. The recorded disk still opens by itself when it returns, and a disk whose record cannot be stored is not used. |
| [Recording](../../tools/test_legacy.py) | Which workspaces made by v0.1.0’s own host tools can be recorded and which look-alikes are refused. It answers at a real terminal, changes files while the question is open and stops the command at each step of its two writes. The tools are an unchanged copy, checked against that release. |
| [Conversion](../../tools/test_convert.py) | What v0.1.0’s own `upgrade` keeps from a disk of the format before it, and that the original never changes. It damages, swaps and removes disks and stops the conversion before each write. Then it types the [published steps](../guides/storage.md#convert-a-workspace-from-before-v010) as they are printed and checks that every kind of unusable disk gets advice that can help. |
| [Moves between disks](../../tools/test_migrate.py) | What the public `migrate` command leaves behind. It is killed, cancelled or given an error before each step, then really run again, also after the switch and during cleanup. Files change meanwhile, leftovers are swapped, disks are full or unknown, and v0.1.0’s own tools leave moves unfinished. The ordinary serial system starts on both sides of the switch. A [desktop journey](../../tools/test_shared.py) edits the moved document beside a running application. Its harness attaches the two disks, because the launcher starts only serial workspaces with several. |
| [Older workspaces](../../tools/test_older.py) | What a person goes through afterwards. Paired, Bochs, grid and three-disk serial workspaces start without their disks, are recorded with the command the launcher printed, and go on with their documents and applications. The older tools then change a disk again. Grid and two-disk serial workspaces from before v0.1.0 are converted first by following the guide. |
| [Extracted workspace](../../tools/test_workspace.py) | How the packaged launcher and guest behave together, including when the launcher or VM is lost in the middle of a save. The harness controls the display and monitor. Deliberate pairing in a fixture is a test operation. |
| [Attached copies](../../tools/test_copies.py) | Which drive the guest accepts when the harness supplies different serials, rearranges disks or adds a newer copy. It also checks that other images and neighboring partitions stay unchanged. |
| [Chosen disks](../../tools/test_choice.py) | What a person sees and what happens after each answer, on Virtio and NVMe and with two copies on one SATA controller. It attaches several disks with the launcher’s own protection and release code. It also delays answers and changes a file at the worst moments. |
| [SATA disks](../../tools/test_sata.py) | The extracted kit with `--controller sata`, from its first start to the automatic one after a disk was kept. Other disks on the same controller include a newer and an older copy, an exact twin and someone else’s disk. It repeats the interruptions of the two rows below on SATA, loses the drive at each stage of a save and ends the VM after Zosimos said goodbye. Extra disks come from the QEMU command. Two recorded disks, one failing, run without the launcher, which attaches only one. |
| [Launcher unlock](../../tools/test_unlock.py) | The launcher’s half alone against a real QEMU without a guest: changed, replaced and unknown files, a frozen, failed or lost VM, reboot and quit. Also when the workspace record moves to a new file, whether it is verified, in doubt or unreadable, and that the disk stays protected if that fails at any step. |
| [Packaged release](../../tools/test_release.py) | The extracted kit from question to restart. It loses the launcher or VM at chosen messages and during a save, reboots, attaches a similar copy on either side and slows the disk down. |
| [Kept disks](../../tools/test_keep.py) | The extracted kit covers a replacement, a disk after a crash and a return to the earlier one. The `confirmation` case checks the launcher's message and the next boot when a host sync fails just before or just after record replacement and the record cannot be read back. Other cases include a processor reset that QEMU reports like a restart, a failing disk and a file swapped during the session. |
| [Shutdown without a disk](../../tools/test_shutdown.py) | Leaving with `shutdown` and `reboot` when a disk is missing, unrecorded or was declined. It works in the second terminal while the question is open, lets jobs and drafts appear, removes the last file or folder, replaces the `@temporary` service with an empty one or breaks it, and fails a healthy drive after the answer. A returned disk must open with its old contents. |

**The v0.1.0 tools.** `tools/v0.1.0-tools.tar.xz` holds five files of that release and records its commit. The tests compare each file with the release’s own Git object. In a clone with the `v0.1.0` tag, this command makes the archive again, byte for byte with the same `xz` version. Never edit it. The [storage guide](../guides/storage.md#convert-a-workspace-from-before-v010) publishes its SHA-256.

```sh
git archive --mtime=2026-12-19T00:00:00Z v0.1.0 tools/bundle.py tools/mvp.py tools/mvp_vm.py tools/storage.py tools/volume.py | xz -9e > v0.1.0-tools.tar.xz
```

Run these scripts from the project root with `QEMU` and `OVMF` exported as the emulator and combined firmware paths. The guest checks use disposable workspaces. The copies test installs a separate compute package. Its partitioned case and the drive diagnostic need `sfdisk` with `--sector-size` support.

```sh
make mvp-image mvp-programs
python3 tools/test_pairing.py
python3 tools/test_provision.py
python3 tools/test_legacy.py
python3 tools/test_convert.py
python3 tools/test_migrate.py
python3 tools/test_older.py paired bochs
python3 tools/test_workspace.py
python3 tools/test_installations.py
python3 tools/test_restore.py
make local-app APP=examples/compute PACKAGE=build/compute.pkg
python3 tools/test_copies.py
python3 tools/test_choice.py
python3 tools/test_unlock.py
python3 tools/test_release.py
python3 tools/test_keep.py
```

The last two scripts each have three more cases that open the launcher’s real windows and are not part of the regression plan. `python3 tools/test_release.py qemu-gtk gtk` checks the keyboard-only fallback and the Zosimos GTK presenter on private off-screen desktops with Weston and Xwayland. The same options work for `test_keep.py` and `test_sata.py`. `python3 tools/test_release.py vulkan` shows its window on your own X11 desktop for a moment, because only a real display has the timing this window requires. It needs KVM and a GPU. These storage checks send keys straight to the VM. For actual GTK window input use `make test-mvp-gtk`. It exercises focus, held modifiers, remap, presenter replacement and cold storage checks on an isolated X desktop.

The separate [drive diagnostic](../../tools/test_drives.py) boots a serial Q35 image. It checks SATA ports, NVMe namespaces and recorded partitions on disposable images. After `make image build/block.elf`, run `python3 tools/test_drives.py` with the same environment. The host writes the partition tables independently of the guest.

### Moving the same installation

`make test-hardware-move` provisions a disposable [paired workspace](../../tools/mvp.py) once. The [test](../../tools/test_hardware_move.py) moves only the boot and data images between fresh directories. Each boot uses a new QEMU process without networking or a serial console.

1. Boot with 2 GiB of RAM and Virtio block storage. Install and run `greet`, save a document and shut down.
2. Boot with 1 GiB, AVX2 disabled, the boot device relocated and the same data presented through NVMe. Read the document, run the installed app and save a new revision.
3. Return to the first configuration, read the second revision, run the app and save again.

The harness checks the VM configuration, screen contents and guest shutdown, then verifies the boot image, volume and document identities, exact bytes and application registration offline. Both configurations retain the same data slot, display and keyboard. This exercises [part of HW-16](../design/hardware-profiles.md#moving-an-installation). The harness [supplies the recorded drive serial](../../tools/test.py) directly. This isolates guest behavior across controllers. The [workspace check](#workspace-and-disk-selection) covers host file recognition. Both RAM sizes fit below 4 GiB, so this move does not test [high memory](04-memory.md#41-physical-memory), a combined boot and data disk or physical hardware.

`make test-hardware-move-matrix` repeats the checks over seven cold boots of one new installation. It changes one thing from the first configuration, then returns to that configuration before the next change. Use it to find which change breaks a move, or whether undoing it does.

| Boot | RAM | AVX2 | Data controller |
|---|---|---|---|
| 1, 3, 5, 7 | 2 GiB | On | Virtio block |
| 2 | 1 GiB | On | Virtio block |
| 4 | 2 GiB | Off | Virtio block |
| 6 | 2 GiB | On | NVMe |

Only the first boot installs `greet`. Each boot saves a different note for the next one to read. The harness prints both ends of each move before starting QEMU. Boot 4 of 7, for example, is `matrix-3-a -> matrix-4-cpu`. Logs and screen captures use the second name. The boot drive arguments never change, so only `make test-hardware-move` covers a relocated boot device. The limits above still apply. Neither command shows that the guest executes AVX2 instructions or uses high memory, and neither replaces a device while the guest is running.

## 16.4 Storage scenarios

Run `make test-block` to check [grant validation](../../user/block/range_test.odin) and [NVMe command encoding](../../user/block/drives.odin) without a VM. The tests cross the 2 TiB boundary for 512-byte sectors and the 16 TiB boundary for 4 KiB sectors. The [guest capacity limit](10-devices-and-drivers.md#1010-block-drivers) still applies.

[`tools/test_storage.py`](../../tools/test_storage.py) provisions disposable data images under `build/` and checks the guest's replies and the images from the host.

| Scenario | Checks |
|---|---|
| `directory-restart` | Lost RAM grants stay closed after a provider restart and path reuse. Explicit reselection restores access. |
| `ram-fs` | Navigation, aliases, read-only parents, workspaces with different `@project` grants, traversal rejection, editor save, copy, rename, cleanup |
| `far-2T-*`, `far-16T-*` | A save that crosses 2 TiB and 16 TiB on Virtio, SATA with 4 KiB physical sectors, and NVMe with 512-byte and 4 KiB sectors. The [sparse medium](../../tools/sparse_disk.py) shows every area ever written, so a truncated address or a write beside the approved range fails. |
| `virtio-write`, `virtio-reopen` | Real reads, writes and flushes. An 8,449-byte binary pattern copied in the guest survives termination and reboot. |
| `sata-write`, `sata-reopen`, `ssd-write`, `ssd-reopen` | The same on AHCI HDD and SSD |
| `mixed-write`, `mixed-reopen` | Three drives, a 2 MiB binary and a source tree copied from NVMe to HDD and compared on the host, preference reversal and device reordering |
| `fsprobe` | A delegated read-only document cannot reach siblings or devices. 24 sessions are filled, released and reopened. Scoped withdrawal closes ancestor grants and path cursors. A forged move destination with a matching method and reply kind fails. Temporary provider fault recovery. |
| `lost-reply` | A provider faults after durable publication. A fresh client reopens by ID and checks revision, token and contents. The test driver drops a completion and resets the device. |
| `range-virtio`, `range-sata`, `range-nvme`, `range-nvme-4k` | Reject malformed and out-of-range requests, write and read the final authorized block, save and verify a document and check the entire prefix, suffix and boot image. The Virtio case loses a read completion. |
| `range-capacity`, `range-overrun`, `range-stale` | Refuse a wrong medium size, a range extending past the medium or a stale lifetime. Verify an unchanged disk and a usable temporary provider. |
| `range-readonly` | Refuse direct writes and flushes, report a read-only grant, reject a save, reread the existing document and compare the whole disk. |
| `missing-volume` | Unrelated collections stay available |
| `damaged` | Corrupted document bytes deny reads and all writes on that volume while a healthy sibling stays readable |
| `migrated` | Boot after an offline move of a large collection and a repeated command |

## 16.5 Display and graphical scenarios

[`tools/test_display.py`](../../tools/test_display.py) uses the QEMU monitor (QMP) to capture the screen and compare pixels.

| Scenario | Checks |
|---|---|
| `display-1920x1080`, `display-3440x1440` | Console mirroring matches the expected glyph pixels. Ordinary programs get no layout and cannot attach or write the display. |
| `display-serial` | The normal image without a keyboard falls back to the mirrored serial shell. |
| `gpu-1080`, `gpu-isolation`, `gpu-absent`, `gpu-oversize` | The Virtio-GPU path matches the boot framebuffer pixel for pixel, denies access, and fails safely without a device or with a mode too large for the backing. |
| `display-missing`, `display-fault`, `display-recover` | Serial keeps working without a display service, after a fault, and through replacement during command entry with a full repaint and an exhausted budget. |
| `display-scene` | The two-window compositor recovery experiment. |
| `display-terminal` | The grid and flow terminal diagnostic. |
| `display-wrong-slot`, `display-headless`, `display-ramfb`, `display-virtio` | No grant for unsupported devices or slots. The shell works regardless. |

[`tools/test_grid.py`](../../tools/test_grid.py) boots the normal image with `-serial none` and drives it with QMP key events. The `grid` scenario covers startup focus, `echo`, a volatile save, view replacement in the middle of a command, rejection of private role names, Home, Delete, End and Backspace editing, the editor, a nested workspace and an insertion across a soft wrap. The `grid-recovery` scenario uses a faulting view and the recovery shell to check view replacement, shell replacement and an output-only command's denials. Both scenarios include [M2 checks](../../tools/test_grid.py#L359). The normal boot exercises held keys and the recovery boot tests focus changes and overflow with the reader paused.

The [paged completion test](../../tools/test_grid.py#L774) checks ambiguity across multiple pages, repeated misses, suffix preservation and listing through the last entry.

The [document action test](../../tools/test_grid.py#L2667) runs an independent reader. The [persistent grid tests](../../tools/test_grid.py#L1599) exercise saving and reopening through two terminals, missing drives and retry after a full disk. [`grid-directory`](../../tools/test_grid.py#L1795) covers rename and reuse across terminals, completion, transfers and recovery from deletion. [`grid-move`](../../tools/test_grid.py#L2509) moves an open document on a full volume. Two move fault cases and their cold boots cover interrupted publication. `grid-document-edits` checks byte preservation, unsupported files, discard, concurrent saves and reload. [Two QEMU block fault types](../../tools/test_grid.py#L2593) exercise failed publication and cold restart for both replacements and [first saves](../../tools/test_grid.py#L2419). [`grid-save-as` and `grid-workspace-save-as`](../../tools/test_grid.py#L1871) cover lost access, keyboard handoff, cancellation and workspace authority. [`grid-live-save`, `grid-live-copy`, `grid-save-stop` and `grid-live-save-fault`](../../tools/test_grid.py#L1975) exercise typing during delayed publication, stopping before and after commit acceptance and recovering a newer draft after an uncertain result. The serial harness also checks [editor limits](../../tools/test_storage.py) and Save As.

[Lost replies](../../tools/test_grid.py#L2375) exercise continued typing during automatic recovery and a scoped editor with no fresh root. [Guest power](../../tools/test_grid.py#L2286) covers a busy editor in a second window, a reboot in one VM, durable and volatile data, guest shutdown, [a read-only data grant](../../tools/test_grid.py#L3107), failed flush and a late reply while an independent command completes.

The [command output test](../../tools/test_grid.py#L1249) verifies that a surviving helper can no longer finish the parent’s line. The [history test](../../tools/test_grid.py#L887) compares recalled commands and draft carets against expected pixels.

The [completion test](../../tools/test_grid.py#L802) uses Tab on the normal image. It checks command and help visibility, names with spaces, aliases, common prefixes, the caret and a restricted workspace.

The [foreground tests](../../tools/test_grid.py) send a complete command in the same batch as the Enter that changes readers. They check the editor, its line limit, nested workspaces, a held key across exit, and type-ahead for output-only commands. The recovery boot checks failed launch, revoked grants and deliberate reactivation after a shell or interactive application fault.

[`grid-clear`](../../tools/test_grid.py#L950) checks the top-left prompt, earlier history, queued commands, workspace state and an unaffected sibling. [`grid-errors`](../../tools/test_grid.py#L933) corrects an unfinished command and checks guidance for lookup errors. The recovery and capacity images exercise revoked clear handles, failed launches and refocus instructions.

The [nested job scenario](../../tools/test_grid.py#L1177) checks a live editor through view replacement, three shells’ histories and directories, and queued commands during output-only launches. The recovery and output tests check abandoned branches, revoked handles after reuse and a surviving helper.

The [process control tests](../../tools/test_grid.py#L1103) stop a CPU-bound program and a blocked one, reject stale and unauthorized stops, and interrupt editors independently with two live drafts. The [draft checks](../../tools/test_grid.py#L2069) exercise editor and parent faults, a closed window, workspace replacement, a full document, interrupted publication and power refusal. They verify the recovered text and caret on screen and compare saved copies with the original on disk.

The [two-shell scenarios](../../tools/test_grid.py#L562) run on the normal image (`grid-sessions`), fault each shell (`grid-shells`), and stall one reader before exhausting one shell’s retries (`grid-independent`). [Manual shell recovery](../../tools/test_lifecycle.py#L352) checks stopped and selected headers, stale input, draft isolation, both power guards, repeated failure, Save As and shutdown. A second case forces desktop takeover under task pressure, aborts a launch after output delegation and retries only on a fresh gesture. A third stops both shells, replaces the input service and retries each shell independently. [Desktop recovery](../../tools/test_grid.py#L698) runs a command during supervisor loss (`grid-desktop`) and replaces the supervisor three times with ordinary task slots full (`grid-capacity`).

[`grid-view-budget` and `grid-background-failure`](../../tools/test_grid.py#L1287) exhaust retries, check every recovery-panel pixel, submit preserved commands and verify that failed startup, desktop loss and compositor replacement preserve independent budgets.

[`grid-focus`](../../tools/test_grid.py#L1472) holds a switch open while the selected view publishes an unrelated frame. It sends early Enter and repeats the switch with a view exit, a compositor fault and an input service fault. It checks both drafts and fresh input after recovery.

[`grid-stalled-view`](../../tools/test_grid.py#L1407) sleeps in the right renderer after activation and during a tagged presentation. It checks both switches, early input, a late reply, close and queued reopen, including a change of selection while the previous renderer still owns its task slot.

[`grid-services`](../../tools/test_grid.py#L1513) interrupts a paint, faults the input service and traps the desktop before and after acknowledgement. The `grid-rollback` variant in `make test-lifecycle` also holds all unreserved frames and interrupts construction inside the second private page table. The diagnostic kernel verifies the released tables and frames. Each replacement checks its private pages before painting. A paused reader rejects delayed input. The desktop also closes and reopens the editor mid-edit. The editor saves the interrupted draft for the other terminal to read. [`grid-service-capacity`](../../tools/test_grid.py#L2758) replaces the input service three times and the compositor once with ordinary task slots full. [`grid-wrapped`](../../tools/test_grid.py#L2951) compares complete frames after replacing views and compositors with 256-byte commands in both windows.

[`grid-command-capacity` and `grid-refused-creation`](../../tools/test_grid.py#L2693) fill the ordinary task pool. Run two editors, restart input and composition, stop one command and reuse its slot. Check that refusing a larger file utility leaves new names absent.

The [lifecycle harness](../../tools/test_lifecycle.py) also covers the following graphical failures.

- [Six restart-limit runs](../../tools/test_lifecycle.py#L91) exhaust input, compositor and desktop recovery. Compare the full warning, ignore a held key and blind input, then retry with a fresh F12 press and release. Test revoked grants, aborted reconstruction and independent automatic allowances. Driver loss has no retry.
- [`grid-desktop-rescue`](../../tools/test_lifecycle.py#L647) preserves a live editor and a second terminal’s retained draft. Verify the refocused image, save both documents, check shutdown refusal until recovery and inspect both files offline.
- [`grid-session-loss` and `grid-session-jobs`](../../tools/test_lifecycle.py#L749) stop a session during a clear or editor cancellation. Check the panel pixels, reject blind input, run the sibling command, replace shared services, save the surviving draft and recover one slot after losing both.
- `grid-wait-pressure` retains ordinary workers and then uncollected exits in another process across two shell faults. Require workspace refusal, deliberate focus, a fresh protected command and collection of every original wait exactly once. Refill the same number of slots and verify ordinary launches resume.
- `grid-app-crash` installs an external package, removes the source and faults the command three times beside a live draft. Check saved bytes, draft publication, a clean job list, launch before and after a guest reboot, uninstall, shutdown and offline reclamation.
- `grid-provider-limit` exhausts the temporary provider, checks that an unresolved draft blocks reboot, then discards it and reboots the guest. Verify a saved document and a fresh temporary provider. `grid-provider-limit-flush` injects a real flush error after retirement, checks refusal and retries shutdown. `grid-provider-limit-disk` exhausts the persistent provider and requires refusal of both power commands.

[Window lifetime checks](../../tools/test_grid.py#L2820) compare both drafts through third-window refusal, close, empty desktop and reopening (`grid-close`). They verify automatic focus on either survivor, repeated ] taps with one Ctrl press, and a literal ] after release. `grid-close-capacity` checks stale grants, unfinished staging, input cancellation and repeated reuse with no ordinary task slots left. `grid-desktop` also kills the supervisor during a close.

The [`grid-status` diagnostic](../../tools/test_grid.py#L525) uses the normal shell. With Enter queued in the terminal it stages a newer interruption during a status read, two focus changes, and status closure with ready text and expiry. An independent reader checks readiness, access denials and shortcuts under load before offering fresh grants. The harness checks that each draft survives and each completed command runs once.

The [`grid-release` scenario](../../tools/test_grid.py#L458) delays the input service after a Backspace press. It releases Shift and Backspace in both orders before the service handles expiry. The draft and submitted command must reflect one deletion.

The [`grid-repeat` scenario](../../tools/test_grid.py#L483) uses the normal input service and terminal. The diagnostic shell runs `test-grid-repeat` and times deliveries of `a` and Backspace through its existing grant. The first pair of holds receives ordinary presses and releases. The second pair also receives simulated device repeats. The harness reads the timing rows from the screen, checks that a held shortcut fires once and verifies that Backspace stops editing after focus changes. The host tests check the exact scheduling boundaries independently of QEMU delivery jitter.

The [verified read scenarios](../../tools/test_grid.py#L3037) inject faults in the provider's copy of a data block after mount. `grid-read-retry` checks the corrected number on screen, rejects a partial copy and checks a healthy sibling. `grid-read-retry-reboot` verifies the saved value with the normal provider. `grid-read-draft` detects corruption in a second terminal and uses Save As to rescue the first terminal's draft after a failed reload.

The [`grid-routing` scenario](../../tools/test_grid.py#L2981) checks both full-size windows after edits and Ctrl+], Alt+Tab and Alt+Shift+Tab switches. It holds Alt while typing a key, cancels with Escape, reverses direction and commits on release. Neither editor should receive the intercepted keys. The two-editor routing image uses keyboard selection by window identity after an initial point selection. The ordinary paired desktop retains Ctrl+]. A [layout recovery exercise](../../user/compositor/layout_recovery_probe.odin) swaps numeric names in a fresh scene and recovers the preferred split on a wider work area. It can stage one responsive client before the second client or layout provider responds. The [keyboard adjustment exercise](../../user/compositor/adjust_probe.odin) uses synthetic shortcuts in a private scene to cancel an outline resize while a client is unready, drain captured releases and request a move without a new image. A [minimize exercise](../../user/compositor/minimize_probe.odin) uses the two editor identities with private bindings. It checks input withdrawal before reflow and uses simulated display replies to gate selection of a restored tile. A [maximize exercise](../../user/compositor/maximize_probe.odin) reuses the two identities with simulated images and presentation replies. It restores the original split without a fresh image from the unchanged peer and checks that selection waits for presentation. A separate [workspace exercise](../../user/compositor/switch_scope_probe.odin) uses the two live identities with simulated display membership. Removing a display cancels a lost highlight. An explicit all-workspaces choice must wait for the target workspace to be shown before selection. On each switch the desktop tries to open a third window and requires `NO_SPACE`. It holds each key in the service until the other process has tried to read it with the current generation. The host checks the text and event count in both windows, including the unchanged draft.

The [routing fixture](../../user/compositor/routing_probe.odin) also uses a synthetic content press for the point selection. The scene holds it through the tagged display acknowledgement and keyboard activation. With a simulated pointer permission it verifies that the original release is consumed and a fresh press and release are eligible for delivery. It then queues a synthetic Shift press, a drag into the other window and back, and a Shift release. A partial read preserves the first crossing and the modifier state at each action. The [viewport check](../../user/compositor/pointer_boundary.odin) simulates verified exit and return during a drag. It withholds outside positions. A subsequent unverified exit cancels a drag during the batch. The buffered movement and late button release become invalid while the Shift release remains readable. The scene calls the [gesture library](../../shared/gesture/gesture.odin) with synthetic event times and settings. A synthetic resize on a copy of the same scene accepts a still-useful size one sample behind the pointer. Escape during a submitted switch lets the fixture reconcile its simulated confirmation and restore the original bounds through a second transaction. The preview leaves the old hit region intact. During a simulated switch, an unchanged point remains targetable only if its interaction layout also agrees. A [synthetic selection](../../user/compositor/reflow_probe.odin) resolves a copied press against its confirmed layout after text wraps and keeps the anchor through a second reflow. The [close exercise](../../user/compositor/lifetime_probe.odin) uses a synthetic owner to reject closure after a newer edit. A later accepted close revokes captured input and pending activation while an old read and a display acknowledgement drain. The [placement exercise](../../user/compositor/placement_probe.odin) parks and retrieves a window in a separate scene, suppresses a disputed press and pans to the final pixel after a simulated output shrink. The [resize exercise](../../user/compositor/resize_preview_probe.odin) draws retained pixels, reverses the drag and rejects a resize, withholding disputed presses until the replacement image is confirmed. The [mode exercise](../../user/compositor/layout_mode_probe.odin) runs a private scene with both [master and stack](../../shared/tiling/builtin.odin) and an [explicit split](../../shared/tiling/splits.odin) and requests a return to floating while the first display reply is outstanding. The [divider exercise](../../user/compositor/divider_probe.odin) checks that adjacent windows stay independent until linked, draws an outline with a partner stalled, cancels and retries, then confirms both placements together. These checks exercise the focus boundary without a live pointer client. [Host tests](../../user/compositor/targeting_test.odin) cover overlapping and moving surfaces, role changes, stale routes and inactive scroll regions.

The [boundary host tests](../../user/compositor/pointer_boundary_test.odin) change the press, window, generation and mapping at each crossing. They also check an outside release, independent revocation, focus loss, unmap, disconnect, service replacement, held buttons on return and explicit game recapture. These are policy tests. Interactive host window checks still cover the keyboard only.

The [mixed queue host tests](../../user/compositor/event_queue_test.odin) compare 8,000 synthetic relative samples with the uncombined aim at a shot and at the end of a turn. They also check borrowing in either arrival order, protected transition space, reuse after cancellation, motion reversals, age across combinations, mapping boundaries, sequence exhaustion and modifier-dependent cancellation. The routing guest fills the reader with interleaved key and wheel events. One more wheel event cancels the pointer and all 48 keys remain readable in order. The sample count does not measure a device polling rate.

The three [contention scenarios](../../tools/test_contention.py) run last. Use `make test-contention` to run them separately from the rest of the grid tests. With COM1 removed, QMP supplies the key events, checks the screen and reads the fixed test buffer from the diagnostic kernel while the VM is stopped. `nm -S` locates the buffer. The test keeps `build/schedule-*.bin` and prints timing summaries. It compares the same focus changes when idle and with two busy workers. The 60-second limit for each loaded pixel comparison is a test timeout.

The contention guest exposes one Q35 CPU. Each [worker](../../user/contention/main.odin) finishes a batch of computation before polling its stop signal. The diagnostic counts successful zero-time relative polls separately from absolute deadline checks. Both workers must finish batches during each loaded interval, including focus loss and return. The trace records time from the shared start deadline to the first batch and the longest gap between successive batches through the final stop poll. Gaps include computation and time spent off CPU. A worker that never finishes another batch fails the progress or completion check.

For keyboard repeat deadlines the harness reports sample count, median, nearest-rank p95 and maximum delay to observation, from observation to dispatch, and across both stages. For synchronous scene calls it separates time blocked waiting for the call to finish from time ready to resume. These totals are recorded on resumption. QMP pixel checks include host input injection and screenshot polling. TCG verifies behavior only.

In the second boot a [test provider](../../user/contention/main.odin) lets the [shell](../../user/shell/recovery.odin) withdraw a queued request, then accepts a second request and withholds its reply. Two workers compute while the other terminal launches `echo` and returns to its prompt. The shell dismisses the wait, shows the uncertain outcome, then releases the provider only after the host checks the screen. The provider must observe rejection of its late reply. Run `make test-contention LONG_STALL=1` to add a 30-second hold and a separate worker progress check before the independent command. The fixture performs no storage writes.

The third boot runs a [bundled layout exercise](../../user/shell/layout_probe.odin). A test relay holds a RAM file commit while a [separate worker](../../user/contention/layout.odin) computes row counts for one ASCII line. Type an edit, supersede a delayed result, replace an intermediate width, fault the worker and collect its exit. The shell gives a replacement worker a fresh endpoint and checks its result while the save is still outstanding. The harness checks the edited draft on screen and independently reads the original snapshot through the file command. The widths are scripted. This checks the worker protocol independently of graphical resizing.

### Virtual pointer

Run `make test-pointer` for [headless Q35 checks](../../tools/test_pointer.py) with the ordinary kernel and diagnostic init. The keyboard stays at `00:09.0`. A separate process drives a tablet or mouse at `00:0b.0`. Init reserves the [observer](../../user/pointer/observer.odin) before admitting the optional driver. The observer receives COM1 and scoped read and readiness grants. Init verifies that neither input slot grants a storage exchange page.

QMP interleaves keyboard input with absolute corners, signed movement beyond the screen width, reversals and primary button changes across ring wrap. The host checks position, aim at press, press count and held state. In absolute mode the guest also projects the current and press positions onto a 1920 × 1080 test output. The host independently checks both pixels, including a press and reversal across the midpoint in a single report. Relative aim remains unconstrained. Other boots omit the pointer, exhaust ordinary factory capacity, stall either driver after accepting a read or fault the pointer driver. Check for continued input from the surviving source and rejection of a late reply.

Five boots also grant the observer access to the boot display. The [aiming diagnostic](../../user/pointer/aim_display.odin) draws a teal crosshair, white while held, and an orange shot marker. Only the displayed relative coordinates wrap. After the observer acknowledges the last fill, the host compares every RGB pixel of a 1920 × 1080 QMP screen dump to a fresh reference. The tablet and mouse follow the same path through a shot, reversal, release and opposite corners. The mouse continues through multiple turns and crosses its own shot. The failure boots check that a held shot and crosshair disappear on timeout or driver death.

The [host mapping tests](../../shared/render/cursor_test.odin) in `make test` sweep the tablet range at 100%, 125%, 150% and 200%. The [offscreen compositor tests](../../user/compositor/cursor_test.odin) check the arrow and a centered hotspot against two adjacent surfaces, clip at the corners and restore changed pixels under the old cursor.

See `build/pointer-*.log` and `build/display-pointer-*.ppm.gz`. The observer can keep one read pending per driver. The harness waits for a fault fixture to confirm acceptance, then checks Escape down and up during a pointer stall and movement during a keyboard stall, before the affected 100 ms watchdog expires. A separate boot overlaps both accepted reads, checks both cancellations and rejects a late pointer reply. Screen dumps check completed fills only. See [the paired desktop](#testing-the-interactive-vulkan-window) for live cursor and focus checks. The observer does not measure desktop latency.

### Persistent paired display

Run `make test-mvp-paired` for the [persistent paired guest](../guides/getting-started.md#choose-a-window). The default is headless TCG. Use `make test-mvp-paired ACCEL=kvm MVP_WINDOW=1` for two graphical GTK acceptance runs with host GL off. The [harness](../../tools/test_mvp.py) checks interrupted provisioning, workspace reuse, refusal of a missing disk and rejection of a different display profile without changing either image. Each acceptance run uses a fresh extraction and checks all 16 steps, including guest reboot at 1920 × 1080.

The [fault checks](../../tools/test_paired_mvp.py) run headlessly on the requested accelerator. They substitute test programs on disposable boot images. The archive excludes those programs. The lost completion test requires the QEMU trace event `virtio_gpu_cmd_get_display_info` and uses COM1 to observe driver attachment and loss. All input goes through the Virtio keyboard.

- Delay staging, switching and focus acknowledgement during typing and layout changes. Compare old pixels, restored drafts, a durable cross-terminal read and the offline disk.
- During dense scrolling, hide a flush completion after the device receives the command. Observe disk writes and a disk flush during the stall, then verify a single reset, the durable save and both terminal images.
- Hide the next focus flush completion. Attempt a write before acknowledgement and after detach. Check that neither takes effect, inspect the disk and boot the original image on that disk to verify the save and repeat the write with live input.

These tests cover functional behavior. A QEMU screenshot can show an unacknowledged focus cue. It cannot establish physical presentation or [visible cadence](../design/decisions.md#089--verify-presentation-by-displayed-content).

### Installed application workload

Use [scrollbench](../../examples/scrollbench/main.odin) to exercise the [persistent paired guest](#persistent-paired-display) with an ordinary [local application](../guides/local-applications.md). Both targets reuse `build/zosimos-mvp.zip` and build it only if missing. To select a new candidate explicitly run `make mvp-image` first. The [harness](../../tools/mvp_cadence.py) creates a fresh extraction for each run. It checks the paired profile and launcher, imports the package into Downloads and types the install command. The application gets only `os.output`. Neither the program nor any timing hooks enter the boot image.

| Command | Exercise |
|---|---|
| `make test-mvp-cadence` | Test deadline arithmetic and analysis, then drive two four-second cycles with a 59.970 Hz producer on headless TCG. Add `ACCEL=kvm` for KVM. |
| `make measure-mvp-cadence` | Run four seconds at 60 Hz with the unscaled GTK window, host GL off and X11 sampling. Leave the window visible and the keyboard idle. |
| `make measure-mvp-cadence MVP_SAMPLE=0` | Run the same graphical workload without the X11 probe. Use this for external capture or a comparison of observation costs. |

For longer graphical runs add `MVP_CADENCE_FLAGS="--seconds 600 --millihertz 60000"`. Choose 4 through 600 seconds in multiples of four. Use the measured target rate in millihertz, for example `59970` for 59.970 Hz. The producer accepts 50000 through 144000. These settings control the offered load. They leave the monitor and QEMU clocks alone. Sampling needs the [X11 setup](#measuring-presentation) with GTK only. A window that becomes unavailable can interrupt capture. Exclude incomplete runs.

The right terminal fills seven numbered lines and waits two seconds. It uses absolute deadlines measured from one epoch and skips expired slots. Each completed line gets a consecutive ID. An `x` after the number means the application began at least 1 ms after the scheduled start for that slot. The left terminal alternates typing and erasing a character twelve times per cycle and saves a new revision of `note`. The harness compares both final grids, shuts down, verifies the volume, installed digest, final revision and file bytes, and checks that the boot image stayed unchanged.

Inspect `build/installed-*.json` and the matching `.window` file for sampled runs. Repeating the same configuration replaces its output. The report includes the boot image and package hashes.

- `producer` counts scheduled slots, successful writes, skipped slots, late starts and writes that crossed the next slot boundary. The maximum wake delay includes skipped slots. Write time includes line construction and output backpressure. It ends when the terminal accepts the text.
- `window` counts the newest ID on each consistent seven-row strip. An ID that appears later in an older row can recover its start flag. It cannot establish that the update was seen as the newest row. Compare `unobserved_write_ids`, `unobserved_late_ids` and `unknown_timing_ids`. The harness rejects contradictory flags. A missed sample alone cannot identify a dropped frame.
- Key timing runs from host injection to the first matching sampled cell. Idle CPU uses one second before launching the command. Active CPU covers the host's expected stream with 100 ms on either side. Percentages refer to one core per named process and exclude the desktop compositor and X server.

Use the [instrumented diagnostic](#measuring-presentation) to investigate the guest stages separately. [MVP software qualification](../design/decisions.md#089--verify-presentation-by-displayed-content) matches each numbered update to the interactive window and checks key latency, recovery and progress under load. A successful workload run leaves `physical_verified` false.

### Measuring presentation

Use `make test-cadence` to exercise the [measurement harness](../../tools/cadence.py) headlessly. Use `make measure-cadence` for two visible QEMU runs, GTK followed by SDL. The graphical measurement needs a Linux X11 desktop with room for a 1920 × 1080 window at native scale, a C compiler, libxcb and libxcb-present development files, both QEMU frontends and `nm`. Leave the test window unobscured and avoid typing into it. The harness requests floating placement for SDL to avoid a tiled size that can exceed the test GPU allocation. It changes no monitor settings. Select a single frontend with `CADENCE_FRONTENDS=gtk` or `CADENCE_FRONTENDS=sdl`. Use `CADENCE_FLAGS=--long` for ten minutes per frontend.

The [performance profile](../design/decisions.md#091--qualify-graphical-performance-on-kvm) uses KVM with the host CPU model. This is the default for `make measure-cadence`. Use `make measure-cadence ACCEL=tcg` for a software comparison. The functional targets `test-mvp`, `test-mvp-paired`, `test-virtio-grid` and `test-cadence` default to TCG with the max CPU model. Add `ACCEL=kvm` to run those checks on KVM. The harness checks the active accelerator through QMP and rejects a mismatch. KVM reports use the prefix `cadence-kvm-`. The JSON records the requested CPU model and QMP's KVM status.

Use `make measure-cadence CADENCE_FRONTENDS=gtk CADENCE_FLAGS=--compare` for four fresh boots in order of immediate, paced, paced and immediate submission. Use `CADENCE_FLAGS=--paced` for just the [output pacing experiment](11-graphics-and-display.md#scheduling). The paced image adds `OUTPUT_PACE_HZ=60` only to the scene. Both images use the same kernel, display service, view and shell. All interactive launchers retain immediate submission.

The measurement image has volatile storage. After a one-second idle sample the [test shell](../../user/shell/recovery.odin) fills seven numbered rows and offers 60 new lines per second for four seconds by default. The host types and erases a character in the other window. It checks both final grids independently. The measurement kernel holds up to 120,000 records. The host stops the VM once the stream ends and reads the log with QMP. This trace and its private operation are absent from the normal kernel.

The scene and renderer record the same right-hand sequence. The renderer associates it with a line number. The report separates snapshot acquisition and decoding, raster work, queue delay, copying into the retained front, staging, time before commit and commit. The analyzer joins the records independently of which task runs first. It measures snapshot start through renderer return (`through_release`) and through device acknowledgement (`through_ack`) independently. Only the latter counts toward the guest budget and includes any hold. The stages include scheduling delays. The commit spans the guest's fenced device operations. A skipped line number means a newer snapshot superseded an update. A repeated number can be a fresh caret or prompt.

Paced filenames include `-paced` before the frontend. For the first occurrence of each measured ID, `holds` counts requested waits and `interrupted` counts early wakeups. Compare `requested_ms` against elapsed time from staging to the marker immediately before submission (`held_ms`) for these waits. The `submit_error_ms` and `ack_error_ms` distributions give the absolute deviation of successive intervals from one nominal 60 Hz period. A missing update can lengthen these intervals. The trace stores the ID, snapshot start, draw start, ready, received, retained, staged, pre-submit, acknowledgement, renderer return, requested deadline (zero for immediate) and early wake flag.

The [X11 observer](../../tools/observe_window.c) checks the test VM's process ID and the seven warm-up lines, then samples only the number column and one typing cell. It reports inconsistent rows, unrecognized glyphs, sampling gaps and any X Present completion events. Measurement can perturb the workload. An ID absent from the samples may have been displayed between reads. Injection to a matching window sample excludes the physical keyboard and monitor. The two clocks are joined by content, never by subtracting guest time from host time.

Inspect `build/cadence-<frontend>-<trial>.json` for timings in milliseconds, guest timestamps and key injections in nanoseconds, and `.window` for raw host observations. Percentiles use nearest rank. PASS means the guest finished the workload with the expected final pixels. Read the counters separately. Both reports measure the time between distinct updates as `change_interval_ms`. The guest uses the first matching acknowledgement for each ID. The window uses the first matching sample. A gap above 25 ms is a diagnostic outlier. A fast update can follow a long gap. Neither that threshold nor a successful run certifies [visible 60 Hz](../design/decisions.md#089--verify-presentation-by-displayed-content).

### Tracing host delivery

Use `make measure-host` to trace one four-second GTK workload. Use the unscaled X11 setup above with a dynamically linked GTK 3 and Cairo QEMU build, the three Virtio trace events in the [analyzer](../../tools/host_delivery.py), GTK 3 development files and `pkg-config`. The harness uses KVM by default and immediate submission. The [probe](../../tools/observe_gtk.c) runs inside the test QEMU process through a per-process `LD_PRELOAD`. It reads only the number strip and typed cell of matching 1920 × 1080 images. It records decoded values and timing, never screenshots. The release kit and ordinary launchers do not load it.

| Command | Observations |
|---|---|
| `make measure-host` | QEMU and GTK trace plus X11 samples |
| `make measure-host HOST_MODE=trace` | QEMU and GTK trace without X11 polling |
| `make measure-host HOST_MODE=compare` | Window only, both, trace only, neither, then the reverse order in fresh VMs |

All modes keep guest markers and verify final pixels. The comparison records QEMU and, where enabled, sampler CPU as percentages of one core over the active interval with 100 ms on either side. The desktop compositor and X server are outside those process totals. Match the `.json`, `.log` and optional `.window` files under `build/cadence-kvm-host-<mode>-gtk-<trial>`. The harness enables command events only around the stream and rejects more than 2,048 probe markers, logs above 1 MiB and malformed command sequences.

Each transfer must target the alternate resource. A matching scanout switch and flush must surround one new image marker (`Z S`). Large redraw requests (`Z Q`) report the GTK frame counter and estimated interval in microseconds. Paint markers (`Z P`) describe a Cairo source and whether the clip covers the sampled content. More than one switch can carry the same number during editing. A paint may happen before the flush. The analyzer matches content independently of command counts.

Read `replaced_before_paint` for IDs superseded before a matching paint, `replaced_after_request` for the subset with a redraw request, and `replaced_in_same_gtk_frame` for cases where the next distinct ID was also requested under the same frame counter. `painted_without_sample` means a matching draw lacked an X11 sample. It is unavailable without the sampler. Ambiguous or contradictory evidence goes to `unknown_ids`. These observations establish neither complete scanout nor physical input latency. See [ADR 093](../design/decisions.md#093--trace-host-delivery-by-content).

### Tracing the installed workload

Run `make measure-mvp-host` to combine the [installed workload](#installed-application-workload) with [host tracing](#tracing-host-delivery). This uses the same disposable paired kit and application. The guest has no diagnostic markers. Keep the window uncovered at native scale. A mapped window can still be obscured.

| Setting | Observers |
|---|---|
| `HOST_MODE=both` (default) | QEMU and GTK trace plus X11 samples |
| `HOST_MODE=trace` | QEMU and GTK trace alone |
| `HOST_MODE=window` | X11 samples alone |
| `HOST_MODE=neither` | Producer receipt, final grids, disk checks and process CPU only |
| `HOST_MODE=compare` | Window, both, trace, neither and the reverse order, each on a fresh disk |

The default is four seconds. For a minute at 60 Hz use `make measure-mvp-host MVP_CADENCE_FLAGS="--seconds 60"`. Each trial is limited to 60 seconds and 3,600 scheduled updates. Use `make measure-mvp-cadence MVP_SAMPLE=0` with the longer duration for independent capture.

Inspect `build/installed-<accel>-gtk-<seconds>s-<millihertz>-host-<mode>-<trial>.json` alongside its `.log` and optional `.window`. The harness turns on the QEMU events after warm-up. Only the first `trace_end_bytes` bytes through the final hold are analyzed. The limits are 4 MiB and 24,576 GTK markers. A `Z V` record reports changes in window availability and the drawing area's size at that time. A missing ready state or known loss of availability during tracing invalidates the run. Check for an `E` record in the raw window file after an X11 read failure.

Read `delivery.without_switch` for completed writes that never appeared as the newest line of a distinct switched image. Check `replaced_before_paint`, `painted_without_sample` and `unknown_ids` separately. The seven flags on each `Z S` image identify late starts on retained rows. Compare `late_without_switch` and `late_replaced` against the receipt. Neither a late start nor a long interval establishes the cause of a gap. Input timing ends at the first matching paint or window sample. [Physical delivery](../design/decisions.md#089--verify-presentation-by-displayed-content) remains unverified.

### Testing a separate host presenter

Use `make measure-mvp-present` for the [installed workload](#installed-application-workload) with an experimental host window. Compare with `make measure-mvp-host` at the same rate and duration. Add `MVP_CADENCE_FLAGS="--seconds 60 --millihertz 60000"` for a minute at 60 Hz or substitute the measured rate. These commands leave monitor settings alone. Set `MVP_SAMPLE=0` to omit window polling. The presenter still needs X11. The window is for observation only. The harness drives both terminals through QMP.

Use a local 24-bit X11 desktop with room for an unobscured 1920 × 1080 window, Present and MIT-SHM 1.2. Install a C compiler, `pkg-config` and development files for GIO Unix, Pixman, XCB, XCB Present, XCB SHM and XCB ICCCM. QEMU needs a [D-Bus display](https://www.qemu.org/docs/master/interop/dbus-display.html) supporting peer connections and Unix mapped scanouts. The [harness](../../tools/presenter.py) passes a socket to QEMU over a private monitor in the disposable workspace and gives the presenter the display peer. No session bus or guest graphics API is required.

The [receiver](../../tools/presenter.c) expects the paired guest to switch to a complete 32-bit image on every update. It copies the image before replying to QEMU and treats the full flush as belonging to the same image. The [worker](../../tools/present_x11.h) uses three fixed shared image slots and three X pixmaps. It can prepare an upload while one presentation is pending. It waits for completion before submitting again and for the matching idle event before reusing a submitted pixmap.

Inspect `build/installed-<accel>-present-<seconds>s-<millihertz>[-sample].json` and the matching `.present` log. Follow a snapshot serial from receipt (`F`) through submission (`S`), completion (`C`) and release (`R`). Release may arrive before completion. Replay the prefix ending at `presenter_end_bytes`. The limits are 131,072 snapshots and 32 MiB of analyzed log.

- Compare `present.missing_at_receiver`, `replaced`, `without_completion` and `skipped_serials`. Only successful completions count toward distinct completed IDs. Sibling updates can repeat the same ID.
- The optional sampler checks window pixels and cross-checks X Present events. Timing uses receipt of the completion event on the host. A zero server timestamp supplies no timing evidence. Refresh counter gaps can be expected when the desktop refreshes faster than the producer.
- Use `make test-mvp-cadence` for [replay tests](../../tools/test_presenter.py) without X11. A passing workload confirms the final grids and disk checks. [Independent visible qualification](../design/decisions.md#089--verify-presentation-by-displayed-content) is still required.

### Testing host Vulkan

Run `make measure-mvp-vulkan` with the [same setup](#testing-a-separate-host-presenter), demand and duration. For example, on a desktop already measured at 59.973 Hz, use the following two commands. Repeat the Vulkan test with `MVP_SAMPLE=0` to check the cost of polling.

```sh
make measure-mvp-host HOST_MODE=window MVP_CADENCE_FLAGS="--seconds 60 --millihertz 59973"
make measure-mvp-vulkan MVP_CADENCE_FLAGS="--seconds 60 --millihertz 59973"
```

The [Vulkan worker](../../tools/present_vulkan.h) needs Vulkan headers and a loader with a driver supporting an XCB surface, BGRA8 transfer, FIFO presentation, coherent upload memory, `VK_KHR_present_id2`, `VK_KHR_present_wait2`, `VK_KHR_calibrated_timestamps` and `VK_EXT_present_timing`. The presenter itself uses GIO Unix, Pixman, XCB and XCB ICCCM. It requests Vulkan 1.3. Unsupported configurations fail the trial. QEMU still uses GL off. The kit builds a separate latest-ready presenter. The GTK source launch needs no Vulkan dependencies.

Inspect `build/installed-<accel>-vulkan-<seconds>s-<millihertz>[-sample].json` and the matching `.present` log. The header (`V`) identifies the requested stage, clock, domain ID, nominal period in nanoseconds and swapchain image count. Match each complete snapshot (`F`) and submission (`S`) with upload release (`R`), host wait return (`W`) and driver feedback (`T`). The worker uses two upload regions, one outstanding presentation and a semaphore per swapchain image. It reuses an upload region only after the transfer fence signals.

- Compare `received`, `submitted` and `timed_ids` under `present`. A replaced snapshot, a missing numbered update and an unavailable timestamp have different meanings. `input_to_wait_ms` is measured on the host clock. Compare `window.input_to_sample_ms` across frontends.
- Check the [reported stage](https://docs.vulkan.org/refpages/latest/refpages/source/VkPresentStageFlagBitsEXT.html). Stage 2 means dequeued, 4 means first pixel out and 8 means first pixel visible. `stage_interval_ms` uses differences within the driver clock for distinct timed IDs. `long_intervals` counts differences over 1.5 nominal periods. This diagnostic also counts intentional gaps at lower demand.
- A [presentation wait](https://docs.vulkan.org/refpages/latest/refpages/source/VK_KHR_present_wait2.html) or driver timestamp cannot certify complete, tear-free physical output. Use the [visible qualification criteria](../design/decisions.md#089--verify-presentation-by-displayed-content) before choosing a frontend.

### Testing bounded latest-ready presentation

This [host-only comparison](../design/decisions.md#102--bound-latest-ready-presentation-on-the-host) uses the unchanged paired archive and QMP input for all three windows. Use the [Vulkan setup](#testing-host-vulkan) plus `VK_KHR_surface_maintenance1`, `VK_KHR_present_mode_fifo_latest_ready`, the corresponding device feature, a surface supporting this mode with at least four images and first-pixel timing. The separate binary rejects unsupported combinations. The commands leave the desktop mode unchanged. Match the requested millihertz to the measured desktop rate.

```sh
make measure-mvp-latest MVP_CADENCE_FLAGS="--seconds 60 --millihertz 59973"
make measure-mvp-vulkan MVP_CADENCE_FLAGS="--seconds 60 --millihertz 59973"
make measure-mvp-cadence MVP_CADENCE_FLAGS="--seconds 60 --millihertz 59973"
```

Save each run before repeating in reverse order. Repeat latest-ready with `MVP_SAMPLE=0` to remove X11 polling. Use `python3 tools/test_presenter.py` for [replay tests](../../tools/test_presenter.py) without a GPU.

The latest-ready log adds `-latest` to the file name and uses an `L` header. The [receiver](../../tools/present_latest.h) keeps one complete image available during a new copy. Three upload regions separate that image, the incoming copy and a transfer awaiting its fence. The [queue owner](../../tools/present_vulkan.h) can start a second presentation while the first wait is pending. A separate thread waits on serials in order. Each `S` row appends the host time before acquisition and each `R` appends the return time from queueing the presentation. All host times are monotonic nanoseconds. The driver clock in `T` is separate.

Check `peak_outstanding`, `queued_before_prior_wait`, `replaced` and `untimed_ids`. A successful wait can include a request superseded before display. For latest-ready, the [analyzer](../../tools/presenter.py) excludes serials with zero stage time from key and interval measurements. Time reports and wait returns can arrive in either order. Compare `active_stage_reports` and `intervals_below_half_period` with distinct timed IDs. Multiple reports can refer to the same scroll ID with different edits. Window sampling can observe multiple different images in one physical refresh. Require [independent verification](../design/decisions.md#089--verify-presentation-by-displayed-content) before claiming tear-free output.

### Testing the interactive Vulkan window

Run `make run-mvp` from the source tree on a Linux X11 desktop. Use the [latest-ready setup](#testing-bounded-latest-ready-presentation) plus the development packages for `xcb-xkb`, `xkbcommon` and `xkbcommon-x11`. Keep room for an unscaled 1920 × 1080 client area. The [launcher](../../tools/mvp_vm.py) defaults to KVM with the [Vulkan presenter](../../tools/interactive.py). Both it and the GTK option use `.zosimos-mvp-paired` unless you change `MVP_FOLDER`. The standalone kit contains the same presenter. See the [window options](../guides/getting-started.md#choose-a-window).

- Click the window to focus it. Use the guest's US key positions, including **Ctrl+Enter** for another terminal, **Ctrl+]** to switch and **Ctrl+C** to stop a command. The [input thread](../../tools/present_input.h) uses physical XKB names and [QEMU keyboard edges](https://www.qemu.org/docs/master/interop/dbus-display.html#org-qemu-display1-keyboard-interface). Host shortcuts remain available. Guest repeat stops on loss of focus. Release keys held across focus changes before pressing them again.
- Type `shutdown` in the guest to exit safely. A window close request displays that instruction in the title. Guest reboot keeps the presenter. An unmap parks input. After remapping, Vulkan confirms a second full presentation before it resumes input. The guest still owns its recovery prompts. Press F12 only when the guest requests it.
- If the presenter exits while the VM is running, the launcher pauses QEMU and reconnects once. A further failure normally leaves the VM paused for an explicit retry in the launching terminal. If the guest confirms display driver loss, the launcher lifts its own pause even while waiting for a reply. An independently paused VM stays paused. Keep that terminal open. A forced stop can lose unsaved work. This recovery covers a failed host window while QEMU and its monitor still work. It cannot recover a crashed VM.

For the native absolute functional visit, build with `make mvp-paired-image` and run `python3 tools/test_interactive.py --vulkan-functional --accel kvm`. Leave the display uninterrupted. The test checks focus and compares every guest and window pixel at 21 positions, including both shapes, the caret, the fixed borders and the final screen pixel. It checks a fresh click and double-click after a cancelled drag. The private GTK visit adds a real window exit and checks that the host cursor disappears inside and returns outside. Neither functional visit runs the motion burst or backlog trials.

Run `make test-mvp-vulkan` for the [disposable interactive workflow](../../tools/test_interactive.py). Build the current kit with `make mvp-image` first if an older ZIP is present. The tests require libX11 and visible windows. They direct synthetic X11 events solely to a test presenter. The regular presenter ignores these events. The test moves focus to a temporary child, hides and restores the Vulkan window six times and compares all its pixels on each return, kills the presenter while Shift and a mouse button are held, reconnects to the same guest and checks typing, editing, two terminals, cancellation, reboots, shutdown and the saved disk. Guest screenshots check the guest grids. The pointer journey compares the host image with the guest, checks both drafts, scrolls the inactive terminal and interrupts a drag. While the cursor keeps moving, the guest must show an extra letter before Backspace and then restore the original draft. This checks progress without setting a latency limit. Also review the actual window and physical controls by hand before release.

`make test-mvp-gtk-capture` checks the separate relative mouse profile. Recover the original pointer, activate its spare, restore the keyboard, resume after a late reply or replace a window lost during a press. In each case, press F10 again. Move left and then right from the host centre. The guest cursor must follow both movements while the host recentres. Only a fresh click may switch terminals. Check both drafts in the guest and the private GTK window, release with F9, finish the command and reopen the saved editor file after restart.

`make test-mvp-gtk-functional` uses disposable paired TCG guests on a private X server. It checks actual server events and separately sends a controlled close request to the input connection while Return and Shift are held. A real window manager may deliver a close request to a different connection. In two runs a paused guest leaves one keyboard or pointer request unanswered. The replacement must attach to the same guest while the previous display connection is retained. Record the outstanding reply, the separate reset echo and the release of the previous connection in that order. Check the unchanged drafts, cancelled drag and a single deliberate command after return. The [relay tests](../../tools/test_window_link.py) check matching replies and cleanup order separately. The display exit case requires disk writes on both sides of the visible host warning, a persistent warning after replacement and a read of the saved revision after a cold boot. A second case delays publication of the real display notice until QEMU is paused. Check for a running VM before attaching a new window, then check the warning and cold data again. The save can finish before the delayed notice arrives.

`make test-mvp-gtk` runs on an isolated desktop. It adds a real window crossing and a separate relative-motion configuration with two Virtio mice in place of the tablets. **F10** toggles capture and **F9** releases on press. The test moves the pointer on that private server, checks signed movement across recentering, changes focus with a button held and checks release while the VM is paused with a request for input space outstanding. It checks the final position, release and interleaved typing during a drag, then fills the host queue and verifies cancellation and continued typing. Run this separately from the visible Vulkan workflow. These functional checks do not establish physical input latency or unaccelerated motion.

For the [MVP software check](../design/decisions.md#089--verify-presentation-by-displayed-content), choose the guest first. The [measurement targets](../../tools/mvp.mk) reuse an existing `build/zosimos-mvp.zip` even after guest source changes. To qualify current source, run `make mvp-image` in a clean checkout first. To repeat a frozen comparison, keep the selected ZIP unchanged. The interactive check compares the packaged launcher and presenter against the current build before running the extracted binary. Record the ZIP and presenter hashes with the report. Check the report's `boot_sha256` against the extracted `boot.img`.

Leave the test window focused, visible and unscaled. The commands below assume an output already running at 59.973 Hz. They do not change desktop settings.

```sh
make measure-mvp-interactive MVP_CADENCE_FLAGS="--seconds 600 --millihertz 59973 --refresh"
sha256sum build/zosimos-mvp.zip build/presenter-interactive
unzip -p build/zosimos-mvp.zip boot.img | sha256sum
python3 tools/refresh.py build/installed-kvm-vulkan-600s-59973-sample-latest-interactive-refresh.json
```

The workload uses the same presenter binary with recording and targeted test events enabled. It calls the same X11 key translation, focus and QEMU keyboard paths for setup, edits, saves and shutdown. QMP still observes guest pixels outside the timed stream. In the JSON report, `test_keyboard` is `x11` and `key_flush_ns` records when the test client flushed each tap. It cannot acknowledge guest delivery.

A completed command can still report missing updates. Reject interrupted runs. For the ten-minute check, compare the JSON report with the [counter replay](#comparing-window-updates-with-the-x11-refresh-counter).

- Require zero skipped slots and equal counts for `producer.due`, `producer.sent`, `present.received`, `present.submitted` and `window.observed`. At 59,973 mHz each should be 35,984. Compare `present.timed_ids` with this count.
- Require all 1,800 edits in `window.keys_observed` and 150 revisions in `saves`. The harness checks the final file and revision after shutdown.
- Report key-to-window p95 and p99, long intervals, ambiguous samples, missing notifications and CPU separately. A software result leaves physical output and tearing unverified.

### Comparing window updates with the X11 refresh counter

On a **single-output X11 desktop**, add `--refresh` with sampling enabled to the installed GTK, Vulkan FIFO or latest-ready workload. Use the measured rate of that output. These commands assume 59.973 Hz and KVM. They leave the monitor mode unchanged.

```sh
make measure-mvp-latest MVP_CADENCE_FLAGS="--refresh --seconds 600 --millihertz 59973"
make measure-mvp-cadence MVP_CADENCE_FLAGS="--refresh --seconds 600 --millihertz 59973"
python3 tools/refresh.py build/installed-kvm-vulkan-600s-59973-sample-latest-refresh.json \
    build/installed-kvm-gtk-600s-59973-sample-refresh.json
```

Keep each JSON report with its `.window`, `.refresh` and, for Vulkan, `.present` files. The [counter observer](../../tools/observe_refresh.c) requests X Present media stream counter (MSC) notifications on a separate connection. It reads no pixels and sends no feedback to the presenter. Each row records the request serial, local monotonic receipt time in nanoseconds, MSC and server timestamp (UST). The server may return zero for UST. The ordinary window sampler still reads only the test window. The active CPU figures include the counter observer separately. They exclude the X server and desktop compositor. A zero or stalled counter invalidates the run.

The [replay](../../tools/refresh.py) checks the saved window results and counter coverage. It compares local receipt times with reads completed before and started after each notification. It never compares the server or Vulkan clock to the sampling clock.

- Compare the application's `due`, `sent` and `skipped` with Vulkan's `received`, `submitted` and `timed_ids`, then with `window.observed` across all polls. Compare `counter_hz` with demand. A gap in notifications leaves an interval unobserved. For consecutive counters, the replay counts receipts less than half or more than 1.5 times the measured mean period apart.
- `distinct_after` counts IDs seen in the first read after a receipt. `distinct_matching_both_sides` counts IDs that agree immediately before and after a receipt. Check `changed_across_receipt` and `unreadable_brackets` for uncertainty. A read crossing receipt cannot serve as either endpoint.
- `adjacent_repeats` excludes the warm-up and final hold. `adjacent_jumps` counts transitions across more than one ID. Both require readable post-receipt samples and consecutive MSC values. `repeats_matching_both_sides` also requires agreement across both receipts.

A notification carries no image ID. Delivery of the notification and each read can be delayed. These observations can reveal uneven window updates but cannot establish missed physical refreshes, tearing or physical key latency. The report keeps `physical_verified` false. Use `python3 tools/test_mvp_cadence.py` for synthetic replay checks.

### Testing display timing feedback

Use `make test-mvp-timing` for compositor, display and replay tests and a headless run of each build with the timing device absent. The following [experimental comparison](../design/decisions.md#100--qualify-per-output-timing-before-pacing) needs the [Vulkan setup](#testing-host-vulkan), QEMU with `ivshmem-plain` and a desktop already running at the measured target rate. The commands leave the desktop mode unchanged.

```sh
make measure-mvp-timing MVP_CADENCE_FLAGS="--seconds 60 --millihertz 59973"
make measure-mvp-timing MVP_CADENCE_FLAGS="--seconds 60 --millihertz 59973 --display-keys"
make measure-mvp-scheduled MVP_CADENCE_FLAGS="--seconds 60 --millihertz 59973 --display-keys"
```

Repeat with `MVP_SAMPLE=0` to remove X11 polling. Compare the last two commands with identical input, observation mode and demand. The immediate build in `build/mvp-timing` records the plan without waiting. The [scheduled build](../design/decisions.md#101--select-ready-windows-before-staging) in `build/mvp-scheduled` can wait before staging a background update. Both rebuild just the disposable guest. The original archive and saved workspaces are untouched. A private 8 KiB file exists only during the run. The [display service](../../user/display/timing.odin) brackets the existing flush. The host echoes its sequence and records the time on both sides of the snapshot. Neither build arms a timer on an idle output.

- In the `-timing` or `-timing-keys` log, `H` identifies a calibrated driver observation by presentation ID, `B` an exchange by request and snapshot, and `G` the guest result returned on the following request. Times are nanoseconds. Only first pixel out or visible reports are eligible. Device clocks require a 1 ns tick and calibration to host monotonic time. A timing property or domain change disables prediction for this fixed-mode run.
- In either build, `J` gives the target in host time. `D` records the request, first pending paint, planned cutoff, actual selection, number of contributing windows and preparation budget. The three scene timestamps use guest monotonic time. A zero cutoff means immediate submission. An all-zero payload means no asynchronous batch.
- Compare `combined_batches` with `batches`. For batches with a planned cutoff, `arrival_to_selection_ms` measures time from the first plan until the scene freezes. A sibling may end the wait early. `selection_to_flush_ms` spans all traced batches and stops at guest flush completion. Always inspect producer skips, missing IDs at the receiver, replacements, long intervals and sampled IDs separately.
- In the JSON `timing` section, compare active images, matched exchanges, rejected estimates and checked predictions. The [replay](../../tools/display_timing.py) reports the raw half-width, filtered uncertainty and error against the first subsequent calibrated report. Check `outside_half_period` even when the smaller errors look good. `forecast_error_ms` compares the target to the predicted report number after smoothing four consecutive reports. Check `forecast_count` for coverage. The host reports presentations, so the next observation may skip a refresh. `offset_conflicts` counts estimates inconsistent with the next exchange under the allowed clock drift. These comparisons cannot independently validate the clock offset or certify physical output.
- Only measured X and Backspace taps use the optional [display keyboard](https://www.qemu.org/docs/master/interop/dbus-display.html#org-qemu-display1-keyboard-interface). Setup, saves and shutdown still use QMP. Both paths exercise the ordinary guest input stack. Compare `key_round_trip_ms`, `key_to_image_ms`, `present.input_to_wait_ms` and `window.input_to_sample_ms`. A command reply can lag the edit. The receiver can also see an edit in a snapshot that the worker later replaces. Neither path measures a person's physical keystroke.

### Comparing host OpenGL

Run `make measure-host-gl` with the [GTK tracing setup](#tracing-host-delivery), a dynamically linked SDL2 QEMU frontend with GL support, SDL2 development headers and a working host GL driver. Use `make measure-cadence CADENCE_FRONTENDS=sdl-gl` for a single window run without the in-process probe. The existing `sdl` setting keeps GL off.

The comparison boots 16 fresh VMs. For each observation mode it runs GTK with GL off and SDL with GL on, then repeats the entire sequence in reverse. Both use the same immediate `cadence.img`, one CPU and `virtio-gpu-pci`. Only QEMU uses OpenGL. There is no guest 3D device, API or driver change. The [kit launcher](../../tools/mvp_vm.py) is independent of these choices.

Compare `window.observed`, change intervals, key latency, guest time through acknowledgement and CPU use in the JSON files. Check for missing IDs, invalid samples, inconsistent rows and missing edits. Use the runs with both observers off to check timing overhead. Trace modes also request QEMU's `console_refresh` event from startup. `console_intervals_ms` lists reported timer changes in order. An empty list means the interval is unknown.

For SDL, the [host probe](../../tools/observe_sdl_gl.c) records the GL renderer and up to 2,048 swap calls at 1920 × 1080. In `build/cadence-kvm-host-<mode>-sdl-gl-<trial>.json`, `swaps.interval_ms` measures time between call starts inside the active CPU interval. `swaps.duration_ms` measures time inside the calls. The probe leaves the swap interval alone and avoids GPU readback. A swap can repeat content or include an edit. Only the independent X11 samples identify the numbered updates. Neither probe establishes what reached the monitor. See [ADR 094](../design/decisions.md#094--keep-opengl-on-the-qemu-host).

## 16.6 Fault injection

Test builds use compile-time definitions (listed in [Building and running](02-build-and-run.md#27-compile-time-variants)):

| Build | Injects |
|---|---|
| `desktop-grid`, `desktop-init`, `desktop-shell` | Exit on a repeated Ctrl+Enter and verify a launch and collection while the supervisor is absent. Exit during a close and verify the survivor. The capacity scenario uses normal init. |
| `budget-grid` | With `fault-view`, fault a background renderer. Fail registration by withholding the expected snapshot name. Ctrl+Enter with both slots occupied interrupts a supervisor or compositor. Ctrl+W beside a failed panel faults the remaining renderer. |
| `focus-grid` | Pause after an unrelated redraw on the proposed target. Resume normally or interrupt the view, compositor or input service. |
| `release-grid` | Delay input processing to queue both releases before checking repeat |
| `routing-grid`, `routing-init` | Two isolated line editors and a barrier before each read to test denied access while input is pending |
| `status-grid`, `status-init` | Controlled status and data races plus an authorized issuer for the reconnection test |
| `recovery-init` | Grants an independent diagnostic output route for the serial survivor and pressure checks |
| `recovery-shell` and `gpu-recovery-shell` | `test-writer` in the diagnostic workspace, `test-exit`, `test-fault`, `test-error`, `test-final`, `test-grid-fault`, `test-grid-stall`, `test-grid-grants`, `test-grid-reader`, `test-grid-repeat`, `test-grid-full`, `test-grid-hold`, `test-grid-exits`, `test-grid-free` |
| `contention-shell` | Adds `test-grid-load`, `test-grid-pause` and `test-grid-layout` to the recovery shell only in the contention image |
| `trace-kernel` | Scheduler counters, accounting checks and a bounded record of expiry and dispatch in kernel memory |
| `repeat-keyboard` | F1 switches device repeats on or off. F2 supplies a repeat during a hold and F3 supplies a bracket repeat. The driver also supplies a repeat on each otherwise empty expiry poll while a test key is held. |
| `test-display`, `edit-fault-display` | A display fault after the first fill, or during command entry |
| `fault-view` | Corrupt the first snapshot’s revision to force a full reread. On Ctrl+T, fault between frame acquisition and presentation. |
| `test-filesystem` | `#slow` (50-tick delay) and `#fault` names in the temporary provider, and a lost acknowledgement after durable commit with token 991 |
| `test-block` | Drops the first read completion to exercise device reset |
| `stale-grant-init` | Give the issuer an invalid PCI lifetime |
| `range-filesystem` | Probe malformed commands and the final block on disposable storage |
| `fault` | Ring 3 faults in named regions |

## 16.7 Adding tests

- **Logic.** Add an `@(test)` procedure in a `*_test.odin` file beside the code. Add the package to the `test` target in the Makefile if it is new.
- **Behaviour.** Add a scenario to the relevant harness. Build a variant image with `make_image`, expect exact transcripts with `Serial.command`, and keep any test-only program out of the normal `PROGRAMS` list.
- **Evidence.** Record the build, VM configuration, commands and expected behavior so another developer can reproduce the test.
