# 11 · Graphics and display

When a command prints a line, the terminal view turns the text into pixels. This is **rendering**. The compositor decides how windows overlap. On the [floating desktop](../guides/desktop.md), a separate worker combines the visible parts of those images into one desktop. This is **composition**. The display service updates the image the device presents, called the **scanout**. Separate processes handle these three jobs.

The guest draws on the CPU. The paired Virtio grid can lend protected window images to the compositor for bulk reads. The older Bochs path sends pixels in messages. On the default KVM profile, a host application uses Vulkan to present the guest’s finished image in a window. Guest applications still draw without a Vulkan API.

Source: [`shared/protocol/display.odin`](../../shared/protocol/display.odin), [`user/display/`](../../user/display/), [`shared/terminal/display.odin`](../../shared/terminal/display.odin), [`user/compositor/`](../../user/compositor/). See the [display tests](16-testing.md#165-display-and-graphical-scenarios). Decisions: [ADR 024](../design/decisions.md#024--qualify-hardware-by-profile), [HW-10 to HW-14](../design/hardware-profiles.md#graphics-and-display), [ADR 036](../design/decisions.md#036--version-terminal-snapshots-and-redraw-changed-regions), [ADR 039](../design/decisions.md#039--allocate-private-memory-separately-at-launch).

```mermaid
flowchart LR
    subgraph Serial["Serial boot with a display"]
        CON["console<br/>text grid"] -- "PRESENT" --> DSP1["display service"]
    end
    subgraph Grid["Graphical boot"]
        VIEW["terminal view<br/>renders a snapshot"] -- "PAINT" --> SCENE["compositor<br/>retained fronts"]
        SCENE -- "PRESENT · arm and switch" --> DSP2["display service"]
        SCENE -- "COMPOSE · ordered layers" --> WORKER["floating renderer"]
        WORKER -- "STAGE_PIXELS" --> DSP2
        SCENE -- "PRESENT · fixed grid" --> DSP2
    end
    DSP1 --> FB1[("scanout")]
    DSP2 --> FB2[("scanout")]
```

## 11.1 The display protocol

The display service receives **PRESENT (5)** with a value reply and no endpoint offers. The paired grid can offer a CPU image through an explicit [call or submission](../../shared/abi/bulk.odin). A client never supplies an address.

| Request payload | Meaning | Reply |
|---|---|---|
| Empty on the original services, bytes `03 00` on the paired grid | Query the visible size | 0 with 8 bytes: width and height as two little-endian `u32` |
| `Rect` (16 bytes: x, y, width, height as `u32`) + one RGB triple | Fill the rectangle with one colour | 0, empty |
| `Rect` + exactly width × height RGB triples, row by row | Copy a tile | 0, empty |
| [Bulk_Output](../../shared/protocol/bulk.odin) with a read-only offer on the paired grid | Stage the changed body regions | 0, empty |
| [Output_Batch](../../shared/protocol/bulk.odin) with a read-only offer | Stage up to two windows and trusted cues | 0, empty after releasing the image |
| Bytes `03 01` on the paired grid only | Commit the pending output | 0, empty after the final fence |
| [Final_Image](../../shared/protocol/floating.odin) with `Arm` on the floating desktop | Reserve the hidden image for one frame ID | 0, empty |
| `Final_Image` with `Switch` | Publish that filled image with its cursor update | 0, empty after the final fence |

Between `Arm` and `Switch`, the [worker](../../user/compositor/worker.odin) calls **STAGE_PIXELS** with the frame ID, a base ID, a bounded changed rectangle and a read-only offer of the entire finished image. A matching confirmed base allows the service to repair the older backing and convert just that rectangle. Without that history it converts the whole image. The [display](../../user/display/final.odin) accepts one fill for the armed ID. The worker has no PRESENT endpoint. A successful fill releases the borrowed pixels and leaves the visible image unchanged.

At most **165** RGB triples fit after the rectangle ((512 − 16) / 3), so the legacy Bochs path sends large areas as fills or as many small tiles. The service rejects the whole request with INVALID, before changing any pixel, if the rectangle is empty or extends beyond the screen, the pixel count is neither 1 nor width × height, or any endpoint offer is attached. Both display backends accept this rectangle format. The Bochs grid adds a frame trailer ([11.4](#114-the-compositor)).

Two related methods exist for set-up:

| Method | Holder | Purpose |
|---|---|---|
| DISPLAY_READY (6) | A replacement display service, on `os.display_setup` | Offer a fresh PRESENT endpoint to the console. |
| CONSOLE_READY (4) | The console, on `os.console_setup` | Signal completion of setup with no offers. |

## 11.2 The display service

The [display service](../../user/display/main.odin) is the **only** task with the scanout mapping. It reads the layout from its startup record or the Virtio device. It validates one PRESENT request at a time, converts RGB triples to RGBX or BGRX and leaves pitch padding untouched. The serial Virtio-GPU backend additionally uploads and flushes each changed rectangle (see [Devices](10-devices-and-drivers.md#1011-display-service)).

Ordinary programs cannot reach the display: they receive no display endpoint and no layout, and a direct store to `0x60000000` faults. The display tests check this with the `probe` and `fault display` programs.

### Paired scanout

[`make run-mvp`](../guides/getting-started.md#choose-a-window) with persistent storage and [`make run-virtio-grid`](../../tools/virtio_grid.py) with volatile storage both select [ADR 087](../design/decisions.md#087--present-complete-images-through-virtio-gpu-2d) on the trusted Q35 fixture. The paired service and its callers check the two-byte versioned query before drawing. An incompatible query fails. The desktop can request dimensions. The scene submits a full background first. The fixed grid groups ready window changes with trusted header and caret updates in one batch. The persistent kit normally reserves a [floating renderer](#bulk-composition) to stage complete images instead.

On boot and reset the [paired driver](../../user/display/virtio.odin) checks that output zero is enabled and reports a usable preference. It creates 1920 × 1080 resources even if the host window changes size and checks the layout against each 8 MiB backing. The single-resource diagnostic still validates the reported dimensions directly.

The [driver](../../user/display/scanout_pair.odin) keeps two guest backings and two corresponding host resources. A body or tile reply confirms staging only. After replying to a successful paired final image switch, the driver copies a large partial change (at least 65,536 pixels) into the newly hidden guest backing. That can save work on a subsequent small edit but costs an extra copy if the next picture overwrites those pixels. Otherwise the first partial write copies only the exposed spans of the previous change. Both paths restore the cursor underlay before painting. The host resource still needs the complete repair. The transfer covers the bounding rectangle of that repair and the new changes. Only the latter carry forward. This can include untouched pixels when changes lie far apart. A full fill replaces abandoned work. An invalid tile requires a new full fill.

Commit sends one transfer to the hidden resource, one scanout change and a full flush, each with its own fence. The scene serves focus controls while awaiting the reply. Only then can it acknowledge the windows and check selection. The driver can sleep on MSI-X while the device works. After acknowledging an interrupt it checks the used index again. Before accepting a completion it verifies the descriptor, response length, response type and fence ID. Device completion gives no timestamp for physical refresh.

Each paired command has a 500 ms wait limit. Only the five [initial setup](../../user/display/main.odin) commands get one final used-index read on expiry. This can recover a lost interrupt. The [driver](../../user/display/virtio.odin) accepts only the exact completion described above. It cannot tell when the device finished. Empty or unexpected slots, stale fences and closed interrupt handles fail setup. Presentation and reset still fail on expiry.

[Init](../../user/init/main.odin) starts the display service and then starts storage before [asking for the screen size](../../user/init/desktop.odin). Its [two-second deadline](../../user/init/probe.odin) starts after it submits that question. The five setup commands can already be in progress. Each has its own wait, and none extends init’s deadline. If the wait reports both a ready answer and expiry, init collects the result but declines to start the keyboard service and desktop. Finishing setup alone does not establish that the desktop started.

[Closing Control](../../kernel/capability.odin) alone leaves a running service alive. During paired admission init holds a separate termination right per pending owner. A successful size or keyboard reply does not commit the grid. The [kernel checks both owners together](../design/decisions.md#148--separate-driver-ownership-from-coordination) before publishing BA. On refusal, it stops unadmitted drivers and collects their exact completions, including a concurrent exit. The kernel [detaches the device](../../kernel/device.odin) and quarantines DMA pages. Init retires the display launch reservation. On acceptance it drops the temporary rights before starting the grid. See [boot reports](03-boot.md#310-interrupt-controllers-and-timers).

The service can try one [local reset](10-devices-and-drivers.md#local-recovery-before-exit) per boot during presentation. It checks the grant before the reset and waits up to one second for acknowledgement. Only after confirmation and a second grant check does it clear the queue. It retains increasing fence IDs, verifies the mode and rebuilds the host images with full transfers on successive switches. A reset can temporarily blank the display. If recovery fails, it exits without acknowledging the caller. Init parks input. Both backings stay pinned until reboot. A switch can reach the host before the flush acknowledgement is lost. The last image can still show a teal title bar and text cursor even though input has stopped. A surviving driver can present the full [F12 recovery notice](09-init-and-supervision.md#911-display-recovery) independently of the scene.

After the first prompt, [loss of the only paired display](../design/decisions.md#165--warn-outside-a-failed-guest-display) produces an independent launcher warning. Zosimos GTK and Vulkan release any mouse capture and keep a warning over the last picture even after reconnecting. The keyboard-only QEMU window relies on the launcher. The VM can finish work already in progress. It cannot confirm a save through a frozen screen.

## 11.3 Console mirroring and display recovery

On a **serial boot with a display** (`make run-serial-display`), the console is the only display client. It keeps its own text grid in a [`terminal.Terminal`](../../shared/terminal/display.odin) and redraws only what changes:

- At connection it queries the screen size and lays out a grid of 13 × 28-pixel cells with margins (at 1920 × 1080: 141 columns × 34 rows), a header with the ☿ mark, the title `Zosimos Terminal` and the status `Serial input`.
- After each accepted WRITE it draws exactly the accepted bytes. Carriage return, line feed and backspace move the cursor. Other bytes outside printable ASCII appear as `?`. Wrapping is delayed so CR LF at the right margin advances only one line. Scrolling clears and redraws the grid. The cursor is a 3-pixel underline.
- Glyphs come from precomputed DejaVu Sans Mono ASCII masks ([`ascii.bin`](../../user/console/ascii.bin), 95 glyphs) blended over a dark background with a 256-level ink ramp. The [font notice](../../user/console/font-license.txt) ships in the bundle.
- If a display call fails, the console stops mirroring. Serial I/O is unaffected.

**Recovery.** Init keeps a wait handle for the Bochs display service. When it exits, init starts a replacement (at most three per boot) with `os.display_setup`. The replacement mints a PRESENT endpoint and offers it to the console with DISPLAY_READY. The console:

1. Rejects the offer with BUSY unless its previous display endpoint is already Closed.
2. Accepts the typed offer (PRESENT, value reply) and replies **before** using it. The replacement is blocked in its call, so querying it first would deadlock both.
3. Queries the size. If the mode is unchanged, it repaints the entire grid from its retained text.

The display tests fault the service during command entry and check the full repaint and the exhausted budget. The serial Virtio-GPU driver has no restart path. Both GPU configurations quarantine DMA pages on exit.

## 11.4 The compositor

On the graphical boot a separate **compositor** process (`grid` launched as `scene`) owns the screen's PRESENT endpoint. On the paired grid each view renders into its own working image. The compositor retains the front for each window and submits changes to the display service.

Source: [`experiment.odin`](../../user/compositor/experiment.odin) (`composite`), [`surface.odin`](../../user/compositor/surface.odin), [`frame.odin`](../../user/compositor/frame.odin), [`copy_ipc.odin`](../../user/compositor/copy_ipc.odin).

### Registration and control

On the grid the desktop requests a scene from init. Init supplies `screen` and `focus_source`, derives CONTROL with a handle reply, retains a copy for future supervisors and returns the other to the desktop. The compositor clears the display before taking requests. The serial diagnostics still register CONTROL over a `ready` endpoint.

| CONTROL payload | Reply |
|---|---|
| A 16-byte rectangle (diagnostic only) | Create a fixed-size surface and return a PAINT endpoint with method `12 + n`. |
| `l` (layout) or `t` (takeover), version byte 1 and two 16-byte rectangles (grid) | [Validate the proposal](../../user/compositor/grid_layout.odin) and return a fresh SOURCE endpoint. An all-zero rectangle detaches that slot. Malformed geometry returns INVALID, an extra slot returns NO_SPACE and an ordinary change with active focus returns BUSY. |
| `"source"` (diagnostic only) | Input-source endpoint (method 14) for focus testing and synthetic keys. |
| One byte *n* (diagnostic only) | A key-reader endpoint for surface *n* (method `16 + n`) |
| `r`, version byte 1 and one slot byte (grid) | A focused slot returns BUSY. For another attached slot, cancel pending activation, revoke previous paint endpoints, cancel unfinished staging and return a fresh PAINT endpoint with the scene-local 64-bit window ID. Detached slots return INVALID. |

The [grid scene](../../user/compositor/grid_scene.odin) keeps each slot tied to the same session even when only the right terminal remains. On close it revokes the dropped PAINT method, scrubs its images and recomposes the exposed area. A survivor keeps its buffers and PAINT method. The standard grid recenters it. A resized survivor can keep its bounds. With both slots closed, the scene draws a Ctrl+Enter hint. A takeover retires both old surfaces. A rejected proposal leaves the old grants and scene intact.

Each endpoint is minted with its own method, so the kernel guarantees that a PAINT call can only affect the surface it was created for. A client chooses rectangles **within** its surface, never a window ID or screen position.

### The frame lifecycle

On the Bochs path each surface has a private **front** image (the last published client content) and a **staging** image. A view updates it with PAINT calls whose payload is a 16-byte `Frame_Command {action, sequence}` trailer. A Paint carries a rectangle before the trailer. Acquire_Focus carries a request ID. Present_Grid carries the caret.

```mermaid
stateDiagram-v2
    [*] --> Free
    Free --> Writing: Acquire → new sequence number
    Writing --> Writing: Paint(sequence, rect, pixels)
    Writing --> Free: Cancel(sequence)
    Writing --> Presenting: Present(sequence)
    Presenting --> Free: display accepted all changed regions
```

- **Acquire** returns a fresh 64-bit sequence or BUSY while a frame is outstanding. Pass zero for a full rebuild. For a partial update, name the last sequence acknowledged by the display under this grant. An unknown or stale base returns INVALID.
- **Acquire_Focus** adds one 64-bit request ID to Acquire. The compositor checks the selected paint binding and consumes the ID only on success. A cancelled write needs a fresh selection.
- **Paint** copies the tile into private staging before replying. The sender can then reuse its source bytes. A full rebuild begins with a surface-sized paint. A partial frame begins with staging repaired from the front. Each successful paint contributes its validated local rectangle. Out-of-bounds writes fail.
- **Present_Grid** on the [normal grid](12-terminal-and-input.md#127-the-view) prefixes the trailer with three bytes for version 1, column 0–43 and row 0–7. A valid sequence requires a fully initialized image or a validated partial base. The latter permits a caret or selection change without pixel writes. The compositor clips every content update below the 40-pixel header, draws the status and caret and acknowledges the sequence after display acceptance.
- **Present** in the diagnostics requires a current sequence and at least one successful paint. The compositor swaps the completed staging image into the front, recomposes the affected regions and acknowledges the sequence after the display accepts them.
- **Cancel** leaves the front untouched. The next partial acquisition copies the changed regions back from the front, undoing the abandoned edits. After a successful swap the same operation brings the older image up to date. If the staging base is unknown the compositor copies the whole front.

Free in this diagram means the view can start another update. The compositor retains the front image for exposure and staging repair until it swaps or retires the surface.

The [damage list](../../user/compositor/damage.odin) holds up to 16 rectangles per surface. Contained paints are covered by their enclosing region. Adjacent spans can merge. Excess fragmentation falls back to the whole surface. The compositor translates local coordinates using the current window placement. Overlapping surfaces require composition in stacking order. A packed tile holds at most 165 RGB pixels. A single color can fill any validated rectangle.

The [grid layout](../../user/compositor/grid_layout.odin) rejects overlap in the supervisor’s two initial rectangles. On the fixed grid these remain the window bounds, so the opaque front supplies the final body pixels. The [floating scene](../../user/compositor/composition.odin) uses them as placement suggestions and tracks overlapping windows separately. The Bochs compositor clips out the header and packs the body in horizontal bands from top to bottom. It sends uniform runs as fills and mixed areas as packed tiles. A moved view without a published image gets the background. [Pixel tests](../../user/compositor/damage_test.odin) compare this path with full composition. [Decision 065](../design/decisions.md#065--keep-window-control-independent-of-renderer-progress) changed how the compositor submits the header and caret.

### Bulk composition

The [paired grid](#paired-scanout) uses [bounded protected handoffs](../design/decisions.md#088--transfer-window-damage-in-bulk) at each boundary. Terminal applications still send ordinary text. The [view](../../user/compositor/bulk_grid.odin) renders locally into one working image. Against an exact acknowledged bitmap grid it can [move matching rows](../../user/compositor/bulk.odin) in overlap-safe order. It copies only the affected columns, records every moved destination and repaints remaining cells. The working image contains no selection cue.

On the fixed grid the view calls its PAINT endpoint with a version 3 `Bulk_Frame`, including the base sequence, selection, caret, shell input generation and up to 16 local rectangles. [Floating views](../../shared/protocol/floating.odin) enclose this frame in a `Grid_Frame` with the offered extent, size serial and snapshot identity. A new extent requires a complete image. A stale base requires a complete resend. The scene checks the message before borrowing pixels. A superseded selection cannot activate input. An unchanged body can carry a new caret, selection or prompt generation.

For startup confirmation the [scene](../../user/compositor/async_grid.odin) retains the generation with that submission. After display acknowledgement it discards revoked entries and checks the visible focused slot. A read-only INPUT_FOCUS query checks the same active generation on the already bound input service. A match allows the scene to report PROMPT_READY to init. This query cannot select a window or reset a stream.

The scene copies only pixels below the 40-pixel header. It returns a positive sequence after this copy, releasing the working image. An ordinary redraw can now start while the display is busy. The scene accepts this sequence as a partial base only after the corresponding switch succeeds. For a full replacement or selection the view also waits for readiness and confirms that sequence on its paint grant before replying to the desktop. Scene loss closes that grant and requires a new full image.

The scene draws trusted headers into the reserved rows of its retained images. In fixed mode it uses `Output_Batch` for body damage, header changes and caret overlays. The display checks both slots and [borrows the retained images](04-memory.md#protected-cpu-objects). Fixed layout changes use `Bulk_Output` and trusted tiles.

With floating terminals, the [scene](../../user/compositor/composition.odin) arms one hidden image. An [independent worker](../../user/compositor/worker.odin) borrows a packed snapshot, composes the complete desktop in stacking order and stages its final pixels. The worker [compares visible spans](../../user/compositor/retained.odin) with its own previous output, trims equal pixels at both ends of changed spans and restores the areas uncovered by a move, resize or close. It keeps no reference to any borrowed pixels between jobs. Cursor-only updates remain independent. Only the scene can ask the [display](../../user/display/final.odin) to switch to the identified result. After a confirmed worker exit the scene may reissue the job once with a fresh generation and the same retained pixels. The old stage cannot complete that job. Client sessions and their grants survive the worker.

### Scheduling

The Bochs scene uses a synchronous [output slot](../../user/compositor/frame_schedule.odin). The [paired scene](../../user/compositor/async_grid.odin) samples the receiver once for an already waiting sibling before submitting. One waitable request covers staging and another covers commit. Together they occupy one output slot. The scene collects each exact request alongside incoming calls. It can withdraw focus while either phase is pending. A later success cannot activate a superseded selection. Layout changes, shell status changes and failure panels drain earlier work before synchronous drawing.

A busy scene replies WOULD_BLOCK before reading a new image. The view waits for a paint grant signal or a control change. On resumption it reads the latest snapshot, retaining all unsent damage. The session keeps ordered edits even when the view skips an intermediate redraw.

Each [session](../../user/compositor/terminal_session.odin) keeps its latest text and a readiness indication. The view can process many edits in one redraw without losing their effects. A write after a snapshot starts raises readiness again. The next view update compares the newest complete snapshot with the last acknowledged grid.

A separate [scheduling experiment](../design/decisions.md#101--select-ready-windows-before-staging) gives a focused paint time to join a background update before staging. The [scene](../../user/compositor/async_grid.odin) can take calls during the wait. A focused paint ends it. The cutoff stays fixed even if more calls arrive. The view has already recovered its source image and the display has no outstanding loan. Late work follows the same retry and acknowledgement rules as the immediate scene. See [testing display timing feedback](16-testing.md#testing-display-timing-feedback).

The [paced test view](../../tools/test_frame_schedule.py) limits ordinary reads using absolute deadlines shared by both views. During a delay the session retains its latest text. Binding and control requests and closure of the paint endpoint can wake the view immediately. An idle view has no timer. This fixture tests scheduling separately from the normal event-driven grid. See [ADR 086](../design/decisions.md#086--bound-each-output-to-one-pending-presentation).

The [paired output experiment](../design/decisions.md#092--test-pacing-at-the-final-output-switch) leaves the view unchanged. The scene collects the staging reply and returns the CPU loan before considering a delay. Only background body changes qualify. A focused caret or a header in either window bypasses the delay for both. An incoming request ends a wait immediately. The scene submits the switch asynchronously before returning to its receiver. Synchronous drains skip pacing.

The [test clock](../../user/compositor/frame_schedule.odin) starts with an immediate switch. Later deadlines use that first staging time plus whole periods and a one-time margin of 1/16 period for variation in preparation time. A late frame goes straight through. An arrival more than 1/8 period early or half a period late starts a fresh sequence immediately. At 60 Hz this limits the requested wait to 2.083 ms. Actual dispatch can be later. Only a staged update can arm the timer. See [measuring presentation](16-testing.md#measuring-presentation).

### Input routing

The [selection request](../../user/compositor/selection.odin) on SOURCE names a live window for keyboard navigation. The scene preserves the ID across movement and view replacement. Closing the window, losing its terminal session or taking over the grid retires the ID. A fresh layout revokes the previous SOURCE endpoint. A separate point request selects the frontmost visible hit. A miss leaves focus untouched. Clearing focus has its own operation, so the origin is an ordinary coordinate.

For Ctrl+W on the active application the [desktop](../../user/compositor/desktop.odin) can ask the [scene](../../user/compositor/window_client.odin) to withdraw input, request the same selection and notify the application in one turn. This avoids showing an intermediate inactive title. The old input interval still ends. Delivery waits for confirmation of the new cue. A pending frame or changed target keeps the ordinary selection path. The application still decides whether to close.

The scene prepares [one focus presentation](../design/decisions.md#060--activate-input-after-the-selected-frame). The Bochs view supplies the request through Acquire_Focus. On paired Q35 the scene draws its cue from a confirmed retained image even if the terminal is slow. It tracks the pending cue separately from the exact image already submitted. Bochs submits the top accent last. The paired grid switches the entire image together. After display acceptance, including the final switch and flush on the paired grid, the compositor checks the claimed selection against the current keyboard revision before calling INPUT_FOCUS through its private grant. An unrelated redraw or buffer release cannot activate input. Synthetic diagnostics use a revision and per-surface queue. See [Terminal and input](12-terminal-and-input.md#126-the-keyboard-path).

On the floating desktop the [task strip](../../user/compositor/task_strip.odin) occupies the bottom 40 pixels. [Solid faces and straight bevels](../../user/compositor/relief.odin) make the strip and idle buttons look raised. The focused window’s button looks recessed. The engraved **☿** on the square button at the bottom left opens the [Start menu](../../user/compositor/start_control.odin). Its **Shut down** action requires a fresh press after the menu reaches the display. The area to the right of the entries stays clear until a pointer recovery message appears. Press **Ctrl+Space** then **H** to show or hide the 28-pixel keyboard guide.

The [window frame](../../user/compositor/relief.odin) uses the same flat surfaces and square bevels as the strip. The outer edge is raised. Around the program, dark top and left edges and light bottom and right edges make the content look recessed. The 40-pixel top and eight-pixel sides and bottom share one continuous face. It turns teal on focus and blue-grey when inactive. Both terminals and applications use the same bevels, ☿ mark and lettering. An 800 × 512 application surface therefore occupies an 816 × 560 window. Minimize, maximize or restore, and close have raised 30 × 30 pixel faces with five pixels above and below, four between buttons and ten to the right of Close. Pressing a button reverses its light and dark edges and shifts its symbol one pixel down and right. For a quick click the input owner separates the press and release, even within one report. It schedules the release up to 70 milliseconds after accepting the press, reserving the last 20 milliseconds of the original 100-millisecond input budget for resolving the target. Longer holds incur no extra delay. The [input service](../../user/compositor/point_stream.odin) commits only a matching release over the same exposed control. Moving off the button, Escape or loss of the input route cancels the press.

The same job draws window content, controls, proposed edges, task entries and hints. The entire task entry selects or retrieves its window. A minimized client keeps its session, view, lifetime and retained content. Skip it during both composition and targeting. Select by name from the strip or use [Alt+Tab](12-terminal-and-input.md#keymap-and-shortcuts). The chosen frame and its focus cue must reach the display before typing resumes.

A maximum uses the existing 786,432-pixel budget. Center a 1024 × 768 frame or retain a wider column count at the largest permitted height. Keep the earlier rectangle separately until Back succeeds. Refit enlarged and ordinary windows when the guide changes the work area, including hidden windows. Restore as close to the earlier position as the current bounds allow. The native output stays 1920 × 1080.

On the paired desktop **Ctrl+]** or **Other** in the focused title menu can bring a covered terminal forward. A press on an exposed title or grip can also select and raise the terminal before continuing the same gesture. The [pointer route](../../user/compositor/live_point.odin) checks the visible stack and withholds disputed hits while a change is outstanding. The [selection rule](../design/decisions.md#128--keep-window-selection-independent-of-layout-progress) requires visible confirmation before typing resumes.

The [paired placement rule](../../user/compositor/window_placement.odin) centers one untouched frame and starts an untouched pair side by side. A moved or resized survivor keeps its position. The new frame uses its session’s actual size, with the least overlap and then the shortest move from the suggested position. All four edges stay inside the output. A fixed grid remains available if the larger reservation fails.

Click the symbol on the focused title for the [window menu](../../user/compositor/window_keys.odin). The scene waits for the menu’s display confirmation before accepting a command there. Close names the displayed window. Reusing the same slot cannot redirect that press. The last close leaves a clickable reopen message. A reopened terminal shows its draft but waits for a new selection. The [desktop guide](../guides/desktop.md) lists mouse and keyboard actions.

## 11.5 Layout and compositor recovery

**[Compositor recovery](../design/hardware-profiles.md#compositor-failure-recovery)** keeps application work in the clients. The desktop supervisor holds the slot layout and, when floating windows are available, a separate record of their last confirmed arrangement. A new scene can rebuild without recovering the old compositor’s pixels.

The [general layout record](../../user/compositor/layout.odin) has space for 16 placements. The [grid supervisor](../../user/compositor/desktop.odin) uses two slots.

| Field | Meaning |
|---|---|
| `generation` | Advanced once per compositor instance, only after the old one is isolated |
| `revision` | Advanced per committed change within a generation |
| `windows` | Up to 16 placements in back-to-front order: supervisor-assigned key, workspace, group and screen rectangle |

`commit_layout` validates the whole update first: the generation must be current, the revision must increase, every key must be nonzero and unique, every workspace nonzero, every rectangle on screen. Keys associate a placement with a live client capability held by the supervisor. They never authorize anyone. `restore_placement` clamps a saved rectangle to a smaller output without changing the saved record.

On the [Q35 grid](12-terminal-and-input.md#128-recovery), the input service observes compositor exit directly. Init collects the completion and publishes it for the desktop. The desktop requests a monitored replacement, validates the layout and gives fresh paint grants to the surviving views. Each view retrieves a complete snapshot from its session. On takeover the desktop queries both sessions. A surviving supervisor [reuses saved positions](../../user/compositor/grid_layout.odin) only when both the current membership and screen allow it. Without a usable record the grid suggestions and current session sizes supply built-in placement. A [failed slot](../design/decisions.md#061--contain-repeated-view-failures) keeps its rectangle. The desktop sends `f` and the slot byte on the current SOURCE grant. The compositor revokes PAINT, scrubs both images and draws the recovery message directly. The panel has no hittable surface. A retry obtains a fresh PAINT binding and must rebuild the full frame. This also honors a [close interrupted before the old pixels were cleared](12-terminal-and-input.md#keymap-and-shortcuts).

The [dynamic workspace exercise](../../user/compositor/layout_recovery_probe.odin) separates the common layout from [optional manager state](../design/decisions.md#125--recover-the-desktop-independently-of-its-layout-policy). It uses supervisor associations to translate old policy slots to new window names. A minimized client retains its place. A departed client's branch collapses. The [built-in provider](../../shared/tiling/recovery.odin) saves a preferred split independently of the final pixel widths. This exercise uses synthetic bindings and does not install a manager on the paired desktop.

The [floating scene](../../user/compositor/task_strip.odin) freezes the two window identities, stacking order, geometry, saved restore rectangles, minimized set and guide state at submission. On a matching switch it confirms the arrangement and records any deliberate activation. A readiness signal lets the [supervisor](../../user/compositor/task_recovery.odin) collect the complete record over the current SOURCE grant. It checks both associations, dimensions and revision before replacing the old record. On controller replacement it can seed placement once before new paint bindings. The session still determines each usable grid size. Focus, unfinished gestures, pixels and file operations never travel in this record.

Under [ADR 129](../design/decisions.md#129--checkpoint-the-layout-that-reached-the-display), a submitted layout carries its own recovery data. The supervisor accepts a complete record after matching presentation. If the controller fails before that record arrives, the previous accepted layout can return. A late client must respect newer edits and stay covered until revealed. The dynamic exercise still lacks these guarantees.

**Recovery procedure in the serial diagnostics**:

1. Stop input: unfocus, tell the session to suspend input.
2. Collect the failed compositor's completion and close every endpoint that targeted it (they are already Closed).
3. `REVOKE_DESCENDANTS(screen)` so no copy of the screen endpoint held by the failed compositor's tree survives, then clear the screen. The failed compositor cannot be trusted to clean up its own output.
4. Advance the layout generation. A commit against the old generation is now rejected.
5. Start a new compositor, recreate surfaces from the saved layout, give each live client a **fresh** paint and key endpoint, and let each client redraw from its own state. No pixels are retained by the supervisor.
6. Require explicit refocus before any input flows.

| Where | What is recovered | Status |
|---|---|---|
| Compositor experiment (`make test-display`, `compositor.elf`) | Two overlapping software surfaces with unsaved values, synthetic keys, repaint order respecting saved stacking | Diagnostic |
| Terminal diagnostic (`make run-terminal`, Ctrl+R) | One terminal window. The unfinished command survives and the window returns inactive. | Diagnostic |
| Normal grid boot | [Open terminals](12-terminal-and-input.md#128-recovery) rebuild without focus. Closed slots stay closed. When the supervisor restores a minimized terminal, select it from the strip or switch with the keyboard. | Implemented for either, both or neither slot |

## 11.6 Memory budget

The [Bochs grid compositor](../../user/compositor/experiment.odin) stores two front images and two staging images in [private launch memory](04-memory.md#49-limits-and-planned-changes). Each image holds 660 × 344 pixels at three bytes per pixel. Together they require **2,724,480 bytes**, or 666 data pages plus two page tables. This exceeds the 2,019,328-byte image limit.

Init reserves this capacity for the compositor alone, even when both windows are closed. The input service, both sessions and desktop share the same executable without the old static array. The [current budget](09-init-and-supervision.md#914-recovery-capacity) includes both running shells and views. A third surface returns `NO_SPACE`.

In fixed mode the paired grid reserves 333 data pages and one leaf table for both fronts. Each view reserves 167 pages and one table. While the display borrows the scene object, the kernel also holds 334 free pages for [restart capacity](04-memory.md#protected-cpu-objects).

For [floating composition](#bulk-composition), [init](../../user/init/render_service.odin) checks the combined reservation before giving up the small buffers. Two packed fronts and space for overlays take 1,191 data pages, including 36 for task controls. Each view uses 576 and the worker uses 1,519 for its final image. The budget also covers page tables, launch and overlap with a held read. It protects two shell output roots, the scene connection, both command monitors and two temporary handles. Failure keeps the fixed desktop. The device backings are separate in either mode.

When the full application tier fits, the larger scene **replaces** the two-front allocation. A third record holds the [independent application](08-native-runtime-and-apps.md#installed-window-applications). Its first content offer is 800 × 512, with a 640 × 384 minimum and a 960 × 576 maximum. The controller owns the border and title. The client supplies opaque RGB24, top to bottom in sRGB, with a byte stride. The [importer](../../shared/render/client_surface.odin) checks the last visible byte before copying and skips row padding.

| Resource at maximum | Data pages | Leaf tables |
|---|---:|---:|
| Two terminal writers | 1,152 | 4 |
| Application writer | 405 | 1 |
| Complete scene with controls | 1,643 | 4 |
| Controller-private confirmed content and two parked terminal copies | 989 | 2 |
| Renderer output | 1,519 | 3 |

This is 5,722 frames with all writers and 7,369 through a retained scene read. These figures exclude launch images, stacks, display staging, device backing and other kernel and service costs. [Init](../../user/init/window.odin) also needs room for loading, task creation, both commands, control exchanges and recovery. It can refuse a launch even when the large scene exists.

The compositor clears unused storage before a worker loan. A retained reader keeps its backing until actual release. If the scene dies, the successor can allocate a new scene but must wait for retirement of the previous renderer before reusing its single reservation. After the matching switch the scene refreshes its private rollback copy from the released surface. A parked first image is already in that private store. Withdrawal keeps the previous body until correction. A disputed area stays unavailable for clicking through [correction](../../tools/test_window_correction.py).

## 11.7 Accepted graphics direction

The [protected memory object diagnostic](04-memory.md#protected-cpu-objects) exercises CPU mappings under [ADR 084](../design/decisions.md#084--use-protected-memory-objects-and-bounded-copies). Under [ADR 085](../design/decisions.md#085--release-each-buffer-after-its-last-use), [each allocation](../../shared/protocol/frame_lease.odin) has a separate lifetime. A source can return to the writer once all reads finish, even if a copied output is still in use. A device scanning directly from the source would have to finish first.

The legacy Bochs path can expose intermediate tiles. The paired grid uses [protected image reads](#bulk-composition) and builds the next frame on a second resource. The [cadence harness](16-testing.md#measuring-presentation) distinguishes guest completion from a matching window image. The [60 Hz software check](18-roadmap-and-limits.md#181-the-v010-release) passed on the tested KVM and Vulkan setup. Physical scanout and tearing remain unverified.

| Decision | Rule |
|---|---|
| [HW-10](../design/hardware-profiles.md#graphics-and-display) Graphics profiles | Diagnostics and recovery may use software rendering and any usable framebuffer. Production desktops require accelerated composition at 1920 × 1080 class, 60 Hz, sRGB, synchronized presentation, per-display scaling and dynamic graphics memory budgets without a fixed VRAM minimum. |
| [HW-11](../design/hardware-profiles.md#graphics-api-and-vulkan-baseline) API and transport | Native presentation services define windows, surfaces, buffer access, presentation and completion. The first accelerated path uses Vulkan 1.3 (1.4 preferred). Vulkan objects never appear in kernel calls, grants or the window protocol, so a future Zosimos rendering API can share the same contract. **Surface transport C**: one lifecycle for service-allocated shared buffers and bounded copies, with explicit completion and release. |
| [HW-12](../design/hardware-profiles.md#gpu-driver-strategy) Drivers | Native user-space GPU services, reusing components such as Mesa where suitable, always replaceable by fully custom drivers. The kernel enforces ownership, DMA and interrupt isolation. |
| [HW-13](../design/hardware-profiles.md#gpu-hardware-sequence) Hardware order | Virtio-GPU 2D (serial and paired graphical configurations), then Venus for virtual Vulkan, then an AMD Radeon 780M (shared memory) and an NVIDIA RTX 5060 Ti (dedicated memory) as physical references. |
| [HW-14](../design/hardware-profiles.md#display-server-and-compositor) Compositor | One system compositor per graphical session with replaceable desktop shells. Zosimos supplies essential desktop services, including window and display capture with consent, indicators and revocation, through common interfaces. Explicit focus by default. Keyboard input through a dedicated input service. |
| [HW-15](../design/hardware-profiles.md#hardware-acceleration) Acceleration | Start general-purpose GPU compute with Vulkan. Qualify media engines separately. Measure responsiveness during background computation and require a demonstrated end-to-end benefit for each optimization. |
| [ADR 036](../design/decisions.md#036--version-terminal-snapshots-and-redraw-changed-regions) Redraw | Compare against the last presented state and repaint only changed regions, through the view, the compositor and the display. Publish a complete first frame on every new surface. |
| [ADR 127](../design/decisions.md#127--reconcile-presentation-after-window-closure) Late presentation | Account for what appeared even if a window closed. Keep it inactive, block clicks through stale pixels and redraw survivors. Rebuild the affected output if its state cannot be established. |
| [ADR 168](../design/decisions.md#168--share-window-records-across-terminal-and-application-owners) Window ownership | The [compositor](../../user/compositor/window_set.odin) keeps floating order and owner bindings separate from the terminal pair. Closing a terminal view keeps the session alive. The application decides whether its document can close. The current desktop supports the terminal pair and one [installed application](#116-memory-budget). |
| [ADR 170](../design/decisions.md#170--protect-complete-rgb24-application-images-and-recovery-capacity) Application surfaces | The [paired profile](../../shared/protocol/client_surface.odin) checks RGB24 content from 640 × 384 to 960 × 576 with 800 × 512 initially. Keep the last confirmed body private. Release the writer after copying and wait for presentation before enabling new targets. One [installed window](08-native-runtime-and-apps.md#installed-window-applications) uses this path when its memory and grants fit. |

### Sharing accelerators

In the [accepted design](../design/decisions.md#176--share-accelerators-fairly-and-bound-interactive-preference), a device service can move a game's next frame ahead of a background render. The frame still counts toward the game's share. The service limits how often work can move ahead and how long other work can block the display. More queues give the application no extra share.

If the device cannot interrupt a long operation, the service needs safely divisible work or an independent path to protect the desktop. Otherwise it can offer a compatible CPU alternative, defer the operation or explain why it cannot run. Cancelling the render stops new submissions. The service must wait for proof that the device has stopped using each buffer before reusing it. Guest accelerator sharing remains unimplemented.

## 11.8 Images that exercise graphics

| Command | Configuration | Exercises |
|---|---|---|
| `make run-serial-display` | Q35, Bochs, serial | Console mirroring |
| `make run-virtio-display` | Q35, Virtio-GPU, serial | Virtio-GPU 2D backend |
| `make run-mvp` | Q35, paired Virtio-GPU, keyboard, optional tablet and persistent disk | [Current kit](16-testing.md#persistent-paired-display) with Vulkan on KVM by default. Use `FRONTEND=gtk` for GTK, `ACCEL=tcg` for emulation with GTK or `FRONTEND=qemu-gtk` for keyboard only. |
| `make run-virtio-grid` | Q35, KVM by default, Virtio-GPU and keyboard, RAM storage | [Paired scanout](#paired-scanout) |
| `make run-display` | Q35, Bochs, virtio keyboard, no serial | Persistent Bochs grid |
| `make run-terminal` | Q35, Bochs, serial | Terminal diagnostic with compositor fault (Ctrl+R) |
| `make test-display` | Several Q35 setups | 16 scenarios, including a pixel comparison between Virtio-GPU and the boot framebuffer, denied access, display recovery and the two-window compositor experiment |
| `make test-virtio-grid` | Q35, one CPU | Concurrent scrolling and typing, delayed views, focus, editing, recovery and device loss |
| `make test-floating` | Persistent paired Q35 | [Overlap, exposure, size limits, renderer recovery and fixed fallback](../../tools/test_floating.py) |
| `make test-window-controls` | Persistent paired Q35 | [Pointer and keyboard menus, adjustment, cancellation and view reuse](../../tools/test_window_controls.py) |
| `make test-tasks` | Persistent paired Q35 | [Task strip, switching, retrieval and layout recovery alongside a save](../../tools/test_tasks.py) |
| `make test-start-menu` | Persistent paired Q35 | [Start menu, refused and successful shutdown](../../tools/test_start_menu.py) with and without open windows |
| `make test-window-scene` | Persistent paired Q35 | [Frames, title buttons, focus and transfer](../../tools/test_window_scene.py) for an installed window beside two terminals |
| `make -j1 test-installed-window` | Persistent paired Q35 | [Installed application launch, file selection, refusals and recovery](../../tools/test_window_document.py) |
| `make -j1 test-window-continuity`, `make -j1 test-window-resume` | Persistent paired Q35 | [Input during a delayed save](../../tools/test_window_continuity.py) and [typing after a pause](../../tools/test_window_resume.py) |
