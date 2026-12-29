# How the paired desktop switches windows

Follow a selection from a click or Alt+Tab to the first key accepted in the other terminal. This walkthrough covers the **current paired Q35 source**. It has two terminal slots on one output. An [installed test application](../../examples/field) can share that display. The full [editor exercise](../manual/18-roadmap-and-limits.md#release-exercise) remains open.

The [entry point in `experiment.odin`](../../user/compositor/experiment.odin#L625) serves both normal graphical boots and diagnostics. Check the build flags and `rt.program()` before following a branch. In particular, `BOOT_GRID` dispatches separate processes even when they share the same executable. The standalone terminal demonstration has its own supervisor and launch path.

## From driver admission to a prompt

1. [Init](services.md#inituser_main) asks the kernel to admit the display and keyboard together. The dedicated input process and two terminal sessions start in [`start_grid`](../../user/init/desktop.odin#L129). A session owns the text and foreground job even while its view is closed.
2. [`reserve_composition`](../../user/init/render_service.odin#L16) checks whether the scene and both views can use larger buffers alongside an isolated renderer. It checks handle capacity too. If the extra resources do not fit, the original fixed grid can still start. Look for `large_grid` in init and `floating.factory` in the scene to distinguish these paths.
3. The [desktop](../../user/compositor/desktop.odin) asks the [scene](../../user/compositor/grid_scene.odin) for a paint grant and window ID. It gives each [view](../../user/compositor/grid_view.odin) a private snapshot route and revocable controls. The view must paint a complete first frame on a fresh binding.
4. [`confirm_prompt`](../../user/compositor/async_grid.odin#L66) checks the focused prompt's input generation with the input service. [`accept_prompt`](../../user/init/desktop.odin#L29) checks the selected shell and session, service monitors and device grants before reporting `Interactive`. An earlier `Admitted` report alone cannot establish that a prompt accepts typing.

## Selection and focus

| Event | Where to follow it | What can stop it |
|---|---|---|
| Press on a window | [`scene_points`](../../user/compositor/live_point.odin#L107) collects a question from the input owner. [`resolve_points`](../../user/compositor/point_stream.odin#L524) checks the visible stack. | A press over a disputed region can be refused while a move or reveal is in flight. An old press cannot act on a newly exposed window. |
| Title button | [Title geometry](../../user/compositor/edges.odin) is shared by the [drawing code](../../user/compositor/task_strip.odin) and [press handling](../../user/compositor/window_keys.odin). Minimize and close name the hit window. Maximize uses the accepted frame press. | A disputed or retired frame cannot accept a button press. A failure panel has no controls. |
| Alt+Tab or task button | [`task_chord` and `task_press`](../../user/compositor/tasks.odin) name a window. The [switcher](../../user/compositor/switcher.odin) freezes the order for the gesture. | The highlight alone leaves focus unchanged. Closing the highlighted window can cancel the selection. Slot reuse cannot redirect it. |
| Select a live window | [`select_window` and `request_frame`](../../user/compositor/desktop.odin) request focus on the current SOURCE grant. [`serve_input`](../../user/compositor/experiment_input.odin#L92) checks the [selection](../../user/compositor/selection.odin) and published image. | A stale ID or missing first image blocks activation. A minimized target needs a reveal. The paired scene can redraw the focus indication using retained pixels. |
| Type into the selected job | [`complete_batch`](../../user/compositor/async_grid.odin#L81) checks the confirmed frame and pending selection. The [terminal](../../user/compositor/terminal_session.odin) serves its current [foreground reader](abi.md#graphical-terminal-io). | A newer selection can supersede a pending one. The [input service](../../user/compositor/reader.odin) also checks the reader's generation and layout before releasing events. |

## Moving and resizing

On the floating desktop, a [frame drag](../../user/compositor/live_frame.odin) and a [keyboard adjustment](../../user/compositor/window_controls.odin) both use [window geometry](../../user/compositor/geometry.odin). A move can reuse the retained image. A resize must respect the [per-window bounds](../../shared/protocol/floating.odin) of 652 × 316 through 1152 × 768 and a separate ceiling of 786,432 pixels. For example, 1024 × 768 fits and 1152 × 768 exceeds the ceiling.

Follow one resize through [`offer_geometry`](../../user/compositor/live_frame.odin#L95), [`grid_command` and `freeze_grid`](../../user/compositor/session_size.odin) and [`large_paint`](../../user/compositor/composition.odin#L221). The session prepares rows for the proposed extent while the user can keep editing. The scene checks the size serial and snapshot before accepting the paint. After display confirmation, `Apply` reflows the **current** text. If an intervening write no longer fits, the scene requests the old geometry again. The preview never replaces a user's newer draft.

## Showing a frame and recovering it

For a floating layout the [scene](../../user/compositor/composition.odin) orders retained windows from back to front and adds the caret, resize outlines and [task strip](../../user/compositor/task_strip.odin). Follow [`advance_composition`](../../user/compositor/composition.odin#L196) through three steps.

| Step | Owner and result |
|---|---|
| Arm | The scene authorizes one frame ID through PRESENT. The [display service](../../user/display/final.odin) records the expected generation and sequence. |
| Draw | The [renderer](../../user/compositor/worker.odin) reads the lent scene buffer, composes rows and sends the complete image through STAGE_PIXELS. It has no PRESENT grant. If the worker exits during this step, the scene can retry once with the same frozen inputs and a new ticket. |
| Switch | The scene verifies the worker's reply and requests the matching switch with the cursor. The display checks the filled image and [publishes it](../../user/display/scanout_pair.odin). Only then does [`advance_batch`](../../user/compositor/async_grid.odin#L246) confirm placement, finish the batch and confirm the task layout. |

Minimizing keeps the binding alive. Closing [records the detach in the session](../../user/compositor/desktop.odin) before retiring the view. A replacement scene can use the desktop's [last validated layout](../../user/compositor/task_recovery.odin). It checks surviving associations, refits each window using its session's admitted size and requires fresh focus. If the scene exits before the desktop collects the latest record, the arrangement can fall back to an earlier one. [ADR 129](../design/decisions.md#129--checkpoint-the-layout-that-reached-the-display) describes this limit. The record carries no text, pixels or input authority.

## Tests to follow

Use the [whole-system baseline](../manual/16-testing.md#whole-system-testing) on the same revision as the focused checks. The linked cases use disposable guests.

| Target | Cases worth reading |
|---|---|
| `make test-boot` | [Admission and prompt](../../tools/test_boot.py) and [startup with limited RAM](../../tools/test_startup_memory.py). |
| `make test-system` | [`edit_with_blocked_sibling` and `point_during_save`](../../tools/test_system.py) exercise focus, live edits and storage with another terminal active. |
| `make test-floating` | [`uncovered`, `close_over_sibling` and `small_guest`](../../tools/test_floating.py) check an early press, a fresh press and the fixed-grid fallback. |
| `make test-window-controls` | [`resize_refusal` and `reuse`](../../tools/test_window_controls.py) check visible controls after refusal and resource counts after repeated detachments. |
| `make test-tasks` | [`refit` and `publication`](../../tools/test_tasks.py) interrupt a drag, replace the worker and scene, and compare the original save, sibling file and later edit after a cold start. |
