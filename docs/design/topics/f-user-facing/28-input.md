# 28 · Input

[Design by topic](../README.md) › [F · User-facing](README.md) · Previous: [27 · Graphics stack](27-graphics-stack.md) · Next: [29 · Audio](29-audio.md)

**Status: Partial.** The paired Q35 kit supports a US keyboard and virtual tablet in two built-in terminals, with general graphical clients and physical devices still outside its scope.

## Overview

Which window gets a keystroke when the pointer rests over another one? On the paired desktop you can type in the left terminal and turn the wheel over the right to read earlier output. The left terminal keeps the keyboard. Click the right terminal once to select it, wait for the text cursor, then type there.

Input routing answers three different questions. The compositor knows which window is under the pointer. Keyboard focus determines where typing goes. Within that terminal, only the current foreground program can read the resulting bytes. A drag can stay with its original control even when the pointer crosses another window.

## How it works

### Which configuration?

| Configuration | Input path |
|---|---|
| [Paired Q35 kit](../../../guides/getting-started.md#choose-a-window) | Vulkan by default on KVM, Zosimos GTK on TCG or by choice on KVM. Both use a private QEMU display connection and offer a Virtio keyboard and an absolute tablet. The desktop can run without pointing. |
| Explicit `qemu-gtk` fallback | QEMU owns the window. The launcher omits both tablets. This is a keyboard-only option on the same paired guest. |
| [Device diagnostic](../../../manual/16-testing.md#virtual-pointer) and [routing diagnostic](../../../../user/compositor/routing_probe.odin) | A separate observer reads a keyboard and tablet or mouse. An aiming fixture draws shots. The routing diagnostic supplies synthetic hits and gestures. Neither path delivers input to the paired terminals. |
| Separate relative-motion tests | A fresh F10 press and release toggles host capture. F9 releases it locally. Withdrawal or an expired check also frees the mouse. After recovery use a new F10. Escape remains available to the guest. |

### From the window to a program

The [Zosimos presenters](../../../../tools/present_input.h) forward key transitions while focused and armed. On focus loss they release forwarded keys and suppress inherited holds until release or a fresh keymap shows the keys up. The [host checks room](../../../../tools/present_delivery.h) separately for bounded groups of keyboard and pointer reports, leaving room for cleanup. The guest acknowledges available space and interruptions on a separate link. Actual events travel through the two Virtio devices.

```mermaid
flowchart LR
    K["Keyboard driver"] -->|"key transitions"| I["Session input service"]
    P["Tablet driver"] -->|"pointer reports"| I
    I -->|"pending points"| C["Scene controller"]
    C -->|"hits and confirmed focus"| I
    I -->|"named actions"| D["Desktop supervisor"]
    D -->|"select by window identity"| C
    C -->|"cursor and focus cues"| V["Display service"]
    I -->|"events and separate status"| T["Terminal sessions"]
    T -->|"READ replies"| J["Foreground jobs"]
```

The arrows show **information flow**. Each driver checks its device and owns a separate queue and interrupt. The scene collects pending points from the input service, leaving both device reads available.

**Keyboard.** The [input service](../../../../user/compositor/device_input.odin) reads the drivers independently. It translates the US layout and modifiers, ignores device repeat reports and checks queued releases before repeating a held key. It schedules the first repeat after 450 ms and further repeats every 40 ms, skipping missed intervals. Enter and shortcuts never repeat. The desktop receives named actions such as Ctrl+] to switch windows and Ctrl+Enter to open the second terminal.

**A fresh start for each reader.** A grant determines who can read. A generation identifies an uninterrupted interval of focus and foreground ownership. Switching terminals while holding Backspace cancels the old repeat. Hold Ctrl and tap ] once per switch. Changing foreground jobs also retires undelivered keys. The driver discards prefetched and completed input at the handoff.

**Delivery.** Each [terminal pulls input](../../../manual/12-terminal-and-input.md#input-in-the-session) when it has space. It watches separate status for Ctrl+C, cancellation and loss even when full. It rechecks status between copied events. The paired sessions read ordered events. Older diagnostic readers pull single bytes. Programs keep their ordinary READ grants.

**Uncertain typing.** When a queue fills, the service limits automatic repeats first. If it loses a deliberate key or cannot confirm delivery on interruption, it retires the affected interval and discards pending keys including Enter. When the header says **Input lost - Ctrl+]**, press Ctrl+] to resume and check the line before submitting it.

