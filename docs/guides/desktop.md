# Work in two floating terminals

Start a [current source build](getting-started.md#start-from-source) with `make run-mvp` or use a kit built from it. Look for **1 Terminal** at the bottom of the guest desktop. Vulkan and Zosimos GTK support the pointer. With `FRONTEND=qemu-gtk`, use the keyboard controls below. The [published v0.1.0 kit](getting-started.md#start-from-the-image-kit) has fixed, keyboard-only terminals.

## Try two unfinished commands

1. At the first prompt with a text cursor, type `echo first` and leave it on the line.
2. Press **Ctrl+Enter**. When the text cursor appears in the second terminal, type `echo second`. Leave this line unfinished too.
3. Press **Ctrl+Space**, release both keys and tap **N**. The second terminal disappears and its entry on the bottom strip reads **Minimized**. The first regains focus. Press **Enter** there to run only `echo first`.
4. Click **2 Terminal** or press **Ctrl+]**. Check that the cursor returns to the end of `echo second`. Press **Enter**. Each terminal now shows its own result.

You can also keep an [editor](getting-started.md#edit-and-save) open in one terminal while you use the other. A save can finish while its window is hidden. Return to the editor and check which revision is durable. Text entered after you pressed **Ctrl+S** may still need saving.

The paired source build can also open [Field](local-applications.md#open-field-beside-two-terminals) beside both terminals. **F5** opens the application prompt or shows the current instance. Its separate entry on the strip remains available when you close both terminal views.

## Find a window

Look for **☿ Zosimos Terminal** at the top left of a terminal. The top right of each floating window has **Minimize (−)**, **Maximize (□)** and **Close (×)**. When the window is maximized, two overlapping squares replace the maximize button. Click them to restore the previous size.

Each button sinks briefly on a quick click and stays down while you hold it. Release over the same button to act. To cancel, move off the button or press **Escape** before releasing. Moving back onto the button while still holding it won’t reactivate it.

To [shut down the guest](getting-started.md#restart-and-shut-down), click **☿** at the bottom left and choose **Shut down**. This works even with every window closed. Press **Escape** or click outside to dismiss the menu. The ☿ in a terminal title opens that window’s controls.

The strip keeps the two terminals in number order even when they overlap. The button for the focused window looks pressed in. The other buttons stay raised, including those for minimized windows. The terminal with the lighter teal title bar and the underline cursor receives your typing. Other terminals have a dark title bar and no text cursor. Moving the pointer over another window leaves keyboard focus alone.

| What you see | How to get back to work |
|---|---|
| One terminal covers the other | Click the other terminal’s name on the strip or press **Ctrl+]**. You can also choose **Other** from the window menu. |
| **Minimized** beside a name | Click the name or select it with **left Alt+Tab**. This works even when both terminals are minimized. |
| A terminal’s name has disappeared | Press **Ctrl+Enter** to reopen a closed view. Click the view or press **Ctrl+]** and wait for the text cursor. |
| A reopen message in the middle of the desktop | Both views are closed. Click the message or press **Ctrl+Enter**. Normally the last selected terminal comes back first. Select it before typing. |

To preview a switch, hold **left Alt** and tap **Tab**. Watch the amber highlight on the strip. Add **Shift** to go backward. Release Alt to select the highlighted terminal or press **Escape** before releasing Alt to cancel. If your host intercepts Alt+Tab, use **Ctrl+]** inside the guest.

Click anywhere on a taskbar entry to bring that window forward, including when it is minimized. To close a covered window, bring it forward first or click **×** if its title button is visible. **Ctrl+W** closes the focused view. Minimizing or closing a terminal keeps its session and command running. To stop a command, select the terminal and use **Ctrl+C**. Save any edits before [shutting down](getting-started.md#restart-and-shut-down).

## Move and resize

Click the ☿ symbol in the focused title or press **Ctrl+Space** or **F6**. In the menu use the arrows or **Tab** to choose **Move**, **Size**, **Open**, **Other** or **Close**, then press **Enter**. **Escape** dismisses the menu. **Open** adds a second terminal or reopens a closed view.

| Action | Pointer | Keyboard |
|---|---|---|
| Move | Drag the title away from its buttons. | Press **F7**, then use the arrows. |
| Resize | Drag an edge or corner when the pointer changes shape. | Press **F8**, then use the arrows. **Tab** cycles the moving corner through SE, SW, NW and NE. |
| Minimize | Click **−** on the title bar. | Press **Ctrl+Space**, release, then **N**. |
| Enlarge or restore | Click **□** or the overlapping squares on the title bar. | Press **Ctrl+Space**, release, then **X**. |

Dragging an exposed title or border brings that window forward. Release the button to finish. With the keyboard, each arrow step moves eight pixels. Hold **Shift** for single pixels. Press **Enter** to finish.

**Escape** during either adjustment requests the original position and size. **Wait for the restored frame before closing.** Closing immediately after Escape can leave the adjusted width in place when you reopen the view. The draft stays with the session.

Maximizing a terminal normally centers a 1024 × 768 window. A wider terminal keeps its width and may have fewer rows. Restore the window before moving or resizing it again. **Ctrl+Space** then **H** toggles an extra row of shortcut hints. The desktop moves windows inward if necessary.

An amber outline marks a pending size. **Too large** means the requested image exceeds the drawing limit. **Text will not fit** means the terminal cannot preserve the text at that size, including earlier output. The last usable size stays in place. Try a smaller adjustment or press **Escape**. Making the terminal wider can help preserve long lines. The built-in editor still displays five 44-column text rows and a status line.

## Read earlier output

Turn the wheel over either terminal to scroll it while keeping the keyboard in the current one. In the focused terminal, click an arrow beside the text to step, double-click it to go to that end or drag the scroll bar. **Escape** ends the drag at the current position.

Use **Shift+Page Up** and **Shift+Page Down** to page through the focused terminal. The draft and caret stay below the separator. If the draft needs nearly all the rows, there may be no room for earlier output. Repeat **Shift+Page Down** until the separator disappears to return without submitting the line. **Enter** at a shell prompt runs the command.

## After an interruption

- If the pointer leaves the host window or you switch host applications during a drag, release the buttons and start a fresh gesture. For **F11 resume pointer** or **F11 spare pointer**, release the buttons and press and release **F11** once. Wait for the ordinary title and move the pointer before clicking. **Pointer offline** still allows keyboard use.
- If the desktop redraws without focus, select the terminal again. An earlier arrangement can return if the desktop lost the latest update. Check both drafts and any save result before repeating a command.
- If the application title says **Input lost. Waiting for app**, release held keys and wait for **Input lost. F5 then Enter**. Press **F5** then **Enter** and check your text before continuing.
- If a terminal says **Input lost - Ctrl+]**, press **Ctrl+]** and check the line. If the host reports **Display stopped**, ignore the frozen picture and follow the [recovery instructions](getting-started.md#recovery).
- If a current build starts with fixed windows and no strip, the desktop may have lacked memory for floating windows. You can still use **Ctrl+Enter**, **Ctrl+]** and **Ctrl+W**, edit and save.

See the [keyboard reference](getting-started.md#keyboard-reference), [layout recovery](../manual/11-graphics-and-display.md#115-layout-and-compositor-recovery) and [terminal recovery](../manual/12-terminal-and-input.md#128-recovery). The [layout policy preview](window-layout.md) runs separately on the host.
