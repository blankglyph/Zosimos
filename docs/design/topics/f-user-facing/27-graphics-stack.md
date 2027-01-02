# 27 · Graphics stack

[Design by topic](../README.md) › [F · User-facing](README.md) · Previous: [26 · Console, terminal and shell](26-console-terminal-and-shell.md) · Next: [28 · Input](28-input.md)

**Status: Partial.** A software compositor runs two terminal windows over the boot framebuffer or Virtio-GPU 2D. The persistent paired desktop can add one installed application window. The [release](../../../guides/getting-started.md) uses paired Virtio-GPU 2D with Vulkan or GTK on the host. Current paired builds support moving and resizing by pointer and keyboard. Tiling remains diagnostic. Guest acceleration and multiple displays remain design only.

## Overview

A graphics stack has these layers:

- **Display control.** Choosing modes and scanning out pixels.
- **GPU drivers.** Running rendering commands.
- **A rendering API** such as Vulkan.
- **A compositor.** Combines each application's window *surface* into the final screen and decides which window is on top and focused.
- **Toolkits** on top, which draw buttons and text.

The compositor controls the visible scene and selects the keyboard target. The [input service](28-input.md) reads the keys and checks delivery authority.

## How it works

**Pipeline today** ([manual 11](../../../manual/11-graphics-and-display.md)):

