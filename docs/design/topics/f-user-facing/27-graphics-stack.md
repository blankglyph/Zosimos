# 27 · Graphics stack

[Design by topic](../README.md) › [F · User-facing](README.md) · Previous: [26 · Console, terminal and shell](26-console-terminal-and-shell.md) · Next: [28 · Input](28-input.md)

**Status: Partial.** A software compositor runs two terminal windows over the boot framebuffer or Virtio-GPU 2D. The [release](../../../guides/getting-started.md) uses paired Virtio-GPU 2D with Vulkan or GTK on the host. Moving, resizing and tiling windows run only in diagnostics. Guest acceleration and multiple displays remain design only.

## Overview

A graphics stack has these layers:

- **Display control.** Choosing modes and scanning out pixels.
- **GPU drivers.** Running rendering commands.
- **A rendering API** such as Vulkan.
- **A compositor.** Combines each application's window *surface* into the final screen and decides which window is on top and focused.
- **Toolkits** on top, which draw buttons and text.

The compositor sees every pixel and routes every key, so its security and its recovery when it crashes matter a great deal.

## How it works

**Pipeline today** ([manual 11](../../../manual/11-graphics-and-display.md)):

1. The [display service](../../../../user/display/main.odin) owns the two Virtio-GPU resources on the paired grid or the boot framebuffer on Bochs. It accepts PRESENT requests.
2. The [compositor](../../../../user/compositor/experiment.odin) retains a front image for each window. On the paired grid each view owns its working image. On Bochs the compositor owns both images per window in [private launch memory](../../decisions.md#039--allocate-private-memory-separately-at-launch).
3. Each terminal view reads its session's snapshot, renders bitmap text and uses its PAINT grant to submit changes.
4. The compositor merges damaged regions, draws trusted decorations (header, focus accent, caret) and presents the changed regions to the display.

```mermaid
flowchart LR
    S["Terminal session<br/>text and caret"] -->|"versioned snapshot"| V["Terminal view<br/>draws the bitmap font"]
    V -->|"PAINT image or tiles"| C["Compositor<br/>retained fronts,<br/>trusted decorations"]
    C -->|"PRESENT changed regions"| D["Display service"]
    D --> FB[("Framebuffer<br/>or Virtio-GPU")]
```

**Buffer lifetime.** The Bochs grid copies each paint request into private storage before replying. The [paired grid](../../decisions.md#088--transfer-window-damage-in-bulk) lends read-only access to the working image and then to the retained fronts. A separate [Q35 diagnostic](../../../../user/init/frame_probe.odin) hands protected images between processes. Each allocation becomes reusable after its own final read. The copied output can outlive its source ([ADR 084](../../decisions.md#084--use-protected-memory-objects-and-bounded-copies), [ADR 085](../../decisions.md#085--release-each-buffer-after-its-last-use)).

**Scheduling.** Both windows share one outstanding presentation on the output. The sessions retain the newest logical state while a renderer is busy. A test view can defer reading that state until the next estimated deadline ([ADR 086](../../decisions.md#086--bound-each-output-to-one-pending-presentation)).

The [paired timing experiment](../../decisions.md#092--test-pacing-at-the-final-output-switch) leaves the view free to render and tests a bounded wait just before switching a staged image. The normal path submits immediately.

**Presentation.** The [paired grid](../../decisions.md#087--present-complete-images-through-virtio-gpu-2d) groups window damage and trusted decorations into one update. The scene [collects staging and commit asynchronously](../../decisions.md#090--keep-output-staging-and-commit-asynchronous), so it can revoke focus during a delayed read or switch. Staging releases the retained fronts. Acknowledgement requires the fenced transfer, scanout switch and flush. The legacy Bochs path still writes directly to visible memory. The [60 Hz software check](../../../manual/18-roadmap-and-limits.md#181-the-v010-release) passed with KVM and the interactive Vulkan presenter. It measures delivery to the host window. Physical scanout remains unverified.

**Focus belongs to the compositor.** Keyboard selection names a [live window](../../decisions.md#105--select-windows-by-lifetime). Pointer selection uses a separate hit test. The compositor starts a fresh input interval only after the display accepts the selected window's frame ([ADR 060](../../decisions.md#060--activate-input-after-the-selected-frame)). It draws focus cues itself, so a stalled renderer cannot block switching windows ([ADR 065](../../decisions.md#065--keep-window-control-independent-of-renderer-progress)).

**Recovery.** If the compositor fails, applications keep running. The desktop supervisor keeps the last committed layout, starts a replacement through init, gives surviving views fresh paint grants and asks for complete redraws ([compositor recovery](../../hardware-profiles.md#compositor-failure-recovery)).

```mermaid
sequenceDiagram
    participant I as Init
    participant D as Desktop supervisor
    participant In as Input service
    participant C2 as New compositor
    participant V as Terminal views
    Note over I: the compositor exits
    In->>In: sees the closure, stops delivery, drops stale input
    I->>D: exit report for that exact instance
    D->>I: replace that compositor instance
    I->>C2: start with fresh grants
    D->>C2: the last committed layout
    D->>V: fresh paint grants, request complete frames
    V->>C2: complete frames
    Note over In: input stays off until the user<br/>refocuses with Ctrl+]
```

### Window management

The normal desktop shows two terminals in fixed positions. The rules for a general desktop are accepted, and separate diagnostics exercise them, mostly with synthetic windows, input and display results:

| Area | What runs today |
|---|---|
| Selecting a window | The two-window grid [selects by name](../../../../user/compositor/selection.odin). Pointer targeting runs only in the [routing diagnostic](../../../../user/compositor/routing_probe.odin). |
| Final image | A [headless probe](../../../../user/init/render_probe.odin) combines separate images in an isolated renderer. The paired grid keeps its specialized display protocol. |
| Buffer budgets | A [Q35 diagnostic](../../../../user/init/budget_probe.odin) reserves kernel objects and memory before use. The paired desktop still has one image object per sender. |
| Moving and resizing | A [controller diagnostic](../../../../user/compositor/geometry.odin) tracks proposals, previews and confirmation. |
| Closing | Ctrl+W [detaches a terminal](../../../../user/compositor/desktop.odin). Asking an application to close runs only in a [diagnostic](../../../../user/compositor/lifetime_probe.odin). |
| Placement | A [controller model](../../../../user/compositor/placement.odin) keeps windows reachable on one screen area. Floating and tiling run as a round trip on a separate test scene. |

### Text

Zosimos owns text layout. HarfBuzz shapes contextual text behind a replaceable interface, today only in a [separate diagnostic](../../../../tools/test_terminal_shaping.py) ([ADR 032](../../decisions.md#032--keep-text-layout-native-and-the-shaper-replaceable)).

### Accelerated direction

Native user-space GPU services, staged from Virtio-GPU 2D to virtualized Vulkan (Venus), then a Radeon 780M and an RTX 5060 Ti. Vulkan 1.3 is the first accelerated baseline. Vulkan stays out of kernel calls and the window protocol, so a future Zosimos rendering API remains possible ([HW-11, HW-12, HW-13](../../hardware-profiles.md#graphics-and-display)).

## Design decisions

| Record | Choice |
|---|---|
| [HW-10](../../hardware-profiles.md#graphics-and-display) | Qualify graphics by profile. Production desktops need accelerated composition, per-display scaling and dynamic graphics memory budgets. |
| [HW-11](../../hardware-profiles.md#surface-buffer-transport) | One presentation contract for shared buffers and bounded copies. Vulkan 1.3 for the first accelerated path. |
| [HW-12](../../hardware-profiles.md#gpu-driver-strategy), [HW-13](../../hardware-profiles.md#gpu-hardware-sequence) | Native user-space GPU services. Staged hardware sequence. |
| [HW-14](../../hardware-profiles.md#display-server-and-compositor) | One system compositor per session with replaceable desktop shells. Screen capture needs consent, a visible indicator and revocation. |
| [HW-15](../../hardware-profiles.md#hardware-acceleration) | Keep the desktop responsive during background GPU compute. Qualify media engines separately and require profiling and measured benefit for each optimization. |
| [ADR 087](../../decisions.md#087--present-complete-images-through-virtio-gpu-2d), [088](../../decisions.md#088--transfer-window-damage-in-bulk), [090](../../decisions.md#090--keep-output-staging-and-commit-asynchronous) | Stage changed regions on a hidden resource and acknowledge the complete switch independently of buffer release. |
| [ADR 089](../../decisions.md#089--verify-presentation-by-displayed-content), [103](../../decisions.md#103--integrate-the-host-window-with-the-guest-keyboard), [104](../../decisions.md#104--ship-one-paired-kit-with-two-host-windows) | Qualify the interactive window by content. Ship one paired guest with two host window options. |
| [ADR 105](../../decisions.md#105--select-windows-by-lifetime) | A window has its own identity, separate from its process, buffers and position. Keyboard and pointer selection are separate. |
| [ADR 106](../../decisions.md#106--present-final-pixels-from-the-isolated-renderer), [110](../../decisions.md#110--grant-the-renderer-independent-read-access-to-surfaces) | An isolated renderer reads each source through its own grant and gives the display service only finished pixels. |
| [ADR 107](../../decisions.md#107--budget-protected-window-buffers-on-demand), [109](../../decisions.md#109--bound-protected-allocation-and-recovery-work), [112](../../decisions.md#112--share-desktop-capacity-and-protect-essential-operations) | Reserve a whole change before showing any of it. Protect capacity for input, recovery and returning to a terminal. Bound each preparation step. |
| [ADR 108](../../decisions.md#108--move-retained-images-and-adapt-resize-work), [114](../../decisions.md#114--adapt-resize-feedback-while-waiting-for-content) | Move the retained image. Allow one resize proposal in flight per window, with a clipped preview or an outline meanwhile. A preview grants no input. |
| [ADR 111](../../decisions.md#111--close-a-window-independently-of-its-process) | Closing a window, detaching a session and quitting a program are separate operations. The application may ask to save or cancel. |
| [ADR 113](../../decisions.md#113--keep-partially-visible-windows-reachable) | Keep a usable title grip visible and provide a trusted way to bring any window back. |
| [ADR 115](../../decisions.md#115--switch-floating-and-tiling-across-the-session), [116](../../decisions.md#116--make-tiling-policy-replaceable) | One action switches the session between floating and tiling. Layout programs only propose geometry, and the controller validates it. |
| [Compositor recovery](../../hardware-profiles.md#compositor-failure-recovery) | Rebuild the scene from live clients and the last committed layout. |
| [ADR 032](../../decisions.md#032--keep-text-layout-native-and-the-shaper-replaceable) | Zosimos owns text layout. HarfBuzz shapes text behind a replaceable interface. |
| [ADR 036](../../decisions.md#036--version-terminal-snapshots-and-redraw-changed-regions) | Redraw only changed regions, checked against the last presented frame. |
| [ADR 039](../../decisions.md#039--allocate-private-memory-separately-at-launch), [ADR 060](../../decisions.md#060--activate-input-after-the-selected-frame), [ADR 061](../../decisions.md#061--contain-repeated-view-failures), [ADR 065](../../decisions.md#065--keep-window-control-independent-of-renderer-progress) | Private surface memory. Input activates after the selected frame. Failed views stay contained. Window control never waits for a renderer. |

## Missing and open

- **Window management.** The normal desktop cannot move, resize, tile or overlap windows. Live applications, interactive controls and performance under load remain untested.
- **Acceleration.** No guest GPU acceleration, guest Vulkan or shared client surfaces.
- **Displays.** No multiple monitors or scaling.
- **Text.** No production fonts or fallback. Shaped and flowing text still redraws fully.
- **Desktop.** No desktop shells or screen capture.
- **Memory.** The [two-window budget](../../../manual/11-graphics-and-display.md#116-memory-budget) is fixed. With both views running the paired grid uses 670 pages for images and their tables. Bochs allocates 668 pages in the scene alone.

## Related topics

[10 · Device discovery and drivers](../b-hardware/10-device-discovery-and-drivers.md) · [26 · Console, terminal and shell](26-console-terminal-and-shell.md) · [28 · Input](28-input.md) · [36 · Reliability and recovery](../g-lifecycle/36-reliability-and-recovery.md)

## Where to look

- **Source.** [`user/display/`](../../../../user/display/), [`user/compositor/`](../../../../user/compositor/), [`shared/render/`](../../../../shared/render/), [`shared/shape/`](../../../../shared/shape/).
- **Tests.** [`tools/test_display.py`](../../../../tools/test_display.py), [`user/compositor/damage_test.odin`](../../../../user/compositor/damage_test.odin).
- **Manual.** [Graphics and display](../../../manual/11-graphics-and-display.md), [The view](../../../manual/12-terminal-and-input.md#127-the-view).
