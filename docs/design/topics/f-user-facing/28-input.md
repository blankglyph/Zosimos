# 28 · Input

[Design by topic](../README.md) › [F · User-facing](README.md) · Previous: [27 · Graphics stack](27-graphics-stack.md) · Next: [29 · Audio](29-audio.md)

**Status: Partial.** One virtual keyboard flows through a dedicated input service with careful focus, repeat and overflow handling. A virtual pointer runs only in diagnostics. Touch, USB and non-US layouts are missing.

## Overview

The input path takes a physical event to the right application:

1. A device driver reads raw events, such as "key 30 pressed".
2. A translation layer applies the keyboard layout and modifiers, generates key repeat and composes text in an input method.
3. Focus routing picks the window that should receive it.
4. The application acts on it.

Getting this wrong is visible immediately: doubled characters, keys typed into the wrong window, or a stuck key after switching apps.

## How it works

The [host Vulkan window](../../decisions.md#103--integrate-the-host-window-with-the-guest-keyboard) forwards physical key transitions to QEMU while focused and armed. It releases forwarded keys on focus loss and suppresses keys held across reentry until release. GTK uses QEMU’s own window. In both cases the guest receives Virtio keyboard events and decides which terminal may read them.

**The path** ([manual 12.6](../../../manual/12-terminal-and-input.md#126-the-keyboard-path)):

1. The [keyboard driver](../../../../user/keyboard/main.odin) reads a 64-entry virtio-input ring. Only the input service may read its key stream.
2. The [input service](../../../../user/compositor/input_service.odin) applies the US layout and modifiers. It schedules repeat (first after 450 ms, then every 40 ms) and ignores device repeat reports. It turns shortcuts such as Ctrl+] and Ctrl+Enter into named actions for the desktop.
3. The compositor decides which window has focus from the visible scene.
4. The focused terminal session pulls input when it has room and delivers it to its current foreground job.

In this diagram arrows show which way input travels:

```mermaid
flowchart LR
    hw[("Virtual keyboard")] --> drv["Keyboard driver<br/>64-entry ring"]
    drv -->|"raw key events"| ins["Input service<br/>US layout, repeat,<br/>shortcuts, generations"]
    ins -->|"named shortcuts"| desk["Desktop supervisor"]
    comp["Compositor<br/>picks the focused window"] -.->|"which target is active"| ins
    ins -->|"text and edits,<br/>pulled when ready"| sess["Focused terminal session"]
    sess -->|"READ"| job["Foreground job:<br/>shell or editor"]
```

**Generations stop stale keys.** Each uninterrupted delivery interval has a *generation*, bound to the current window focus and foreground job. A focus or job change does three things: it resets the driver stream, cancels held keys and repeat, and starts a new generation. A delayed key from the old interval is rejected, even if it arrives through a valid grant ([ADR 040](../../decisions.md#040--bind-input-generations-to-authorized-targets)). Holding Backspace while switching windows stops deleting at the switch. The desktop gesture can continue while Ctrl stays down. Each new ] press switches focus once.

```mermaid
sequenceDiagram
    participant K as Keyboard driver
    participant In as Input service
    participant A as Window A
    participant B as Window B
    Note over In,A: generation 7, focus on A
    K->>In: Backspace pressed
    In-->>A: Backspace, tagged 7
    In-->>A: repeat, tagged 7
    Note over In: the user presses Ctrl+] to switch
    In->>In: cancel held keys and the repeat schedule
    In->>K: reset the stream, check for shortcut releases and taps
    In--xA: a queued repeat tagged 7 is dropped
    Note over In,B: generation 8, focus on B after its frame is shown
    K->>In: x pressed
    In-->>B: x, tagged 8
```

**Pull, not push.** The input service never calls a recipient to deliver input. It publishes readiness, and the recipient reads when it has capacity. A stalled application therefore cannot freeze the input service or another window ([ADR 042](../../decisions.md#042--let-recipients-read-input-when-ready)).

**Status on a separate channel.** Cancellation, Ctrl+C and lost-input warnings travel on a status endpoint separate from keys. A full or stalled reader still sees them ([ADR 043](../../decisions.md#043--publish-input-status-separately-from-queued-keys)).

**When queues fill.** Extra automatic repeats are suppressed first, which keeps deliberate taps. If an intentional key cannot be kept, delivery stops for that generation, a pending Enter is discarded and a trusted warning appears. The user presses Ctrl+] to resume deliberately, so a half-typed command can never run by accident ([ADR 041](../../decisions.md#041--keep-controls-responsive-when-input-queues-fill)).

### Pointer input

The normal desktop is keyboard-only. Two separate diagnostics cover the pointer:

- **Device path.** A [second driver](../../../../user/pointer/main.odin) reads a virtual tablet or mouse in its own process. An observer holds separate read grants for the pointer and keyboard, so one can stall or fail while the other keeps working ([virtual pointer tests](../../../manual/16-testing.md#virtual-pointer)).
- **Routing.** The [targeting rules](../../../../user/compositor/targeting.odin) and [gesture library](../../../../shared/gesture/gesture.odin) run on synthetic input in the compositor's [routing diagnostic](../../../../user/compositor/routing_probe.odin).

[ADR 105](../../decisions.md#105--select-windows-by-lifetime) sets the rules the desktop will follow:

- **Clicking an inactive window only selects it.** The whole gesture is consumed, so it cannot also press a control.
- **Hover never changes focus.** Scrolling can reach an authorized, visible area under the pointer without moving the typing target.
- **A held press stays with its window** until it completes or is cancelled. Losing focus or the device cancels it.
- **Uncertain presses are dropped.** If the window or control under the pointer is unclear during a screen change, nothing receives the press.

**Aiming and simulation.** A [game developer](../e-programs/24-application-platform.md#game-developers) may need to know the aim at each simulation step. Suppose the player moves one unit before a step and three after it. Moving three before and one after gives the same total but a different aim at that step. The [diagnostic queue](../../../../user/compositor/event_queue.odin#L129) can combine adjacent compatible movements. It [preserves aim at a button press](../../../../user/compositor/event_queue_test.odin#L32), but a simulation step creates no button event. Which timestamped samples a client can request, and how it learns that detail was lost, remain open. [Raw input](../../decisions.md#034--run-a-dedicated-input-service-per-graphical-session) also requires separate authority and a verified source.

## Design decisions

| Record | Choice |
|---|---|
| [ADR 034](../../decisions.md#034--run-a-dedicated-input-service-per-graphical-session) | One dedicated user-space input service per graphical session, separate from the driver and compositor. |
| [ADR 040](../../decisions.md#040--bind-input-generations-to-authorized-targets) | Bind each delivery interval to the current focus and foreground job. Reject stale input. |
| [ADR 041](../../decisions.md#041--keep-controls-responsive-when-input-queues-fill), [ADR 042](../../decisions.md#042--let-recipients-read-input-when-ready), [ADR 043](../../decisions.md#043--publish-input-status-separately-from-queued-keys) | Keep controls responsive when queues fill. Recipients read when ready. Status travels separately from keys. |
| [ADR 044](../../decisions.md#044--schedule-key-repeat-in-the-input-service), [ADR 059](../../decisions.md#059--sample-queued-key-releases-before-repeating) | The input service schedules key repeat and checks queued releases first. |
| [ADR 054](../../decisions.md#054--construct-related-grants-from-one-authorized-session) | One trusted issuer builds each terminal's read, status and target grants together. |
| [ADR 060](../../decisions.md#060--activate-input-after-the-selected-frame) | Activate input only after the selected window's frame is presented. |
| [ADR 105](../../decisions.md#105--select-windows-by-lifetime) | Select windows by identity and target the pointer by confirmed position. Bind each gesture to its original window. |
| [HW-14 focus and keyboard](../../hardware-profiles.md#window-focus-and-keyboard-input) | Focus changes explicitly by default, with optional pointer dwell. Offer physical keys and composed text. A named shortcut grants only its action. |

## Missing and open

- **Pointer.** The normal desktop has no cursor or pointer delivery. The device path and the routing rules have not been joined.
- **Devices.** No touch, USB HID or gamepad support. Player assignment, remapping, feedback and reconnection remain open.
- **Text.** No other layouts, text composition or input methods.
- **Shortcuts.** Not configurable.
- **Driver recovery.** The keyboard driver is not supervised.

## Related topics

[9 · Time](../a-kernel-core/09-time.md) · [26 · Console, terminal and shell](26-console-terminal-and-shell.md) · [27 · Graphics stack](27-graphics-stack.md) · [30 · Accessibility and internationalization](30-accessibility-and-internationalization.md)

## Where to look

- **Source.** [`user/keyboard/`](../../../../user/keyboard/), [`user/pointer/`](../../../../user/pointer/), [`user/compositor/input_service.odin`](../../../../user/compositor/input_service.odin), [`user/compositor/boot_input.odin`](../../../../user/compositor/boot_input.odin), [`user/compositor/keymap.odin`](../../../../user/compositor/keymap.odin).
- **Tests.** [`tools/test_grid.py`](../../../../tools/test_grid.py), [`tools/test_pointer.py`](../../../../tools/test_pointer.py), [`user/compositor/input_service_test.odin`](../../../../user/compositor/input_service_test.odin).
- **Manual.** [The keyboard path](../../../manual/12-terminal-and-input.md#126-the-keyboard-path), [Keyboard driver](../../../manual/10-devices-and-drivers.md#109-keyboard-driver).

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
- [082 · Retry a stopped desktop through the boot devices](../../decisions.md#082--retry-a-stopped-desktop-through-the-boot-devices)
- [086 · Bound each output to one pending presentation](../../decisions.md#086--bound-each-output-to-one-pending-presentation)
- [090 · Keep output staging and commit asynchronous](../../decisions.md#090--keep-output-staging-and-commit-asynchronous)
- [103 · Integrate the host window with the guest keyboard](../../decisions.md#103--integrate-the-host-window-with-the-guest-keyboard)
- [104 · Ship one paired kit with two host windows](../../decisions.md#104--ship-one-paired-kit-with-two-host-windows)

**Partial**

- [024 · Qualify hardware by profile](../../decisions.md#024--qualify-hardware-by-profile)
- [029 · Separate terminal text from interactive operations](../../decisions.md#029--separate-terminal-text-from-interactive-operations)
- [034 · Run a dedicated input service per graphical session](../../decisions.md#034--run-a-dedicated-input-service-per-graphical-session)
- [038 · Let the session control grid resizing](../../decisions.md#038--let-the-session-control-grid-resizing)
- [040 · Bind input generations to authorized targets](../../decisions.md#040--bind-input-generations-to-authorized-targets)
- [041 · Keep controls responsive when input queues fill](../../decisions.md#041--keep-controls-responsive-when-input-queues-fill)
- [042 · Let recipients read input when ready](../../decisions.md#042--let-recipients-read-input-when-ready)
- [043 · Publish input status separately from queued keys](../../decisions.md#043--publish-input-status-separately-from-queued-keys)
- [085 · Release each buffer after its last use](../../decisions.md#085--release-each-buffer-after-its-last-use)
- [105 · Select windows by lifetime](../../decisions.md#105--select-windows-by-lifetime)
- [130 · Secure capacity through resource owners](../../decisions.md#130--secure-capacity-through-resource-owners)
- [HW-14 · Display server and compositor, recovery, focus, keyboard, input service placement](../../hardware-profiles.md#accepted-choices)

**Diagnostic**

- [101 · Select ready windows before staging](../../decisions.md#101--select-ready-windows-before-staging)
- [108 · Move retained images and adapt resize work](../../decisions.md#108--move-retained-images-and-adapt-resize-work)
- [112 · Share desktop capacity and protect essential operations](../../decisions.md#112--share-desktop-capacity-and-protect-essential-operations)
- [113 · Keep partially visible windows reachable](../../decisions.md#113--keep-partially-visible-windows-reachable)
- [114 · Adapt resize feedback while waiting for content](../../decisions.md#114--adapt-resize-feedback-while-waiting-for-content)
- [115 · Switch floating and tiling across the session](../../decisions.md#115--switch-floating-and-tiling-across-the-session)
- [117 · Split a selected pane explicitly](../../decisions.md#117--split-a-selected-pane-explicitly)
- [118 · Link floating windows only by request](../../decisions.md#118--link-floating-windows-only-by-request)
- [119 · Switch individual windows in activation order](../../decisions.md#119--switch-individual-windows-in-activation-order)
- [120 · Switch across displayed workspaces](../../decisions.md#120--switch-across-displayed-workspaces)
- [121 · Maximize one tile and offer monocle separately](../../decisions.md#121--maximize-one-tile-and-offer-monocle-separately)
- [123 · Preserve the place of a minimized tile](../../decisions.md#123--preserve-the-place-of-a-minimized-tile)
- [124 · Adjust windows from the keyboard](../../decisions.md#124--adjust-windows-from-the-keyboard)
- [127 · Reconcile presentation after window closure](../../decisions.md#127--reconcile-presentation-after-window-closure)
- [128 · Keep window selection independent of layout progress](../../decisions.md#128--keep-window-selection-independent-of-layout-progress)

**Tentative**

- [135 · Share one audio graph across desktop and professional workloads](../../decisions.md#135--share-one-audio-graph-across-desktop-and-professional-workloads)

<!-- /decision-index -->