1. The [display service](../../../../user/display/main.odin) owns the two Virtio-GPU resources on the paired grid or the boot framebuffer on Bochs. It accepts PRESENT requests.
2. The [compositor](../../../../user/compositor/experiment.odin) retains a front image for each window. On the paired grid each view owns its working image. On Bochs the compositor owns both images per window in [private launch memory](../../decisions.md#039--allocate-private-memory-separately-at-launch).
3. Each terminal view reads its session's snapshot, renders bitmap text and uses its PAINT grant to submit changes.
4. The compositor draws trusted decorations, including the header, focus accent and caret. On the fixed grid it submits changed regions. On the [floating desktop](../../../guides/desktop.md) it sends ordered layers to an [isolated renderer](../../../../user/compositor/worker.odin). The renderer stages the complete image. Only the compositor can ask the display to switch to it.

```mermaid
flowchart LR
    S["Terminal session<br/>text and caret"] -->|"versioned snapshot"| V["Terminal view<br/>draws the bitmap font"]
    V -->|"PAINT image or tiles"| C["Compositor<br/>retained fronts,<br/>trusted decorations"]
    C -->|"PRESENT · fixed grid"| D["Display service"]
    C -->|"COMPOSE · floating windows"| R["Renderer"]
    R -->|"STAGE_PIXELS"| D
    C -->|"PRESENT · arm and switch"| D
    D --> FB[("Framebuffer<br/>or Virtio-GPU")]
```

**Buffer lifetime.** The Bochs grid copies each paint request into private storage before replying. The [paired grid](../../decisions.md#088--transfer-window-damage-in-bulk) lends read-only access to the working image and then to the retained fronts. A separate [Q35 diagnostic](../../../../user/init/frame_probe.odin) hands protected images between processes. Each allocation becomes reusable after its own final read. The copied output can outlive its source ([ADR 084](../../decisions.md#084--use-protected-memory-objects-and-bounded-copies), [ADR 085](../../decisions.md#085--release-each-buffer-after-its-last-use)).

**Scheduling.** All windows share one outstanding presentation on the output. The sessions retain the newest logical state while a renderer is busy. A test view can defer reading that state until the next estimated deadline ([ADR 086](../../decisions.md#086--bound-each-output-to-one-pending-presentation)).

The [paired timing experiment](../../decisions.md#092--test-pacing-at-the-final-output-switch) leaves the view free to render and tests a bounded wait just before switching a staged image. The normal path submits immediately.

**Presentation.** The [paired grid](../../decisions.md#087--present-complete-images-through-virtio-gpu-2d) switches window content and decorations together. The scene [collects staging and commit asynchronously](../../decisions.md#090--keep-output-staging-and-commit-asynchronous), so it can revoke focus during a delayed read or switch. Staging releases the retained fronts. Acknowledgement requires the fenced transfer, scanout switch and flush. The legacy Bochs path still writes directly to visible memory. The [60 Hz software check](../../../manual/18-roadmap-and-limits.md#181-the-v010-release) passed with KVM and the interactive Vulkan presenter. It measures delivery to the host window. Physical scanout remains unverified.

**Focus belongs to the compositor.** Keyboard selection names a [live window](../../decisions.md#105--select-windows-by-lifetime). Pointer selection uses a separate hit test. The compositor starts a fresh input interval only after the display accepts the selected window's frame ([ADR 060](../../decisions.md#060--activate-input-after-the-selected-frame)). It draws focus cues itself, so a stalled renderer cannot block switching windows ([ADR 065](../../decisions.md#065--keep-window-control-independent-of-renderer-progress)).

**Recovery.** If the compositor fails, applications keep running. The desktop supervisor starts a replacement through init, gives surviving views fresh paint grants and asks for complete redraws. It uses the last [confirmed layout it collected](../../decisions.md#129--checkpoint-the-layout-that-reached-the-display) if still valid. A change can reach the screen just before a failure and be missing from that record. See [layout recovery](../../../manual/11-graphics-and-display.md#115-layout-and-compositor-recovery).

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
    D->>C2: last valid layout or built-in placement
    D->>V: fresh paint grants, request complete frames
    V->>C2: complete frames
    Note over In: input stays off until the user<br/>refocuses with Ctrl+]
```

### Window management

The paired desktop supports two floating terminals. The smaller fixed grid remains usable when the larger buffers cannot be reserved. General application and multi-window policies still need separate verification.

| Area | What runs today |
|---|---|
| Selecting a window | The two-window grid [selects by name](../../../../user/compositor/selection.odin). The [paired scene](../../../../user/compositor/live_point.odin) also tests pointer hits against confirmed content. The [routing diagnostic](../../../../user/compositor/routing_probe.odin) uses synthetic input. |
| Final image | On the floating path the [scene](../../../../user/compositor/composition.odin) submits both retained layers to one isolated renderer and confirms the final display switch. |
| Buffer budgets | A [Q35 diagnostic](../../../../user/init/budget_probe.odin) reserves kernel objects and memory before use. The paired desktop still has one image object per sender. |
| Moving and resizing | [Keyboard adjustment](../../../../user/compositor/window_controls.odin) and [pointer gestures](../../../../user/compositor/live_frame.odin) share geometry, size negotiation and display confirmation. |
| Closing | Ctrl+W or **Close** in the title menu [detaches a terminal](../../../../user/compositor/desktop.odin). Asking an application to close runs only in a [diagnostic](../../../../user/compositor/lifetime_probe.odin). |
| Placement | A [new terminal](../../../../user/compositor/window_placement.odin) fits inside the display and avoids an arranged peer where possible. **Other** in the title menu and Ctrl+] can raise a fully covered peer. The [task strip](../../../../user/compositor/task_strip.odin) or Alt+Tab retrieves even a minimized peer. [Recovery](../../../../user/compositor/task_recovery.odin) uses confirmed positions and current terminal sizes. |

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
| [ADR 176](../../decisions.md#176--share-accelerators-fairly-and-bound-interactive-preference) | Bound the work that can delay presentation. Advance an imminent visible response within the job's share while background work progresses. |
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

- **Window management.** The [paired tests](../../../../tools/test_floating.py) cover movement, resizing and overlap for two terminals. [Tiling](../../../guides/window-layout.md) remains diagnostic. The [installed window tests](../../../../tools/test_window_scene.py) add one application beside the terminals. More application windows are unsupported and performance under load remains unverified.
- **Acceleration.** No guest GPU acceleration, guest Vulkan or shared client surfaces. [Sharing](../../../manual/11-graphics-and-display.md#sharing-accelerators) needs per-device checks of interference, progress and recovery.
- **Displays.** No multiple monitors or scaling.
- **Text.** No production fonts or fallback. Shaped and flowing text still redraws fully.
- **Desktop.** No desktop shells or screen capture.
- **Memory.** The [two-window budget](../../../manual/11-graphics-and-display.md#116-memory-budget) protects essential input and recovery first. The fixed paired grid uses 670 pages for images and their tables with both views running. The floating renderer needs a separate reservation.

## Related topics

[10 · Device discovery and drivers](../b-hardware/10-device-discovery-and-drivers.md) · [26 · Console, terminal and shell](26-console-terminal-and-shell.md) · [28 · Input](28-input.md) · [36 · Reliability and recovery](../g-lifecycle/36-reliability-and-recovery.md)

## Where to look

- **Source.** [`user/display/`](../../../../user/display/), [`user/compositor/`](../../../../user/compositor/), [`shared/render/`](../../../../shared/render/), [`shared/shape/`](../../../../shared/shape/).
- **Tests.** [Display](../../../../tools/test_display.py), [damage tracking](../../../../user/compositor/damage_test.odin), [overlap and resize](../../../../tools/test_floating.py), [window controls](../../../../tools/test_window_controls.py), [switching and layout recovery](../../../../tools/test_tasks.py).
- **Manual.** [Graphics and display](../../../manual/11-graphics-and-display.md), [The view](../../../manual/12-terminal-and-input.md#127-the-view).

<!-- decision-index -->
## Decision coverage

[Code, checks and obligations](../../coverage.md) · Run `python3 tools/decisions.py lookup topic:27` for the full list.

**Live**

- [028 · Separate each terminal session from its view](../../decisions.md#028--separate-each-terminal-session-from-its-view)
- [031 · Freeze the v0.1.0 MVP](../../decisions.md#031--freeze-the-v010-mvp)
- [035 · Separate exit monitoring from desktop recovery policy](../../decisions.md#035--separate-exit-monitoring-from-desktop-recovery-policy)
- [036 · Version terminal snapshots and redraw changed regions](../../decisions.md#036--version-terminal-snapshots-and-redraw-changed-regions)
- [039 · Allocate private memory separately at launch](../../decisions.md#039--allocate-private-memory-separately-at-launch)
- [060 · Activate input after the selected frame](../../decisions.md#060--activate-input-after-the-selected-frame)
- [061 · Contain repeated view failures](../../decisions.md#061--contain-repeated-view-failures)
- [065 · Keep window control independent of renderer progress](../../decisions.md#065--keep-window-control-independent-of-renderer-progress)
- [078 · Require a live storage barrier before guest power changes](../../decisions.md#078--require-a-live-storage-barrier-before-guest-power-changes)
- [082 · Retry a stopped desktop through the boot devices](../../decisions.md#082--retry-a-stopped-desktop-through-the-boot-devices)
- [083 · Contain session loss to one terminal](../../decisions.md#083--contain-session-loss-to-one-terminal)
- [086 · Bound each output to one pending presentation](../../decisions.md#086--bound-each-output-to-one-pending-presentation)
- [087 · Present complete images through Virtio-GPU 2D](../../decisions.md#087--present-complete-images-through-virtio-gpu-2d)
- [088 · Transfer window damage in bulk](../../decisions.md#088--transfer-window-damage-in-bulk)
- [090 · Keep output staging and commit asynchronous](../../decisions.md#090--keep-output-staging-and-commit-asynchronous)
- [091 · Qualify graphical performance on KVM](../../decisions.md#091--qualify-graphical-performance-on-kvm)
- [095 · Qualify paired output on a separate persistent candidate](../../decisions.md#095--qualify-paired-output-on-a-separate-persistent-candidate)
- [102 · Bound latest-ready presentation on the host](../../decisions.md#102--bound-latest-ready-presentation-on-the-host)
- [103 · Integrate the host window with the guest keyboard](../../decisions.md#103--integrate-the-host-window-with-the-guest-keyboard)

**Partial**

- [024 · Qualify hardware by profile](../../decisions.md#024--qualify-hardware-by-profile)
- [027 · Manage installations in user space](../../decisions.md#027--manage-installations-in-user-space)
- [030 · Support grid and flowing terminal sessions](../../decisions.md#030--support-grid-and-flowing-terminal-sessions)
- [034 · Run a dedicated input service per graphical session](../../decisions.md#034--run-a-dedicated-input-service-per-graphical-session)
- [038 · Let the session control grid resizing](../../decisions.md#038--let-the-session-control-grid-resizing)
- [040 · Bind input generations to authorized targets](../../decisions.md#040--bind-input-generations-to-authorized-targets)
- [084 · Use protected memory objects and bounded copies](../../decisions.md#084--use-protected-memory-objects-and-bounded-copies)
- [085 · Release each buffer after its last use](../../decisions.md#085--release-each-buffer-after-its-last-use)
- [089 · Verify presentation by displayed content](../../decisions.md#089--verify-presentation-by-displayed-content)
- [104 · Ship one paired kit with two host windows](../../decisions.md#104--ship-one-paired-kit-with-two-host-windows)
- [105 · Select windows by lifetime](../../decisions.md#105--select-windows-by-lifetime)
- [106 · Present final pixels from the isolated renderer](../../decisions.md#106--present-final-pixels-from-the-isolated-renderer)
- [107 · Budget protected window buffers on demand](../../decisions.md#107--budget-protected-window-buffers-on-demand)
- [108 · Move retained images and adapt resize work](../../decisions.md#108--move-retained-images-and-adapt-resize-work)
- [109 · Bound protected allocation and recovery work](../../decisions.md#109--bound-protected-allocation-and-recovery-work)
- [110 · Grant the renderer independent read access to surfaces](../../decisions.md#110--grant-the-renderer-independent-read-access-to-surfaces)
- [111 · Close a window independently of its process](../../decisions.md#111--close-a-window-independently-of-its-process)
- [112 · Share desktop capacity and protect essential operations](../../decisions.md#112--share-desktop-capacity-and-protect-essential-operations)
- [113 · Keep partially visible windows reachable](../../decisions.md#113--keep-partially-visible-windows-reachable)
- [114 · Adapt resize feedback while waiting for content](../../decisions.md#114--adapt-resize-feedback-while-waiting-for-content)
- [119 · Switch individual windows in activation order](../../decisions.md#119--switch-individual-windows-in-activation-order)
- [124 · Adjust windows from the keyboard](../../decisions.md#124--adjust-windows-from-the-keyboard)
- [125 · Recover the desktop independently of its layout policy](../../decisions.md#125--recover-the-desktop-independently-of-its-layout-policy)
- [127 · Reconcile presentation after window closure](../../decisions.md#127--reconcile-presentation-after-window-closure)
- [128 · Keep window selection independent of layout progress](../../decisions.md#128--keep-window-selection-independent-of-layout-progress)
- [129 · Checkpoint the layout that reached the display](../../decisions.md#129--checkpoint-the-layout-that-reached-the-display)
- [130 · Secure capacity through resource owners](../../decisions.md#130--secure-capacity-through-resource-owners)
- [151 · Check physical ranges and live claims together](../../decisions.md#151--check-physical-ranges-and-live-claims-together)
- [152 · Size frame stacks by admitted memory](../../decisions.md#152--size-frame-stacks-by-admitted-memory)
- [153 · Map managed RAM through a sparse supervisor region](../../decisions.md#153--map-managed-ram-through-a-sparse-supervisor-region)
- [154 · Limit device addresses to verified paths](../../decisions.md#154--limit-device-addresses-to-verified-paths)
- [155 · Preserve independent evidence for each regression case](../../decisions.md#155--preserve-independent-evidence-for-each-regression-case)
- [157 · Recover a stalled pointer without replaying input](../../decisions.md#157--recover-a-stalled-pointer-without-replaying-input)
- [158 · Keep a spare pointer available on paired Q35](../../decisions.md#158--keep-a-spare-pointer-available-on-paired-q35)
- [159 · Recover the desktop with a standby keyboard](../../decisions.md#159--recover-the-desktop-with-a-standby-keyboard)
- [161 · Let the scene controller collect pending targeting questions](../../decisions.md#161--let-the-scene-controller-collect-pending-targeting-questions)
- [163 · Keep the live command visible during scrollback](../../decisions.md#163--keep-the-live-command-visible-during-scrollback)
- [164 · Acknowledge host input interruptions independently](../../decisions.md#164--acknowledge-host-input-interruptions-independently)
- [165 · Warn outside a failed guest display](../../decisions.md#165--warn-outside-a-failed-guest-display)
- [166 · Bound v0.2.0 to one desktop and an installed editor](../../decisions.md#166--bound-v020-to-one-desktop-and-an-installed-editor)
- [168 · Share window records across terminal and application owners](../../decisions.md#168--share-window-records-across-terminal-and-application-owners)
- [169 · Keep one exact native ABI and version application interfaces separately](../../decisions.md#169--keep-one-exact-native-abi-and-version-application-interfaces-separately)
- [170 · Protect complete RGB24 application images and recovery capacity](../../decisions.md#170--protect-complete-rgb24-application-images-and-recovery-capacity)
- [171 · Account for work in hierarchical resource groups](../../decisions.md#171--account-for-work-in-hierarchical-resource-groups)
- [175 · Back committed memory and reclaim idle caches by agreement](../../decisions.md#175--back-committed-memory-and-reclaim-idle-caches-by-agreement)
- [180 · Use an immediate-mode API with selectively retained state](../../decisions.md#180--use-an-immediate-mode-api-with-selectively-retained-state)
- [181 · Select a replacement before resolving unsaved work](../../decisions.md#181--select-a-replacement-before-resolving-unsaved-work)
- [184 · Combine exact filename entry with optional browsing](../../decisions.md#184--combine-exact-filename-entry-with-optional-browsing)
- [185 · Run the system picker independently of the file manager](../../decisions.md#185--run-the-system-picker-independently-of-the-file-manager)
- [186 · Protect interactive progress during slow operations](../../decisions.md#186--protect-interactive-progress-during-slow-operations)
- [HW-08 · Minimum memory](../../hardware-profiles.md#accepted-choices)
- [HW-10 · Graphics, resolution, memory](../../hardware-profiles.md#accepted-choices)
- [HW-11 · Graphics API, Vulkan version, surface transport](../../hardware-profiles.md#accepted-choices)
- [HW-12 · GPU driver strategy](../../hardware-profiles.md#accepted-choices)
- [HW-13 · GPU hardware](../../hardware-profiles.md#accepted-choices)
- [HW-14 · Display server and compositor, recovery, focus, keyboard, input service placement](../../hardware-profiles.md#accepted-choices)

**Diagnostic**

- [032 · Keep text layout native and the shaper replaceable](../../decisions.md#032--keep-text-layout-native-and-the-shaper-replaceable)
- [092 · Test pacing at the final output switch](../../decisions.md#092--test-pacing-at-the-final-output-switch)
- [093 · Trace host delivery by content](../../decisions.md#093--trace-host-delivery-by-content)
- [094 · Keep OpenGL on the QEMU host](../../decisions.md#094--keep-opengl-on-the-qemu-host)
- [096 · Measure the persistent candidate with an ordinary application](../../decisions.md#096--measure-the-persistent-candidate-with-an-ordinary-application)
- [097 · Trace the installed workload on the host](../../decisions.md#097--trace-the-installed-workload-on-the-host)
- [098 · Evaluate a separate host presenter](../../decisions.md#098--evaluate-a-separate-host-presenter)
- [099 · Screen host Vulkan before interactive qualification](../../decisions.md#099--screen-host-vulkan-before-interactive-qualification)
- [100 · Qualify per-output timing before pacing](../../decisions.md#100--qualify-per-output-timing-before-pacing)
- [101 · Select ready windows before staging](../../decisions.md#101--select-ready-windows-before-staging)
- [115 · Switch floating and tiling across the session](../../decisions.md#115--switch-floating-and-tiling-across-the-session)
- [116 · Make tiling policy replaceable](../../decisions.md#116--make-tiling-policy-replaceable)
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
- [178 · Reserve timed service and verify end-to-end bounds separately](../../decisions.md#178--reserve-timed-service-and-verify-end-to-end-bounds-separately)
- [179 · Negotiate complete resource configurations for each job](../../decisions.md#179--negotiate-complete-resource-configurations-for-each-job)
- [189 · Compose capabilities per application action](../../decisions.md#189--compose-capabilities-per-application-action)
- [191 · Admit terminals and applications by available resources](../../decisions.md#191--admit-terminals-and-applications-by-available-resources)
- [HW-07 · Unified memory · Design objective](../../hardware-profiles.md#accepted-choices)
- [HW-15 · Hardware acceleration](../../hardware-profiles.md#accepted-choices)

<!-- /decision-index -->