**What a receipt means.** Sending a report or confirming room in the guest cannot establish receipt. A typing receipt confirms handoff to the foreground reader. Command completion and durable saving require separate evidence.

### Pointer input

**One point for drawing and targeting.** The [scene controller](../../../../user/compositor/live_point.odin) collects pending reports and [projects each position](../../../../user/compositor/point_stream.odin) to a pixel. That pixel is the arrow tip or the center of the I-beam or resize cursor. The [display service](../../../../user/display/scanout_pair.odin) repairs the old position and overlays a clipped [system shape](../../../../shared/render/cursor_shapes.odin). A cursor update can travel without a new terminal image. The scene refuses a new press or wheel step if the cursor position, shape or window placement is uncertain.

**Hover.** The I-beam marks the [text cells](../../../../shared/terminal/display.odin) of either published terminal. It can change back to an arrow when a terminal moves away under a stationary pointer. Hover leaves keyboard focus and the caret alone. The header shows which terminal accepts typing. On floating windows, the [edges and corners](../../../../user/compositor/edges.odin) show horizontal, vertical or diagonal resize cursors. Fixed windows keep the arrow there. The private [output batch](../../../../shared/protocol/bulk.odin) carries a shape number and a hotspot. The display owns all masks and rejects an unknown shape or batch version.

