# Write a window layout

Try a new layout on the host with Odin. The [example](../../examples/window-layout) runs independently of the kernel, display server and guest. It prints the proposed positions and checks them against the same geometry rules as the controller diagnostic.

## Try a configuration

From the repository root, run these commands.

```sh
mkdir -p build
cp examples/window-layout/layout.json build/my-layout.json
odin build examples/window-layout -collection:os=shared -out:build/layout-preview
build/layout-preview build/my-layout.json
```

Change `"layout": "columns"` to `"layout": "master-left"` in your copy and rerun the last command. The first window now takes 60% of the width left after the gap. Adjust the settings and rerun without recompiling.

| Setting | Meaning |
|---|---|
| `layout` | The example adds `columns`. Built-ins are `master-left`, `master-right`, `master-top`, `master-bottom`, `grid-rows`, `grid-columns` and `monocle`. The `recursive` example also needs a root and split steps. |
| `masters` | Number of leading windows in the primary region, at least one for master layouts. |
| `split` | Preferred primary share in thousandths from 1 to 999. Size limits may narrow the usable range. |
| `gap` | Minimum separation between tiles in pixels. The work area already excludes reserved edges. |

The rest of the file simulates a desktop snapshot. `work` is the usable rectangle in output pixels. Each entry in `windows` has a unique, nonzero opaque ID. Optional `minimum` and `maximum` pairs give **outer** width and height, including decorations. A zero maximum means unlimited on that axis. The diagnostic accepts up to 16 entries.

## Try monocle

Run `build/layout-preview examples/window-layout/monocle.json`. The [fixture](../../examples/window-layout/monocle.json) selects window 34. Its rectangle starts below the 32-pixel panel and fills the remaining 1920 × 1048 pixels. Change `selected` to 55 in a copy and rerun. Only window 55 appears. Try setting its `maximum` to `[1280, 0]` to center it horizontally.

The example models controller selection with a window ID. Keep the full list and pass just the selected window to the geometry function. This leaves a custom layout free to retain its own state. Ordinary [maximization](../design/decisions.md#121--maximize-one-tile-and-offer-monocle-separately) ends when the user chooses another tile. Monocle remains selected.

## Try recursive splitting

Run `build/layout-preview examples/window-layout/recursive.json`. The [fixture](../../examples/window-layout/recursive.json) places an editor on the left, a terminal on the upper right and two logs side by side below it. The final step splits just the first log.

```json
{"target": 3, "window": 4, "direction": "right", "share": 500}
```

The target keeps half the available width. Try changing window 4's minimum width to 260. The log widths would need at least 150 + 10 + 260 pixels in a 400-pixel pane. The preview reports `No_Fit`. Change the direction to `below` and the two logs each get 400 × 145 pixels. Neither the editor nor the terminal moves.

The [preview adapter](../../examples/window-layout/recursive.odin) replays explicit arrivals. Each step names a new window from the snapshot. Omit its step while keeping the window and the result is `Unassigned`. A manager can keep this window floating until the user chooses a pane.

### Minimizing and restoring

The controller supplies eligible tiles in logical order. A minimized window drops out of the geometry input. When it returns, use the new input order, which includes any explicit promotions made in the meantime. For example, minimizing the master in `[21, 34, 55]` leaves `[34, 55]`. If the user explicitly promotes 55, restoring 21 yields `[55, 34, 21]` with the built-in swap policy. Geometry code needs no copy of the old screen rectangles.

A [stateful policy](../design/decisions.md#123--preserve-the-place-of-a-minimized-tile) should keep placement state for an omitted member until the controller reports its closure. A policy that reserves empty regions can omit a hidden window's rectangle and keep its neighbors in place. Neither case requires receiving an application's pixels or input.

### Maintaining a tree

Keep one [Split_State](../../shared/tiling/splits.odin) per workspace in your policy. Copy it into a draft, then call `plan_split` with the participating windows, an edit and an output slice. Adopt the draft only when its matching scene is confirmed. A refused proposal leaves state and output untouched.

- Use `.Begin` for the root. Use `suggest_split` for a feasible direction, then `.Insert` with the user's choice. Naming an existing leaf moves it. A separate automatic insertion policy could supply the same edit.
- Use `.Resize` with a target leaf and `levels` to select the immediate divider (zero) or one of its ancestors. The share always refers to the left or upper child. Use `.Swap` for two existing leaves.
- Use `.Show` for geometry changes and returning to the layout. Omit temporarily hidden leaves. Call `forget_split` on a real close, including while the tree is inactive.
- For one-step `.Undo`, check `can_undo` and use `split_member(&state, id, true)` to select participants in the previous layout. Keep a newly launched window floating if undo removes its pane.

## Offer a shared divider in floating mode

Call [`tiling.divide_pair`](../../shared/tiling/divider.odin) with exactly two participants, the axis, a signed pixel offset and space for two rectangles. With `.Right`, the offset measures the first window's width from the left. With `.Below`, it measures its height from the top. The helper clamps the offset to the range both windows permit. It returns `.No_Fit` without changing the output when they cannot fill the region.

The helper keeps no link state. A policy can propose the result for a single action or maintain a relationship after the user chooses both windows. [Pairing rules](../design/decisions.md#118--link-floating-windows-only-by-request) cover cancellation, suspension and unlinking.

## Write a policy

Edit [columns](../../examples/window-layout/policy.odin). Its only Zosimos dependency is [tiling](../../shared/tiling/tiling.odin). To work outside this repository, copy the example folder and the non-test Odin files from `shared/tiling` into the same relative locations. The package uses no OS services.

1. Read the snapshot in tile order. Keep any extra preferences or workspace history in your policy. Treat the borrowed input as read-only.
2. Fill one rectangle per window in the same order using absolute coordinates. The example divides the width into strips. To try horizontal strips instead, divide the usable height and advance the top coordinate.
3. Return `.No_Fit` if the layout cannot place every window. The preview calls `tiling.validate` on successful proposals. Try increasing the first window's minimum width to 800 in the original example. Equal columns fail with `Size` and show the proposed rectangle and limits for window 21. A 60% left master fits. Use `tiling.inspect` for the failing slot and its neighbor in a pairwise conflict.
4. Add a case to [main_test.odin](../../examples/window-layout/main_test.odin) and run `odin test examples/window-layout -collection:os=shared -out:build/layout-tests`. Rebuild the preview after changing code.

The preview exits with 0 for a valid result, 1 for a rejected proposal and 2 for file, decoding or fixture capacity errors.

## Scope

This JSON file configures the host preview only. The Odin types describe in-process geometry and contain borrowed slices. They are unsuitable for sending directly between processes. The guest exercises the built-in policy on a separate scene. Installing a custom window manager into the live desktop is future work.

[Layout policy and authority](../design/decisions.md#116--make-tiling-policy-replaceable) explains how user settings, independently installed layouts and full shell replacements fit together.
