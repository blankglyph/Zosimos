# 12 · Terminal and input

A **shell** interprets commands. A **terminal session** holds text, queues input and accepts output. A **view** draws that text in a window. Keeping these jobs separate lets the desktop replace a failed view without losing the session’s text or restarting the shell.

For a hands-on introduction, [try two unfinished commands](../guides/desktop.md#try-two-unfinished-commands). Two decisions determine who receives a keystroke. The compositor’s **focus** selects a window. Within the corresponding session, the **foreground** grants let one client read input, for example the shell at a prompt or the editor while it is open. The input service translates keys and the desktop supervisor handles named shortcuts.

Source: [`shared/terminal/`](../../shared/terminal/) (text model, session logic, snapshots, renderer), [`user/compositor/terminal_session.odin`](../../user/compositor/terminal_session.odin), [`grid_view.odin`](../../user/compositor/grid_view.odin) (view), [`grid_chrome.odin`](../../user/compositor/grid_chrome.odin) (indicators), [`desktop.odin`](../../user/compositor/desktop.odin), [`terminal_supervisor.odin`](../../user/compositor/terminal_supervisor.odin), [`input.odin`](../../user/compositor/input.odin), [`keymap.odin`](../../user/compositor/keymap.odin). Decisions: [028](../design/decisions.md#028--separate-each-terminal-session-from-its-view), [029](../design/decisions.md#029--separate-terminal-text-from-interactive-operations), [030](../design/decisions.md#030--support-grid-and-flowing-terminal-sessions), [033](../design/decisions.md#033--give-each-terminal-one-foreground-job-at-a-time), [034](../design/decisions.md#034--run-a-dedicated-input-service-per-graphical-session), [036](../design/decisions.md#036--version-terminal-snapshots-and-redraw-changed-regions), [038](../design/decisions.md#038--let-the-session-control-grid-resizing).

## 12.1 Architecture

```mermaid
flowchart LR
    INPUT["input service<br/>US keymap, repeat"] -- "KEY_EVENT, KEY_RESET" --> KBD["keyboard driver"]
    INPUT -- "POINTER_READ when available" --> PTR["paired pointer driver"]
    DESK["desktop supervisor"] -- "INPUT_ACTION" --> INPUT
    DESK -- "SOURCE (window selection)" --> COMP["compositor"]
    COMP -- "INPUT_FOCUS" --> INPUT
    SESS["terminal session<br/>text, input queue"] -- "INPUT_READ, INPUT_STATUS, INPUT_TARGET" --> INPUT
    DESK -- "SESSION_CONTROL" --> SESS
    VIEW["terminal view"] -- "VIEW_BIND / VIEW_ACTION" --> DESK
    VIEW -- "SCREEN_READ" --> SESS
    VIEW -- "PAINT" --> COMP
    COMP -- "GRID_SIZE · floating only" --> SESS
    COMP -- "PRESENT" --> DISP["display"]
    SHELL["shell"] -- "READ, WRITE, LINE_EDIT" --> SESS
    ECHO["echo"] -- "WRITE (delegated)" --> SESS
    INIT["init"] -- "WRITE (diagnostics)" --> SESS
```

| Lifetime | Owner | Survives |
|---|---|---|
| Terminal text, caret, editing boundary | Terminal session | View replacement, compositor replacement, shell replacement |
| Local input queue | Terminal session | Cleared on focus change, foreground handoff, editor input refresh, shell loss or overflow. |
| Held keys and repeat deadline | Input service | Reader holds and repeat stop at handoff. A held Ctrl can continue desktop focus navigation. |
| Current command, caret and 32 recalled commands | Shell | View replacement. The session renders only the current line and caret. |
| Retained window image | Compositor | Movement, covering and minimization. A new view or compositor redraws from the session. |
| Window placement | Desktop supervisor’s [layout record](11-graphics-and-display.md#115-layout-and-compositor-recovery) | Compositor replacement, up to the last complete record the supervisor received |

Because the session never waits for a window, programs keep running and writing while the view is closed, replaced or slow.

## 12.2 Wiring on the normal graphical boot

Init starts the input service (`grid` as `input`) and two terminal sessions (`grid` as `terminal`). It keeps control of each session to derive scoped endpoints. The desktop supervisor then builds the first window.

| Holder | Endpoint to | Method | Purpose |
|---|---|---|---|
| Supervised shell | Session | SHELL_START (27) as `os.shell.start` | Register a lifetime endpoint and acquire the controller |
| Session | Supervised shell | SHELL_LIFETIME (28) | Observe shell loss without a callback |
| Shell | Session | FOREGROUND (0x100–0x11F) | One controller per context. Start a child or resume the caller |
| Shell | Session | READ (1) | Keystrokes for the current activation |
| Shell | Session | WRITE (2) as `os.output` | Text output, [withdrawn on command return](../design/decisions.md#062--scope-terminal-output-to-the-command) |
| Shell | Session | LINE_EDIT (19) | Replace the editable line and caret |
| Shell | Session | TERMINAL_CLEAR (45) | Clear this grid through an optional foreground grant |
| Session | Init | INIT_LOG (35) or SECOND_LOG (38) | Pull its own supervision messages such as `init: shell faulted` |
| Desktop | Session | SESSION_CONTROL (11) as `session` | Suspend input (`-`), record closure (`c`), attach a fresh reader (`d`) or query new, open or closed state (`v`) |
| Desktop | Session | SCREEN_READ (18) as `snapshot` | Delegated to each view |
| View | Desktop | VIEW_BIND (70 or 71), VIEW_ACTION (72 or 73) | Pull a paint grant and requests for this slot, acknowledge presentations |
| View | Session | SCREEN_READ (18) | Pull snapshots |
| Floating scene | Session | GRID_SIZE | Offer a size, check the preview and apply the confirmed change |
| View | Compositor | PAINT (12 or 13) | Publish frames |
| Session | Input service | Read, status and target methods (25, 26, 30 or 32, 33, 34) | Pull input with a generation, observe status and change the reader within the selected window |
| Compositor | Input service | INPUT_FOCUS (23) | Activate the selected target or suspend delivery. On paired Q35 the scene also collects pending pointer reports and returns targeting decisions through this grant. |
| Input service | Compositor | SCENE_LIFETIME (44) | Observe closure independently of desktop recovery |
| Compositor | Init | SCENE_FOCUS (43) | Fetch a fresh focus endpoint |
| Replacement input service | Session | SESSION_INPUT (31) | Supply three checked endpoints for that session |
| Desktop | Init | REPLACE_INPUT (41), REPLACE_SCENE (42) | Request replacement of the observed instance |
| Desktop | Compositor | CONTROL (11), SOURCE (14) | Surfaces and focus |
| Desktop | Input service | INPUT_ACTION (24) | Read named actions and arm numbered session recovery shortcuts |
| Input service | Keyboard driver | KEY_EVENT (20), KEY_RESET (22) | Read raw events and reset the stream |
| Input service | Optional paired pointer driver | POINTER_READ (1) | Read ordered reports and establish a fresh state after interruption |
| `echo` | Session | WRITE only | Output, nothing else |
| `edit` | Session | Fresh READ and LINE_EDIT as `keyboard` and `line` | Interactive input for this launch only |
| `workspace` | Session | Child controller as `foreground` | Obtain its own pair and authorize nested launches |

The view cannot write text or read input. The shell cannot read the screen, bind a key source or attach a view. `echo` cannot read keys or edit the line. The `probe` test program checks these denials on the grid.

## 12.3 The session's text model

[`Text_Buffer`](../../shared/terminal/text.odin) holds logical UTF-8 text. Two layouts share the same code ([ADR 030](../design/decisions.md#030--support-grid-and-flowing-terminal-sessions)). Each session starts in grid or flow mode and keeps that mode. A floating grid can change its row and column counts.

| | Grid (default) | Flow (diagnostic) |
|---|---|---|
| Unit | Rows of cells with soft wraps | Hard paragraphs, wrapped by each view |
| Size | Initially 44 columns × 8 rows in a 660 × 344 window | 16 paragraphs |
| Row capacity | 480 bytes of UTF-8 | 480 bytes |
| Caret | Column and row, plus an editing offset | End of the last paragraph |
| Line editing | LINE_EDIT supported | Grapheme erase only |

Rules:

- **Grapheme clusters** are the editing and placement unit. The session uses Odin's extended grapheme cluster iterator and gives each cluster a provisional width of 1 or 2 cells, independent of fonts.
- **Controls are inert.** C0 and C1 control characters are isolated as single-cell clusters so they cannot change the segmentation of neighbouring text. Escape sequences are stored as text and never interpreted.
- **Line endings.** `\r` is ignored and `\n` starts a new row (a hard break). CR LF and LF behave the same.
- **Soft wraps.** A grid row that would overflow continues on the next row, marked `continued`. A cluster wider than the grid is rejected.
- **Scrollback.** Each paired grid session [shares 64 rows](../../shared/terminal/history.odin) between live text and earlier output. The initial eight-row grid leaves room for 56 earlier rows. A 23-row grid leaves 41. New output leaves the rows you’re reading in place until the oldest visible row is evicted. The separator then says `-- oldest kept / live below --`. The full prompt, draft and caret stay visible. Scrolling needs space for the separator and at least one earlier row. If Backspace frees that space, the scroll control returns. The prompt stays put until you scroll. While you look back, the prompt and caret may move down into the freed space. They return to their live positions when you leave scrollback. Other grids discard the top row when full.
- **Keyboard.** In the focused terminal, Shift+Page Up and Shift+Page Down move by the number of earlier rows that fit, stopping at either end. Repeat Shift+Page Down until the separator disappears to return without submitting the draft. Enter also returns to the live view and reaches the program. At the shell prompt it runs the command.
- **Pointer.** The cursor becomes an I-beam over text in either terminal. The teal title bar and underline cursor tell you where typing goes. A click in the other terminal switches focus and leaves its caret in place. Turn the wheel over either terminal without changing focus. In the focused terminal click a right-margin arrow to step, double-click it to go to that end, or drag the thumb. Moving off the arrow between clicks starts a new pair. If you use Shift+Page Up, Shift+Page Down or Enter while holding the scroll control, release and press again to start a new drag. Typing on the same line can continue during a drag. Escape ends a drag without undoing navigation already applied.
- **Moving and resizing.** Drag the title, an eight-pixel border or a corner. Above the square title buttons the resize strip is five pixels deep. The cursor indicates the available direction. Pressing the frame of an inactive terminal raises and selects it in the same gesture. Wait for the focus cue before typing. Escape requests the original bounds and keeps intervening edits. Loss of host focus ends the gesture. Release and press again to start another.
- **Editing boundary.** The session tracks how many bytes at the end of the output belong to the current editable line (`edit_length`) and where the caret is within them (`cursor_back`). Only that suffix can be replaced.

### Resizing a grid

The initial window measures 660 × 344 pixels. The [floating desktop](../guides/desktop.md#move-and-resize) accepts outer sizes from 652 × 316 to 1,152 × 768, subject to a separate [limit of 786,432 pixels](../../shared/protocol/floating.odin). The smallest grid has 44 columns and seven rows. The built-in editor retains its five 44-column text rows and status line. If the larger reservation fails at startup, the desktop keeps the fixed grid.

1. [Init](../../user/init/render_service.odin) gives the scene a separate GRID_SIZE grant for the chosen session. The [scene](../../user/compositor/live_frame.odin) offers one size at a time. The current text stays visible while the new size is pending.
2. The [session](../../user/compositor/session_size.odin) prepares a preview. [Reflow](../../shared/terminal/reflow.odin) rejoins soft wraps, preserves hard breaks and keeps the draft, caret and retained history. A size that would discard text or leave too little room for the editable line is refused.
3. Before submission the scene checks the proposed size, serial and snapshot with the session. After the display switch the session reflows its **current** text. A write or edit that arrived meanwhile survives. If the newer text no longer fits, the scene restores the earlier grid and blocks disputed clicks until the redraw.

**Escape** requests the starting bounds. If you close the view immediately after cancelling a resize, the session can retain the adjusted width. Wait for the restored frame before closing.

## 12.4 The terminal protocol

Ordinary programs write plain UTF-8 through WRITE. Interactive operations need separate, typed grants ([ADR 029](../design/decisions.md#029--separate-terminal-text-from-interactive-operations)).

| Method | Payload | Behaviour | Reply |
|---|---|---|---|
| WRITE (2) | 0–256 bytes | Must be complete, valid UTF-8 on its own. Applied atomically or not at all. Commits the editing boundary. | The full byte count. INVALID for bad UTF-8 or length, NO_SPACE if a row would exceed 480 bytes or a cluster is wider than the grid. |
| READ (1) | One byte encoding capacity − 1 | As the serial console | 0 and 1–256 bytes, or WOULD_BLOCK |
| READ (1) | Version 1, action 1 | The active grid editor can [refresh input](#changing-the-reader) without changing grants. | 0 with no data, or DENIED for other grid readers |
| LINE_EDIT (19) | Version 1, a 16-bit little-endian caret offset, 0–256 printable ASCII bytes | Grid only. Replaces exactly the editable suffix with the new line and places the caret. Staged and validated before any change. | 0, INVALID (malformed, flow session) or NO_SPACE (the edited line would no longer be fully reachable on screen) |
| TERMINAL_CLEAR (45) | Version 1, one byte | Clear the active grid and move to the first cell. Preserve dimensions and queued input. | 0, INVALID for a malformed request or unsupported layout, DENIED outside active reading, NO_SPACE on revision exhaustion |
| TERMINAL_EDIT (7) | Version 1, action 1 | Diagnostic: erase the previous grapheme, following soft wraps, stopping at a hard break | 0 or INVALID |
| TERMINAL_INFO (8) | Version 1 | Read-only layout query | 0 with version and layout (0 grid, 1 flow) |
| SESSION_CONTROL (11) | See below | Supervisor only | 0 or an error |
| [SESSION_INPUT (31)](../code/abi.md#graphical-terminal-io) | Binding version 2 from a fresh provider, version 1 only in the status diagnostic. Offer INPUT_READ, INPUT_STATUS and INPUT_TARGET in that order. | Authorized issuer only. Replace a disconnected input binding. | Version 2 returns 1 if reading or 0 if paused. Version 1 returns 0. BUSY if already bound. |
| SCREEN_READ (18) | A 28-byte snapshot header, or `grid-v1` to begin a floating grid transfer | View only, see [12.5](#125-snapshots) | Snapshot bytes with 0, or the active shell input generation on the first paired reply |
| GRID_SIZE | [Grid_Size](../../shared/protocol/floating.odin) with Bind, Offer, Check, Apply or Cancel | Scene only, see [resizing](#resizing-a-grid) | 0 with active extent and serial, or an error |

`SESSION_CONTROL` requests:

| Payload | Effect |
|---|---|
| Empty, one KEYS offer | Diagnostic only. Bind a key reader. BUSY if a live one is already bound. |
| `+` | Diagnostic only. Activate input. CLOSED if no key reader is bound. |
| `-` | Suspend input and discard the input queue. |
| `c` | Record a closed window and suspend input. |
| `v` | Query whether the window is new, open, closed or failed. |
| `d` | Begin attachment and abandon a half-read snapshot. Open a new or closed slot. Keep a failed slot failed through the retry. |
| `f` | Record a view failure and withdraw local input. Return Open for an automatic replacement or Failed for a recovery panel. |
| `a` | Commit a successful manual retry after a complete inactive presentation. The exhausted budget stays spent. |

The session publishes readiness for WRITE (always), READ (while input is queued) and SCREEN_READ (when the content revision changed since the last snapshot began). On the paired grid the session also signals SCREEN_READ when the top-level shell first has active input after requesting a read. The prompt text may have reached the view before that request. A complete snapshot carries the generation from its first packet through [display confirmation](11-graphics-and-display.md#bulk-composition). On the grid, SESSION_INPUT is ready while the binding is missing. The session processes one request at a time. A runtime `write_all` of a long string becomes several requests, each committed separately, and other writers may interleave between them.

**Why LINE_EDIT replaces the whole line.** The client never supplies a start position, so it cannot reach output written before the prompt. The shell handles history and completion and applies ordinary edits with `protocol.edit_key`. It sends the complete new line and caret in one request. The session checks that the edited suffix stays reachable within the current grid. At 44 × 8 a 256-byte command fits after the 9-byte prompt (265 cells of 352). At 44 × 6 it would not, which is why [ADR 038](../design/decisions.md#038--let-the-session-control-grid-resizing) gives only the session authority to change the grid size.

**Clearing the grid.** The [foreground controller](../code/abi.md#graphical-terminal-io) can request a clear grant once the reader is active. The shell acquires and closes that grant for each `clear`. The terminal commits a blank grid through the same snapshot path as ordinary edits. A second request against a blank grid leaves the content revision alone. The shell then writes its prompt. The editor holds only line editing and reading authority over the input area.

## 12.5 Snapshots

A view never sees application traffic. It pulls a **snapshot** of the session's text through a private protocol ([`snapshot.odin`](../../shared/terminal/snapshot.odin), version 6).

The packed header uses 28 bytes in little-endian order.

| Field | Size | Meaning |
|---|---|---|
| `id` | 8 | Transfer ID. Zero in a request starts a new transfer. |
| `version` | 1 | 6 |
| `layout` | 1 | 0 grid, 1 flow |
| `first` | 2 | Index of the first row in this packet |
| `columns`, `rows`, `column`, `row` | 1 each | Geometry and output position in this frozen view, including any rows borrowed for scrollback (zero in requests) |
| `cursor_back` | 2 | Caret offset from the end of the editable line (grid only) |
| `revision` | 8 | Session content revision. Zero only when requesting a new transfer. |
| `count`, `back` | 1 each | Available earlier rows and current scroll distance. Both zero without an available control and in requests. |

The session starts at **revision 1**. A committed change to the text, wraps, output position, scroll position or caret advances it once. Repeated reads, focus changes and identical edits leave it alone. The session keeps counting while closed. Revisions from different sessions are independent. The granted endpoint identifies the session.

1. For an ordinary read, start with `id`, `revision` and `first` all zero. Include the version and layout. Geometry and caret fields stay zero in requests. The session freezes its revision, rows, output position and caret under a new transfer ID. A [floating view](../../user/compositor/grid_transfer.odin) starts with `grid-v1` instead. Its first reply pairs the header with the size, serial and snapshot ID. It requests row zero using that frozen header.
2. Each data reply packs complete rows or paragraphs. A 16-bit byte count carries the soft continuation flag in its high bit. The original UTF-8 bytes follow. For each continuation, echo the frozen ID and revision and request the next `first`. Output can advance the live revision meanwhile. Only starting a new transfer clears the change notification.
3. The view validates version, layout, dimensions, ID, revision, packet order, text, widths, wraps and caret. A complete snapshot can skip revisions. An older revision or a repeated transfer is invalid. Within the same size and serial, a fresh transfer at the same revision must describe identical content. A new size or serial invalidates the previous bitmap and partial transfer. The view publishes the rows and revision together after the last packet passes validation.
4. An invalid transfer leaves the previous screen intact. The view abandons partial rows and tries one fresh full read. A second failure follows the view failure path. A new view or compositor always gets a full first frame, even when the content revision stayed the same. Neither counter wraps.

The [paired sender](../../user/compositor/session_size.odin) reserves enough rows for the tallest supported grid. A 768-pixel frame fits 23 rows after the header and margins. The live writer still owns 64 rows shared between visible text and private history. Only visible rows enter a frozen read. Another write may proceed while the view collects later packets.

[ADR 036](../design/decisions.md#036--version-terminal-snapshots-and-redraw-changed-regions) keeps full snapshots for M3. The [version 6 checks](../../shared/terminal/revision_test.odin) cover the fixed 44 × 8 grid and the flow diagnostic. The bitmap grid redraws changed regions. Optional incremental transfers are post-MVP.

## 12.6 The keyboard path

The [Vulkan presenter](../design/decisions.md#103--integrate-the-host-window-with-the-guest-keyboard) and [Zosimos GTK](../design/decisions.md#104--ship-one-paired-kit-with-two-host-windows) forward key transitions while focused and armed. Losing focus releases forwarded keys. Keys held on return stay suppressed until release. The guest selects the terminal and foreground reader. The explicit `qemu-gtk` option uses QEMU’s own keyboard-only window.

In the separate relative-mouse VM, press and release **F10** to capture the mouse or let it go. **F9** always releases it locally. A pause or input failure can also release it, even if the mouse is still. Wait for the desktop and pointer to recover, release held controls and use a fresh **F10**. Recovery with F11 or F12 never recaptures the mouse. The ordinary desktop uses absolute pointing.

For a compact list of shortcuts and recovery instructions see the [keyboard reference](../guides/getting-started.md#keyboard-reference).

```mermaid
sequenceDiagram
    participant D as Virtio keyboard
    participant K as keyboard driver
    participant I as input service
    participant T as terminal session
    participant P as shell or editor
    D->>K: event (code, press or release)
    K-->>I: KEY_EVENT ready
    I->>K: fetch report with generation
    I->>I: validate generation, translate, arm repeat
    I-->>T: INPUT_READ ready
    T->>I: paired INPUT_READ with generations, layout and limit
    I-->>T: available events in order
    T->>T: check status before each event and queue active text
    T-->>P: READ readiness
    P->>T: READ
    T-->>P: bytes after a fresh status check
    opt Successful reply drains the queue with deliberate typing to confirm
        T->>I: typing receipt on INPUT_READ
    end
```

### Keymap and shortcuts

The [input service](../../user/compositor/boot_input.odin) translates Linux key codes with a single [US layout](../../user/compositor/keymap.odin).

| Input | Byte or action |
|---|---|
| Letters, digits and punctuation on the main block | Printable ASCII. Shift selects the upper symbol. Caps Lock affects letters only. |
| Space | 32 |
| Enter, keypad Enter | 13 |
| Backspace | 8 |
| Tab | 9. The [shell](13-shell-and-commands.md#tab-completion) completes a command, help topic or path. The editor ignores it. |
| Home, End, Left, Right, Delete | 1, 5, 2, 6, 4 |
| Up, Down | 30, 31. The [shell](13-shell-and-commands.md#132-typing-a-command) uses these for command history. The editor moves between lines. |
| **Ctrl+Q**, **Ctrl+R**, **Ctrl+S** | 17, 18, 19. The [editor](13-shell-and-commands.md#138-the-editor) handles quit, reload and save. The shell ignores these bytes. In a stopped window the header can assign **Ctrl+R** to one shell retry. |
| **Ctrl+K** or **Ctrl+Shift+S** | 11. Open Save As in the editor. |
| **Esc** | Cancel a window command or drag first. Cancel a pending or held paired scroll gesture. Otherwise send 27, which can cancel destination selection and resume editing. |
| **Shift+Page Up**, **Shift+Page Down** | Scroll the focused paired terminal’s [earlier output](#123-the-sessions-text-model). The program receives no byte. |
| **Ctrl+Enter** | Open a second terminal or reopen a closed one. Reopening requires a fresh selection before typing. |
| **Ctrl+Space** or **F6** | Open the current paired terminal’s window menu. Use arrows or Tab and Enter, or click a command. Escape dismisses it. |
| **Left Alt+Tab**, **Left Alt+Shift+Tab** | On the floating desktop, hold to highlight, release Alt to select, Escape to cancel. Shift reverses the order. |
| **Ctrl+Space**, then **N**, **X** or **H** | Minimize, toggle the maximum size or toggle the key guide on the floating desktop. |
| **F7**, **F8** | Move or size the focused floating frame. Arrows step by eight pixels, Shift+arrows by one. Tab cycles resize corners. Enter commits and Escape cancels. |
| **Ctrl+C** | Interrupt preparation or stop the focused terminal’s command, including an editor while text delivery is paused. Use `edit` in that shell to recover a retained draft. |
| **Ctrl+]** | Switch between two windows, toggle focus with one window, or resume after interruption. Hold Ctrl and tap ] once per switch. |
| **Ctrl+W** | Close the focused grid window. The shell and foreground job keep running. A visible survivor takes focus after presentation. A minimized one stays minimized. |
| **Ctrl+T** | Retry one failed view. If none has failed, replace the selected view. A new view starts inactive. |
| **Ctrl+1**, **Ctrl+2** | Start fresh in the numbered slot only while its session loss warning is visible. Press Ctrl+] to give the new prompt focus. |
| Other keys with Alt held, other Ctrl combinations, unmapped keys | Ignored |

The [switcher](../../user/compositor/tasks.odin) starts from the focused window, then follows confirmed deliberate activation history. An automatic transfer to a surviving terminal does not reorder the list. Unselected windows follow in slot order. The amber highlight can move without changing the keyboard destination. A window that closes leaves a hole until the next gesture. Releasing Alt there cancels. A fresh Tab can select a survivor. A newly opened terminal joins the next gesture. The two strip positions stay fixed as windows move or overlap.

On the paired desktop the [input owner](../../user/compositor/window_keys.odin) intercepts window commands before ordinary translation results reach the reader. The menu remains available through Ctrl+Space if the host reserves the function keys. In a custom grid build the Odin defines `WINDOW_MENU_KEY`, `WINDOW_MOVE_KEY` and `WINDOW_RESIZE_KEY` select distinct physical F1–F8 codes (59–66). They default to 64, 65 and 66. F9–F12 remain reserved. The [scene](../../user/compositor/window_controls.odin) accepts only the ordered commands for the current focus interval. A lost interval or full command queue stops repeat and withdraws the adjustment. After an input warning use Ctrl+] to resume.

The [service](../../user/compositor/input_service.odin) ignores device repeat reports. It repeats the latest repeatable key after 450 ms, then every 40 ms, skipping missed periods. It cancels on release and focus change. Tab, Enter and shortcuts never repeat. Shift+Tab and function keys produce no ordinary text. A displayed [pointer invitation](#input-recovery-and-its-limits) uses a fresh **F11** press and release. The keyboard driver handles **F12** and any requested **F11** confirmation at the [emergency retry prompt](#128-recovery). Only the US layout is implemented.

At expiry, the service asks for [one snapshot](../design/decisions.md#059--sample-queued-key-releases-before-repeating) even if the driver has yet to signal readiness. It validates the whole reply, applies current-generation keys in order and handles a pending client request before repeating. The driver samples the producer once, so a release behind another report is included and newer arrivals wait for the next turn. It then checks whether the key is still held, authorized and due. A release stops repeat. An ignored device report leaves the deadline intact. Applications read the resulting bytes through their existing READ grant. See [the repeat timing test](../../tools/test_grid.py#L483) for the difference between scheduled time and delivery to a reader.

### Focus in the compositor

The desktop clears focus through SOURCE. The compositor suspends delivery and removes the old focus cue itself, even when that renderer has stopped responding. The desktop names a [live window](../design/decisions.md#105--select-windows-by-lifetime) on the current SOURCE grant to request [one focused presentation](../design/decisions.md#060--activate-input-after-the-selected-frame). The compositor alone holds INPUT_FOCUS and calls it for the new target only after the display accepts that precise focus presentation. The service resets the driver stream, discards queued work, cancels the reader’s held keys and installs a new generation. During Ctrl+] navigation, it checks the [last batch of the old generation](../code/abi.md#graphical-terminal-io) for releases and additional bracket taps. Holding ] alone never repeats the shortcut. If the other view is being replaced, you can keep typing in the focused terminal after a refused switch. Each fresh tap counts even while you keep Ctrl down. If typing was interrupted, follow the on-screen prompt before continuing. The desktop can read named actions such as toggle focus and replace view. The normal boot denies synthetic injection. Separate diagnostics retain the compositor’s synthetic KEYS protocol.

Clicking the text in an inactive window selects it without moving its caret. Press a title button and release over it to minimize, maximize, restore or close that window. Drag away or press **Escape** before releasing to cancel. Dragging the rest of an exposed title or border can both select and adjust that window. Wait for the text cursor before typing. While the scene identifies the target, the [reader](../../user/compositor/reader.odin) holds dependent keys. For the current target it releases them in order. A change of target discards keys from the old interval, including Enter. An interrupted selection can leave the original terminal showing **Input lost - Ctrl+]** when you next select it. Press **Ctrl+]**, check the displayed command and press Enter again only if you still want to run it.

### Input in the session

The [terminal](../../user/compositor/terminal_session.odin) reads initial status on a separate endpoint and watches it even when its 512-byte queue fills. On paired Q35 the `rows-v1` status request opts into scrolling. The terminal clears buffered text when the keyboard generation changes, the target becomes inactive or input is lost. A change of pointer generation or layout cancels the old gesture. An inactive window can still scroll without taking keyboard focus.

Each read through the [private version 3 reader](../code/abi.md#graphical-terminal-io) requests up to six events, limited by free space. The service returns available events in order without waiting to fill the packet. The terminal rechecks status before using each event. Diagnostic byte readers still request one byte. Applications keep their ordinary READ grant.

For example, a packet can contain a letter while Enter is still waiting for a targeting decision. Once a successful READ reply hands the letter to the foreground job and empties the byte queue, the terminal sends a [typing receipt](../design/decisions.md#164--acknowledge-host-input-interruptions-independently) for that letter. Enter remains unconfirmed.

A status read acknowledges the snapshot it returns. Another change can occur before the terminal sees the reply, even within the same generation. The terminal checks closures first. If it observes changed status while serving buffered text, it reads that status and returns `WOULD_BLOCK`. The runtime waits and retries. Only a fresh readiness check permits delivery.

If either grant closes, the terminal drops the entire input binding. The current line, caret, view and application grants survive. After an authorized issuer offers a complete new set through [SESSION_INPUT](../code/abi.md#graphical-terminal-io), the terminal resets the stream for a surviving reader and checks current status. Ctrl+] restores delivery. The [status diagnostic](../../tools/test_grid.py#L525) supplies a new set from a live service. On normal boot the replacement service rebinds both live terminals. The application keeps its original READ and LINE_EDIT handles and waits for fresh input.

The paired [reader queue](../../user/compositor/event_queue.odin) protects 32 positions per source and shares 32 more within a terminal. It limits repeats from 16 queued keyboard events. The separate byte service limits repeats from 32 of 64 positions. If deliberate input overflows the queue, it stops delivery and sends a warning action. The view shows `Input lost - Ctrl+]`. The user can refocus to resume with fresh input. See [Q35 checks](../../tools/test_grid.py#L359).

### Changing the reader

The [terminal](../../user/compositor/foreground.odin) tracks up to 32 jobs per session. The root shell and each workspace keep distinct [controllers](../code/abi.md#graphical-terminal-io). Starting an interactive child suspends its parent. The terminal commits the old editing boundary, clears the queue, revokes all read, editing and clear grants including copies, and pauses the input service.

Each child starts inactive. A workspace acquires its own reader and line editor. For `edit`, the launching shell passes the pair to the editor and keeps its controller until return. [Save As](../design/decisions.md#071--let-the-shell-authorize-save-as) renews the pair once for the shell’s picker and again for the editor, keeping the same command ID. Only the youngest job may read, and only after both grants have been issued. When a waiting shell resumes, the terminal retires every younger controller and issues a fresh pair for that shell.

At [ordinary Save](../design/decisions.md#072--keep-the-editor-responsive-during-publication), the active editor keeps its pair. It asks the session to clear queued text and reset repeat state with `rt.fresh_input`. The input service refreshes the driver generation only for the selected terminal. Save As already gets that boundary when the picker returns.

The first valid READ is the readiness signal. The input service resets the driver, including its prefetched key and completed backlog, and starts a new generation. It preserves the compositor’s focus selection. Ordinary return from an output-only command preserves the reader. A deliberate stop renews the activation and discards pending keys. After a failure the view shows `Input lost - Ctrl+]`. Wait for the warning and prompt, then press Ctrl+] to resume. That shortcut is consumed.

### Input recovery and its limits

The [nested job checks](../../tools/test_grid.py#L1177) cover synchronous return and failed handoffs. Input service recovery preserves live terminals. [Ctrl+C](13-shell-and-commands.md#1311-stopping-a-command) travels through input status, so a full byte queue cannot hide it. The [session copy](../design/decisions.md#079--keep-a-private-recovery-copy-in-each-terminal) survives editor termination. The editor rejects excess input without discarding the existing draft. A session exit or VM reset can still lose unsaved text.

On paired Q35 the [input service](../../user/compositor/device_input.odin) can try once to [resynchronize a stalled pointer](../design/decisions.md#157--recover-a-stalled-pointer-without-replaying-input) while the keyboard continues. Only after confirmed driver exit and a fresh match can it offer a [separate spare](../design/decisions.md#158--keep-a-spare-pointer-available-on-paired-q35). With a recognized primary tablet, move the arrow over a terminal and click once to select it. Hover keeps the keyboard in its current window. The first click inside an inactive text area only selects its window. Wait for the teal title bar and text cursor before typing. Ctrl+] remains available. If the pointer stops, release held buttons. When the title shows **F11 resume pointer** or **F11 spare pointer**, press and release F11 once. Wait for the ordinary title and move the pointer before trying a new click. The old gesture has ended. **Pointer offline** leaves keyboard use and saving available. The [targeting design](../design/decisions.md#161--let-the-scene-controller-collect-pending-targeting-questions) keeps both device reads available while the scene controller determines the target.

### The accepted input design

[M2](18-roadmap-and-limits.md#m2--keyboard-input) covers the Q35 keyboard. The two supervised terminals and [diagnostic editors](../../tools/test_grid.py#L2981) each have a private read, status and target grant. A window cannot use the other window’s methods, even if it knows the current generation. Normal terminal applications still use READ and leave focus and generation checks to the services. [M3](18-roadmap-and-limits.md#m3--window-management) applies these rules to two full terminal sessions.

| Decision | Rule |
|---|---|
| [033 · Foreground ownership](../design/decisions.md#033--give-each-terminal-one-foreground-job-at-a-time) | Each interactive job has its own context. Every foreground activation gets fresh read and editing grants, delegated copies included, and undelivered input expires with the activation. After an unexpected failure the user must deliberately reactivate, and that action is consumed. |
| [034 · Input service](../design/decisions.md#034--run-a-dedicated-input-service-per-graphical-session) | One trusted input service per graphical session alone receives the driver's key stream, applies layouts, modifiers and shortcuts, and delivers committed text and editing actions. Init owns its wait handle. |
| [040 · Input generations](../design/decisions.md#040--bind-input-generations-to-authorized-targets) | Two independent checks: a capability proves authority, and a generation identifies one uninterrupted delivery interval bound to the current window focus and foreground activation. Every focus or job change starts a fresh generation. The driver discards prefetched and already completed events at the handoff. Queued work keeps its original generation and is rejected once obsolete. |
| [041 · Full queues](../design/decisions.md#041--keep-controls-responsive-when-input-queues-fill) | Releases, modifiers, trusted shortcuts and cancellation keep working while a reader is stalled. Automatic repeats are suppressed first. If intentional input cannot be retained, delivery stops for that generation, a pending Enter is cancelled, a trusted warning appears and recovery needs a deliberate action. |
| [042 · Scoped reads](../design/decisions.md#042--let-recipients-read-input-when-ready) | The input service keeps a bounded queue per target and publishes readiness. Recipients read when they have room. The service never calls a recipient or waits for it. |
| [043 · Input status](../design/decisions.md#043--publish-input-status-separately-from-queued-keys) | A separate status endpoint per target reports the generation, delivery state and unresolved interruptions, so a full receiver can still observe cancellation. Status is reconciled before input is delivered. |
| [044 · Key repeat](../design/decisions.md#044--schedule-key-repeat-in-the-input-service) | The input service schedules repeat from the original press while the key is held, ignores device repeat reports for text and edits, never repeats a shortcut and cancels the schedule on release, handoff or lost authority. |
| [045 · Absolute deadlines](../design/decisions.md#045--wait-for-events-until-an-absolute-deadline) | Reuse the repeat deadline across wakeups. If release and expiry coincide, handle release first. |
| [046 · Timer interrupts](../design/decisions.md#046--arm-the-timer-for-the-earliest-required-wakeup) | The kernel arms the earliest required wakeup and accounts for CPU time separately. The input service decides whether a repeat is still valid. |
| [050 · Endpoint closure](../design/decisions.md#050--report-each-closed-endpoint-in-a-wait) | If the status grant closes while data is ready, discard pending Enter and preserve the draft. Require a valid binding and current status before accepting fresh input. |

In an [installed window](../guides/local-applications.md#open-field-beside-two-terminals), the scene reports space for up to 64 keys and the input service retains up to 64 more. A focus change retires unread typing. If the queues overflow, the title reports loss even while the application is busy. Wait for **Input lost. F5 then Enter**, press **F5** and **Enter**, then check focus and the surviving text. The desktop consumes this action.

A terminal editor keeps reading through its ordinary input grant. The services and runtime handle generations, repeats, stale events and recovery. See [waits and deadlines](05-tasks-scheduling-interrupts.md#58-readiness-and-timeouts).

## 12.7 The view

Each [grid view](../../user/compositor/grid_view.odin) runs as `reader` or `reader2`. It waits for its own [version 1 control messages](../code/abi.md#graphical-terminal-io), snapshot updates and endpoint closure. The desktop can keep serving the other window and collecting exits while this view is busy.

| Work | Effect |
|---|---|
| Bind | Fetch a PAINT grant on VIEW_BIND, draw the first complete frame and acknowledge its binding on VIEW_ACTION. |
| Select (older grid) | Fetch the current selection on VIEW_ACTION. Present under that ID and acknowledge the result. A newer selection supersedes the old one. |
| Replace | Exit for clean replacement. |
| Repaint | Force a full redraw in diagnostic images. |

The view reads complete snapshots through SCREEN_READ and compares glyphs with the last accepted [bitmap grid](../../shared/terminal/grid.odin). Ordinary unchanged images need no frame. The [paired grid](11-graphics-and-display.md#bulk-composition) can reuse matching rows in its working image and lend that image to the scene for a bounded copy. On the Bochs path the view first clears the whole changed span, including old ink and any vacated caret. It can then omit blank margins when sending each ASCII glyph. Full frames still render complete cells. After the first complete frame, the paired scene can submit the trusted focus cue over retained content. The submitted cue names the selection and exact image. Only a matching display completion can start the new input interval. The older grid still asks the view for a tagged presentation. The [compositor](../../user/compositor/grid_chrome.odin) clips client updates to the body, restores pixels beneath the previous caret and draws the current one from validated coordinates. It draws the header itself. An acknowledgement to the desktop cannot grant keyboard input.

The compositor can show `Waiting - Ctrl+]` during replacement or if an attached view takes over a second to acknowledge selection. Press Ctrl+] to switch to a healthy sibling. The delay triggers no restart. A late frame cannot take the keyboard back.

The [serial diagnostic](#129-the-terminal-diagnostic) still registers a CONTROL endpoint. Its supervisor binds the paint grant, controls focus, changes the flow width and can request exit or inject a fault. Flow and shaped text use full rendering.

**Rendering** ([`display.odin`](../../shared/terminal/display.odin)):

- The window starts at 660 × 344 pixels. Terminal and application windows share a 40-pixel title bar with the ☿ icon on the left. Floating windows also have three controls on the right. The terminal title reads `Zosimos Terminal`. The focused window has a teal frame. The other frames are blue-grey. The title and the eight-pixel sides and bottom of each floating window change colour together. Only the focused terminal shows its text cursor. If selection is delayed or input is lost, the header shows an amber accent and recovery instructions.
- The grid starts with 44 × 8 cells. Each cell stays 13 × 28 pixels as the grid [changes size](#resizing-a-grid). Printable ASCII uses the console's glyph masks. Any other cluster is drawn as compact hexadecimal digits of its first code point, inside its cells.
- A three-pixel underline caret at the editing position, hidden when inactive.
- Flow sessions wrap each paragraph to the view's width using per-glyph advances. Wrapping is local to the view and never changes the session.

The first frame, a new paint grant or a snapshot retry requires a full repaint. If the compositor rejects the previous base the view rebuilds from its validated snapshot. The [pixel and call checks](../../user/compositor/damage_test.odin) compare both paths. Applications continue to use the same text and editing grants.

## 12.8 Recovery

| Event | What happens on the normal grid | Preserved |
|---|---|---|
| Minimize | The window leaves the visible stack. A visible peer can take focus. Use the bottom strip or left Alt+Tab to retrieve either terminal, even with both minimized. | View, session, current size and any saved restore rectangle |
| Ctrl+W | The desktop clears focus, commits the close to the session and retires the grants and surface. It selects a visible survivor through the usual presentation check. A minimized survivor stays on the strip. Ctrl+Enter restores an inactive view once the desktop collects the old reader on exit. From an empty desktop, it reopens the last selected window, defaulting to the first after supervisor loss. | Session text, foreground job and draft |
| View exits or faults | The desktop collects it, withdraws snapshot and paint access and abandons the frozen transfer. A clean replacement costs no retry. Each session allows three automatic replacements. A replacement starts inactive. | Session, draft, caret and healthy sibling input |
| View retries exhausted | The compositor shows `Terminal view unavailable` in the same slot. Ctrl+] skips panels. Ctrl+T retries one view. With both down, repeated attempts alternate after failure. Press Ctrl+] to select the recovered view. | Both sessions, placement and independent retry counts |
| Session process exits | The panel says `Terminal session ended`. Unsaved changes in that session may be lost. Press the displayed Ctrl+1 or Ctrl+2 for [one fresh session](../design/decisions.md#083--contain-session-loss-to-one-terminal), then Ctrl+] to focus. Check saved files before repeating a write. | The other terminal, its own jobs and private draft. A new session starts empty. |
| Shell exits or faults | The session revokes every controller, the active pair and any clear grants. Init reports the exit and starts a replacement within its retry budget. Ctrl+] reactivates input. | Session text and a fresh prompt |
| Shell retries exhausted | Select `Stopped - Ctrl+]` with Ctrl+]. Press Ctrl+R only when the header shows `Retry with Ctrl+R`. After [one restart](../design/decisions.md#081--allow-one-user-requested-shell-retry-in-the-original-terminal), press Ctrl+] to resume and use `edit` to recover a draft. A failed attempt requires a new gesture. | Original terminal and private draft, sibling input and jobs |
| Desktop supervisor exits | Attached views stop and input pauses. The [successor](11-graphics-and-display.md#115-layout-and-compositor-recovery) rebuilds open views and failed panels while keeping closed slots detached. Press Ctrl+] to restore focus. | Both sessions, shells and drafts |
| Floating renderer exits during composition | The scene can [retry the frozen job once](11-graphics-and-display.md#bulk-composition) with a new worker. A stale completion cannot switch the image. | Live scene, terminal sessions and grants |
| Compositor faults | [The desktop restores the last collected layout](11-graphics-and-display.md#115-layout-and-compositor-recovery) when valid and reconnects open views without focus. A minimized view can stay hidden. Press Ctrl+] to refocus or select a name from the strip. | Sessions, shells, input service and applications |
| Input service faults | A new provider binds each route. The scene fetches its fresh focus grant. Press Ctrl+] to resume. | Both sessions, shells, applications, views, keyboard driver and compositor |
| Host Vulkan or Zosimos GTK window exits unexpectedly | The launcher normally pauses QEMU and tries one replacement. Follow the [reconnection prompt](../guides/getting-started.md#recovery) in the host terminal after further losses. | The same VM and its running sessions |
| Paired display driver exits | Input stops. A stale focus cue can remain. F12 needs a working guest display driver. The launcher lifts its own reconnect pause so work can continue. | Durable saves survive a restart. Uncommitted changes can be lost. |
| Keyboard driver exits, including generation exhaustion | `Keyboard driver stopped` can appear while the system checks the spare. Follow the instruction below the title. | Existing work stays in memory until reset. |
| Desktop, input or compositor restart limit reached | The title reads `Keyboard service stopped`, `Compositor stopped` or `Desktop supervisor stopped`. The recovery prompt offers [one retry](../design/decisions.md#082--retry-a-stopped-desktop-through-the-boot-devices). A failed attempt needs a new gesture. | Both surviving sessions, foreground work, private drafts and automatic retry limits |

### Full-screen recovery messages

Read the middle line of the [recovery screen](../../user/display/stopped.odin). The title can stay the same while the instruction changes. If the host reports **Display stopped**, the picture is stale. Ignore any recovery prompt on it.

- `Stopping desktop services...` and `Checking the standby keyboard...` mean wait. A slow keyboard can return without a switch.
- Press and release **F12** once when the middle line reads `Press and release F12 to retry the desktop.` or `Press and release F12 to use the spare keyboard.`
- If the instruction says `Press and release F12 for the next step.`, press and release **F12**. Wait for `Press F11 to confirm the spare keyboard.` or `Press F11 to confirm desktop recovery.` Release any held keys and press **F11** once to confirm. This second step applies to paired guests without a host focus link, including keyboard-only QEMU GTK. Switching away can advance the first prompt while F12 is still down.
- When you see `Restoring the desktop...`, wait for the desktop to redraw. If the desktop is empty, reopen a terminal with **Ctrl+Enter**. Press **Ctrl+]** to select a terminal and wait for the text cursor before typing.
- `Input is disabled for this boot.` means F12 cannot restore input. The paired kit shows `Keyboard unavailable`, for example if the spare also fails. Builds without standby support show `Keyboard driver stopped`. You can still exit through the host.

The last line always reads `Resetting the VM can lose unsaved changes.`

Paired init can [offer F12 on one verified standby keyboard](../design/decisions.md#159--recover-the-desktop-with-a-standby-keyboard) after driver exit. The paired kit starts the primary keyboard and can start the primary tablet after essential admission. Both spare devices start dormant. A fresh match and F11 confirmation can activate the spare tablet once. The [port design](../design/decisions.md#160--identify-standby-input-by-a-dedicated-q35-port) distinguishes a spare before driver access. Under the [persistent stall rule](../design/decisions.md#162--retire-a-persistently-unresponsive-primary-keyboard-driver), an unanswered read alone cannot authorize switching.

## 12.9 The terminal diagnostic

`make run-terminal` boots `build/terminal.img`, built by [`tools/terminal_image.py`](../../tools/terminal_image.py) with a test init and a [test supervisor](../../user/compositor/terminal_supervisor.odin) in the shell's place. COM1 supplies synthetic keys typed in the host terminal. It runs the normal shell binary under the selector `interpreter`.

| Key | Effect |
|---|---|
| Ctrl+] | Toggle focus. While detached, reattach (inactive). |
| Ctrl+F | Switch to the other session (grid ↔ flow). Each has its own shell. The new one starts inactive. |
| Ctrl+W | Flow only: alternate full and half reading width |
| Ctrl+G | Write a font sample including Arabic and Devanagari |
| Ctrl+R | Fault the compositor and recover |
| Ctrl+D / Ctrl+T | Close / fault the view. The session keeps running. |
| Ctrl+E (detached) | Run `echo detached` with only the session's WRITE grant |
| Ctrl+U (detached) | Exercise UTF-8 packet splitting and permission checks on WRITE |

`make test-terminal-session` checks reattachment and detached output headlessly. The optional HarfBuzz build (`make run-shaped-terminal`, `make test-terminal-shaping`) shapes whole single-script lines through the replaceable [shaping interface](../../shared/shape/shape.odin) ([ADR 032](../design/decisions.md#032--keep-text-layout-native-and-the-shaper-replaceable)). Full shaping, bidirectional layout, font fallback and line breaking are post-MVP.