**Selection.** The first click on an inactive terminal’s text or scroll control only selects that terminal. A drag on its exposed title or resize grip can [select, raise and adjust it](../../../guides/desktop.md#move-and-resize) in one gesture. The desktop requests the live window by identity. Closing a window retires its identity even if the session survives. Once the window has a complete image, the scene can update its header and caret from retained content. Only display acceptance of the current selection can activate typing. A cursor update alone cannot do that. While the target is uncertain, dependent keys wait. Confirming the same active reader releases them in order. A switch discards the old interval's Enter.

**Window control.** The [focused title menu](../../../../user/compositor/window_keys.odin) accepts the pointer only after display confirmation. Open it with Ctrl+Space or F6. F7 and F8 start keyboard movement and resize. The input service handles repeat, fine steps and cancellation even when no tablet is attached. The [scene](../../../../user/compositor/window_controls.odin) owns the rectangle and trusted cue. The application receives none of the intercepted keys. On the floating desktop the [switcher](../../../../user/compositor/tasks.odin) freezes window lifetimes on left Alt+Tab. The whole taskbar entry shares the confirmed selection path. Each exposed [title button](../../../../user/compositor/edges.odin) acts on its own window. Ctrl+Space followed by N, X or H minimizes, changes maximum size or toggles the guide.

**Scroll without switching.** With no buttons held, a wheel step over eligible terminal content moves only that terminal's history. The scroll grant exposes no keys or modifiers. A refused step never falls back to the keyboard target. Shift+Page Up and Shift+Page Down scroll the focused terminal. [Earlier rows](../../../manual/12-terminal-and-input.md#123-the-sessions-text-model) appear above a separator when there is room. The live command and caret have priority. Scrolling leaves shell command recall alone.

**A held gesture.** In the focused terminal, click a [right-margin arrow](../../../../user/compositor/scroll_control.odin) to step, double-click it to reach that end, or drag the thumb. Moving off the arrow and returning starts a new click sequence. Crossing the other terminal keeps the original owner. Escape ends a drag and leaves the rows already reached in place. Losing tracking, leaving the guest window or losing the target cancels the gesture. A late release cannot click a replacement control. Independent typing survives pointer cancellation. After an ordinary cancellation, release held buttons, move back and begin a fresh gesture. Uncertain typing during a selection can still trigger the loss warning.

**Paired checks.** The [two-terminal check](../../../../tools/test_system.py) verifies [all six cursor shapes and the pixels restored after movement](../../../../tools/test_cursor.py). It checks that scrolling, switching, dragging and Escape work during a save, then reopens the file after restart. [Separate checks](../../../../tools/test_input_reuse.py) cover a window closing and returning while an old press or copied release is pending.

**Aiming and simulation.** Suppose a player moves one unit before a simulation step and three after. Reversing those amounts gives the same final aim but a different aim at that step. The [event queue](../../../../user/compositor/event_queue.odin) can combine compatible adjacent motion. A [component test](../../../../user/compositor/event_queue_test.odin) checks aim at a button press. A simulation tick supplies no such event. [Game developers](../e-programs/24-application-platform.md#game-developers) still need a way to request bounded timestamped detail and detect its loss. Returning to play must require deliberate recapture without firing. Raw motion needs a verified source and separate authority.

### Recovery on paired Q35

Init watches the drivers. The normal kit provides a dormant spare for each configured input device. A missed read alone cannot authorize a switch. Replacement requires confirmed driver exit, quarantine of the old resources and a fresh match for the distinct spare.

- **Pointer.** After a stalled read, the service can try once to resynchronize with the same driver. Release held buttons. Only after **F11 resume pointer** or **F11 spare pointer** appears, press and release F11 once. Move again before clicking. No old drag resumes. **Pointer offline** leaves independent keyboard use and saving available.
- **Keyboard.** After a stall the original keyboard may answer a separate check. Only a confirmed persistent failure with protected recovery resources allows init to stop the primary. If the driver exits and a standby is eligible, init settles any pending pointer inquiry, posts the warning and collects the old desktop before requesting a fresh match. Press and release F12 only when the [recovery screen](../../../manual/12-terminal-and-input.md#full-screen-recovery-messages) invites it. In keyboard-only QEMU GTK, wait for the second prompt and press F11 to confirm. After redraw, reopen a terminal with Ctrl+Enter if necessary, then press Ctrl+] and wait for the text cursor. Surviving sessions keep their drafts. Without a usable keyboard, work can remain inaccessible.
- **Services.** A replacement input service rebinds surviving terminals. A replacement scene acquires fresh focus authority. Use Ctrl+] to refocus after [reconstruction](../../../manual/12-terminal-and-input.md#128-recovery).
- **Display.** If the paired display driver exits after the first confirmed prompt, the last picture can be stale. Input stops. If the host reports **Display stopped**, ignore any visible recovery prompt. A save can still be running.

## Design decisions

| Record | Choice |
|---|---|
| [ADR 034](../../decisions.md#034--run-a-dedicated-input-service-per-graphical-session) | One dedicated input service per graphical session, separate from drivers and compositor. |
| [ADR 040](../../decisions.md#040--bind-input-generations-to-authorized-targets) | Check authority and freshness independently. |
| [ADR 041](../../decisions.md#041--keep-controls-responsive-when-input-queues-fill) | Protect controls and releases when queues fill. |
| [ADR 042](../../decisions.md#042--let-recipients-read-input-when-ready) | Let recipients pull events when ready. |
| [ADR 043](../../decisions.md#043--publish-input-status-separately-from-queued-keys) | Keep cancellation visible through separate status. |
| [ADR 044](../../decisions.md#044--schedule-key-repeat-in-the-input-service) | Schedule repeat in the input service. |
| [ADR 054](../../decisions.md#054--construct-related-grants-from-one-authorized-session) | Issue each terminal's read, status and target grants together. |
| [ADR 059](../../decisions.md#059--sample-queued-key-releases-before-repeating) | Check queued releases before repeating. |
| [ADR 060](../../decisions.md#060--activate-input-after-the-selected-frame) | Activate only after the selected frame is accepted. |
| [ADR 104](../../decisions.md#104--ship-one-paired-kit-with-two-host-windows) | Use the same paired guest with both Zosimos presenters. |
| [ADR 105](../../decisions.md#105--select-windows-by-lifetime) | Bind selection and held gestures to a live window. |
| [ADR 157](../../decisions.md#157--recover-a-stalled-pointer-without-replaying-input) | Require fresh confirmation after pointer loss. |
| [ADR 158](../../decisions.md#158--keep-a-spare-pointer-available-on-paired-q35) | Allow one verified spare pointer. |
| [ADR 159](../../decisions.md#159--recover-the-desktop-with-a-standby-keyboard) | Rebuild without focus after keyboard replacement. |
| [ADR 160](../../decisions.md#160--identify-standby-input-by-a-dedicated-q35-port) | Identify each standby by its verified Q35 port and inventory. |
| [ADR 161](../../decisions.md#161--let-the-scene-controller-collect-pending-targeting-questions) | Leave device reads available during hit testing. |
| [ADR 162](../../decisions.md#162--retire-a-persistently-unresponsive-primary-keyboard-driver) | Require independent evidence before stopping a stalled keyboard driver. |
| [ADR 163](../../decisions.md#163--keep-the-live-command-visible-during-scrollback) | Protect the live line during scrollback. |
| [ADR 164](../../decisions.md#164--acknowledge-host-input-interruptions-independently) | Acknowledge interruptions independently of ordinary input. |
| [ADR 165](../../decisions.md#165--warn-outside-a-failed-guest-display) | Warn outside a failed display. |
| [HW-14](../../hardware-profiles.md#window-focus-and-keyboard-input) | Default to explicit focus. Offer physical keys and composed text. Grant shortcuts by action. |

## Missing and open

- **Applications.** The paired path covers the built-in terminals, their history control and one [installed window application](../../../guides/local-applications.md#open-field-beside-two-terminals). More graphical clients, changing transforms, editable document gestures and application capture remain open.
- **Accessibility and text.** Keep keyboard alternatives to precision pointing. The design calls for optional dwell focus and separate authority for assistive tools, remote viewing and input injection. Other layouts, configurable shortcuts, composition and input methods remain future work.
- **Devices.** Physical hardware remains unverified. USB HID, touch, hotplug and general driver restart are outside the paired implementation. Gamepad assignment, remapping, feedback and reconnection remain open.
- **Verification.** Guest display acceptance cannot establish physical visibility. Current Vulkan delivery, continuous tracking across both presenters, hardware cursor handover, full motion histories under bursts and responsiveness under load still need verification. Relative capture has only partial test coverage.

## Related topics

[9 · Time](../a-kernel-core/09-time.md) · [26 · Console, terminal and shell](26-console-terminal-and-shell.md) · [27 · Graphics stack](27-graphics-stack.md) · [30 · Accessibility and internationalization](30-accessibility-and-internationalization.md)

## Where to look

- **Source.** [Keyboard](../../../../user/keyboard/main.odin), [pointer](../../../../user/pointer/main.odin), [input service](../../../../user/compositor/boot_input.odin), [keymap](../../../../user/compositor/keymap.odin), [terminal](../../../../user/compositor/terminal_session.odin) and [standby checks](../../../../user/init/standby.odin).
- **Tests.** [Paired terminals](../../../../tools/test_system.py), [selection](../../../../tools/test_input_selection.py), [recovery](../../../../tools/test_input_recovery.py), [fixed histories](../../../../user/compositor/input_partial_test.odin) and [device diagnostic](../../../../tools/test_pointer.py).
- **Manual.** [The keyboard path](../../../manual/12-terminal-and-input.md#126-the-keyboard-path), [keyboard driver](../../../manual/10-devices-and-drivers.md#109-keyboard-driver) and [display recovery](../../../manual/09-init-and-supervision.md#911-display-recovery).

<!-- decision-index -->
## Decision coverage

[Code, checks and obligations](../../coverage.md) · Run `python3 tools/decisions.py lookup topic:28` for the full list.

**Live**

- [033 · Give each terminal one foreground job at a time](../../decisions.md#033--give-each-terminal-one-foreground-job-at-a-time)
- [044 · Schedule key repeat in the input service](../../decisions.md#044--schedule-key-repeat-in-the-input-service)
- [054 · Construct related grants from one authorized session](../../decisions.md#054--construct-related-grants-from-one-authorized-session)
- [059 · Sample queued key releases before repeating](../../decisions.md#059--sample-queued-key-releases-before-repeating)
- [060 · Activate input after the selected frame](../../decisions.md#060--activate-input-after-the-selected-frame)
- [065 · Keep window control independent of renderer progress](../../decisions.md#065--keep-window-control-independent-of-renderer-progress)
- [072 · Keep the editor responsive during publication](../../decisions.md#072--keep-the-editor-responsive-during-publication)
- [078 · Require a live storage barrier before guest power changes](../../decisions.md#078--require-a-live-storage-barrier-before-guest-power-changes)
- [082 · Retry a stopped desktop through the boot devices](../../decisions.md#082--retry-a-stopped-desktop-through-the-boot-devices)
- [086 · Bound each output to one pending presentation](../../decisions.md#086--bound-each-output-to-one-pending-presentation)
- [090 · Keep output staging and commit asynchronous](../../decisions.md#090--keep-output-staging-and-commit-asynchronous)
- [103 · Integrate the host window with the guest keyboard](../../decisions.md#103--integrate-the-host-window-with-the-guest-keyboard)
- [183 · Keep the terminal editor open on Save](../../decisions.md#183--keep-the-terminal-editor-open-on-save)

**Partial**

- [024 · Qualify hardware by profile](../../decisions.md#024--qualify-hardware-by-profile)
- [027 · Manage installations in user space](../../decisions.md#027--manage-installations-in-user-space)
- [029 · Separate terminal text from interactive operations](../../decisions.md#029--separate-terminal-text-from-interactive-operations)
- [034 · Run a dedicated input service per graphical session](../../decisions.md#034--run-a-dedicated-input-service-per-graphical-session)
- [038 · Let the session control grid resizing](../../decisions.md#038--let-the-session-control-grid-resizing)
- [040 · Bind input generations to authorized targets](../../decisions.md#040--bind-input-generations-to-authorized-targets)
- [041 · Keep controls responsive when input queues fill](../../decisions.md#041--keep-controls-responsive-when-input-queues-fill)
- [042 · Let recipients read input when ready](../../decisions.md#042--let-recipients-read-input-when-ready)
- [043 · Publish input status separately from queued keys](../../decisions.md#043--publish-input-status-separately-from-queued-keys)
- [085 · Release each buffer after its last use](../../decisions.md#085--release-each-buffer-after-its-last-use)
- [104 · Ship one paired kit with two host windows](../../decisions.md#104--ship-one-paired-kit-with-two-host-windows)
- [105 · Select windows by lifetime](../../decisions.md#105--select-windows-by-lifetime)
- [108 · Move retained images and adapt resize work](../../decisions.md#108--move-retained-images-and-adapt-resize-work)
- [111 · Close a window independently of its process](../../decisions.md#111--close-a-window-independently-of-its-process)
- [112 · Share desktop capacity and protect essential operations](../../decisions.md#112--share-desktop-capacity-and-protect-essential-operations)
- [113 · Keep partially visible windows reachable](../../decisions.md#113--keep-partially-visible-windows-reachable)
- [114 · Adapt resize feedback while waiting for content](../../decisions.md#114--adapt-resize-feedback-while-waiting-for-content)
- [119 · Switch individual windows in activation order](../../decisions.md#119--switch-individual-windows-in-activation-order)
- [124 · Adjust windows from the keyboard](../../decisions.md#124--adjust-windows-from-the-keyboard)
- [127 · Reconcile presentation after window closure](../../decisions.md#127--reconcile-presentation-after-window-closure)
- [128 · Keep window selection independent of layout progress](../../decisions.md#128--keep-window-selection-independent-of-layout-progress)
- [130 · Secure capacity through resource owners](../../decisions.md#130--secure-capacity-through-resource-owners)
- [157 · Recover a stalled pointer without replaying input](../../decisions.md#157--recover-a-stalled-pointer-without-replaying-input)
- [158 · Keep a spare pointer available on paired Q35](../../decisions.md#158--keep-a-spare-pointer-available-on-paired-q35)
- [159 · Recover the desktop with a standby keyboard](../../decisions.md#159--recover-the-desktop-with-a-standby-keyboard)
- [160 · Identify standby input by a dedicated Q35 port](../../decisions.md#160--identify-standby-input-by-a-dedicated-q35-port)
- [161 · Let the scene controller collect pending targeting questions](../../decisions.md#161--let-the-scene-controller-collect-pending-targeting-questions)
- [162 · Retire a persistently unresponsive primary keyboard driver](../../decisions.md#162--retire-a-persistently-unresponsive-primary-keyboard-driver)
- [163 · Keep the live command visible during scrollback](../../decisions.md#163--keep-the-live-command-visible-during-scrollback)
- [164 · Acknowledge host input interruptions independently](../../decisions.md#164--acknowledge-host-input-interruptions-independently)
- [165 · Warn outside a failed guest display](../../decisions.md#165--warn-outside-a-failed-guest-display)
- [166 · Bound v0.2.0 to one desktop and an installed editor](../../decisions.md#166--bound-v020-to-one-desktop-and-an-installed-editor)
- [168 · Share window records across terminal and application owners](../../decisions.md#168--share-window-records-across-terminal-and-application-owners)
- [169 · Keep one exact native ABI and version application interfaces separately](../../decisions.md#169--keep-one-exact-native-abi-and-version-application-interfaces-separately)
- [170 · Protect complete RGB24 application images and recovery capacity](../../decisions.md#170--protect-complete-rgb24-application-images-and-recovery-capacity)
- [175 · Back committed memory and reclaim idle caches by agreement](../../decisions.md#175--back-committed-memory-and-reclaim-idle-caches-by-agreement)
- [180 · Use an immediate-mode API with selectively retained state](../../decisions.md#180--use-an-immediate-mode-api-with-selectively-retained-state)
- [181 · Select a replacement before resolving unsaved work](../../decisions.md#181--select-a-replacement-before-resolving-unsaved-work)
- [184 · Combine exact filename entry with optional browsing](../../decisions.md#184--combine-exact-filename-entry-with-optional-browsing)
- [185 · Run the system picker independently of the file manager](../../decisions.md#185--run-the-system-picker-independently-of-the-file-manager)
- [186 · Protect interactive progress during slow operations](../../decisions.md#186--protect-interactive-progress-during-slow-operations)
- [HW-10 · Graphics, resolution, memory](../../hardware-profiles.md#accepted-choices)
- [HW-14 · Display server and compositor, recovery, focus, keyboard, input service placement](../../hardware-profiles.md#accepted-choices)

**Diagnostic**

- [101 · Select ready windows before staging](../../decisions.md#101--select-ready-windows-before-staging)
- [115 · Switch floating and tiling across the session](../../decisions.md#115--switch-floating-and-tiling-across-the-session)
- [117 · Split a selected pane explicitly](../../decisions.md#117--split-a-selected-pane-explicitly)
- [118 · Link floating windows only by request](../../decisions.md#118--link-floating-windows-only-by-request)
- [120 · Switch across displayed workspaces](../../decisions.md#120--switch-across-displayed-workspaces)
- [121 · Maximize one tile and offer monocle separately](../../decisions.md#121--maximize-one-tile-and-offer-monocle-separately)
- [123 · Preserve the place of a minimized tile](../../decisions.md#123--preserve-the-place-of-a-minimized-tile)

**Design**

- [172 · Guarantee approved minimums and share spare capacity](../../decisions.md#172--guarantee-approved-minimums-and-share-spare-capacity)
- [173 · Share CPU time fairly and bound interactive preference](../../decisions.md#173--share-cpu-time-fairly-and-bound-interactive-preference)
- [174 · Balance work automatically with soft CPU affinity](../../decisions.md#174--balance-work-automatically-with-soft-cpu-affinity)
- [176 · Share accelerators fairly and bound interactive preference](../../decisions.md#176--share-accelerators-fairly-and-bound-interactive-preference)
- [177 · Share storage I/O fairly and advance urgent dependencies](../../decisions.md#177--share-storage-io-fairly-and-advance-urgent-dependencies)
- [178 · Reserve timed service and verify end-to-end bounds separately](../../decisions.md#178--reserve-timed-service-and-verify-end-to-end-bounds-separately)
- [179 · Negotiate complete resource configurations for each job](../../decisions.md#179--negotiate-complete-resource-configurations-for-each-job)
- [191 · Admit terminals and applications by available resources](../../decisions.md#191--admit-terminals-and-applications-by-available-resources)

**Tentative**

- [135 · Share one audio graph across desktop and professional workloads](../../decisions.md#135--share-one-audio-graph-across-desktop-and-professional-workloads)

<!-- /decision-index -->
