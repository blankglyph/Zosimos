# 24 · Application platform

[Design by topic](../README.md) › [E · Running programs](README.md) · Previous: [23 · System libraries and ABI](23-system-libraries-and-abi.md) · Next: [25 · Resource limits and accounting](25-resource-limits-and-accounting.md)

**Status: Partial.** Terminal applications can open a user-selected document, edit it and save it. No interface exists yet for third-party graphical applications.

## Overview

Beyond system calls, applications build on shared services and conventions:

- A windowing and UI toolkit.
- Open and save dialogs.
- File associations: which app opens which document.
- Clipboard, notifications and search.
- A packaging format.

A good platform lets an independent developer build a useful app without understanding OS internals, and behaves consistently across apps.

## How it works

**Terminal programs.** An ordinary tool writes plain UTF-8 through WRITE. Escape sequences carry no commands, so printing untrusted text is safe. Interactive programs receive separately granted, typed operations: READ for keys, LINE_EDIT to replace the editable line and caret, and TERMINAL_CLEAR ([ADR 029](../../decisions.md#029--separate-terminal-text-from-interactive-operations)).

**Opening a document.** `open PATH with APP` is the declared-action mechanism. Each boot program's index entry declares which actions it understands. The shell resolves the path, opens a read-only document and launches the app with only that document and output, with no path argument and no parent folder. Init checks the declaration before starting the process, and the app calls `rt.read_document()` ([ADR 067](../../decisions.md#067--bind-declared-actions-to-caller-selected-resources)).

```mermaid
sequenceDiagram
    participant U as User
    participant Sh as Shell
    participant P as Provider
    participant I as Init
    participant A as App
    U->>Sh: open notes/todo.txt with app
    Sh->>P: resolve the path, open read-only
    P-->>Sh: document grant
    Sh->>I: launch app with output and the document, no path
    I->>I: check that app declares the read-document action
    I->>A: start
    A->>A: rt.read_document()
    A->>P: read through its document grant
    Note over A: cannot list the folder or open siblings
```

**Editing and saving.** The bundled editor shows how a document app behaves ([manual 13.8](../../../manual/13-shell-and-commands.md#138-the-editor)):

- It keeps a private working copy and saves complete replacements against the revision it loaded.
- It stays responsive while a save is in flight.
- For Save As, it asks the launching shell, which shows a picker and returns a grant for exactly one new name ([ADR 071](../../decisions.md#071--let-the-shell-authorize-save-as)).
- The editor never receives directory access.

```mermaid
sequenceDiagram
    participant U as User
    participant Ed as Editor
    participant Sh as Launching shell
    participant P as Provider
    U->>Ed: Ctrl+Shift+S
    Ed->>Sh: Save As request, with no path
    Sh->>U: picker with a suggested sibling name
    U->>Sh: confirm a path
    Sh->>P: prepare a grant for one missing name
    P-->>Sh: pending creation grant
    Sh-->>Ed: that grant and fresh input grants
    Ed->>P: Begin, Write, Commit
    P-->>Ed: published as a new document at revision 1
```

**Packaging.** A local application is built on the host from an [`app.toml`](../../../../examples/greet/app.toml) manifest into package format v1: a 296-byte header followed by one static ELF. The header holds the application UUID, ABI, requested capabilities and one command name. See [34 · Software installation](../g-lifecycle/34-software-installation-and-updates.md) and the [local applications guide](../../../guides/local-applications.md).

**Graphical direction.** The accepted design defines windows, surfaces, buffer access, presentation and completion in native terms. Ordinary apps would not need Vulkan ([HW-11](../../hardware-profiles.md#graphics-api-and-vulkan-baseline)). Essential desktop services stay the same when the user changes desktop shells ([HW-14](../../hardware-profiles.md#display-server-and-compositor)). The [terminal grid and separate diagnostics](../f-user-facing/27-graphics-stack.md#window-management) exercise parts of this design. Installed apps still have no graphical interface.

## Game developers

**An independent developer cannot yet ship an interactive game through the installed application path.** A developer can build and install an [output-only command](../../../guides/local-applications.md). Both the [package reader](../../../../shared/application/package.odin#L28) and [launcher](../../../../user/init/main.odin#L587-L591) enforce that limit. Even a small game that draws its own pixels and reads one key needs permissions that path cannot grant.

Use this example when applying the [design priorities](../../decisions.md#design-priorities). A developer changes a level, runs it from an editor and exports a build. A player aims while the next area loads and the game saves a checkpoint. The player switches windows while holding fire, then returns. What does each person need to know if the game briefly freezes?

| Who | Questions to ask |
|---|---|
| Player | Did the shot land where I aimed? Can I switch away immediately and return without firing? Is my checkpoint safe after a restart? |
| Game creator or small team | Can I iterate on a scene, inputs and sound without rebuilding the OS? Can I ship the same assets I tested and reproduce a player's report with the right build and save? |
| Engine, middleware and port developers | Can my own loop wait for input, work completion or the next simulation tick? Can I tell which devices and rendering features are available, detect loss and rebuild only what failed? |
| Editor, build and test tool authors | Can I launch and debug just the test build, keep its saves apart from the player's, run automated tests without a display and match a slow frame to an asset request or a display delay? |

### How the intended system fits

| Area | Existing direction | What still needs a demonstration or decision |
|---|---|---|
| Simulation and controls | An engine could use [absolute deadlines](../a-kernel-core/09-time.md) for simulation and interpret [authorized input](../../decisions.md#105--select-windows-by-lifetime) without waiting for widget gestures. | The paired terminals support a keyboard and tablet. Mouse aiming remains diagnostic. Can the engine distinguish [motion before and after a simulation tick](../f-user-facing/28-input.md#pointer-input)? How do two players reconnect controllers without exchanging assignments or inheriting a held button? |
| Rendering | [HW-11](../../hardware-profiles.md#graphics-api-and-vulkan-baseline) allows software clients and direct Vulkan clients. [Buffer release](../../decisions.md#085--release-each-buffer-after-its-last-use) and presentation are separate events. | The guest uses software rendering. Vulkan in the release runs on the host. Can an engine pace frames, identify a dropped frame, handle a refused resize and rebuild after GPU loss through public calls? |
| Streaming and parallel work | [Waitable operations and isolated workers](../../decisions.md#052--combine-synchronous-calls-with-waitable-operations) provide a starting point for loading the next area. | One CPU, single-threaded tasks and [fixed limits](25-resource-limits-and-accounting.md) constrain the prototype. Can a real engine run its jobs, stream assets and save concurrently within memory and I/O budgets? |
| Shipping and saves | [Immutable builds](../../decisions.md#3--bundles-and-versions) keep code and assets together. [Private profiles](../../decisions.md#5--private-profiles) distinguish persistent saves from rebuildable shader caches. | Packages contain a single executable. How does a patch migrate a save safely if an older build is still running or the player rolls back? |
| Sound and online play | [Tentative audio](../f-user-facing/29-audio.md) covers timing, route changes and capture. [Networking](../c-data/15-networking.md) has no implementation or selected interface. | Can the player keep hearing effects when voice permission ends? Can a game handle delayed packets and reconnect without repeating an action? Can a dedicated server run without desktop grants? |
| Development and support | [Host debugging](../g-lifecycle/35-logging-tracing-and-debugging.md) and an [experimental native runtime](23-system-libraries-and-abi.md) support prototype work. | Engine integration, project access, shader builds, profiling across services, crash diagnosis and supported deployment targets remain open. Test creating a game on Zosimos separately from exporting one to it. |

These questions guide reviews across subsystems. The [v0.2.0 application exercise](../../../manual/18-roadmap-and-limits.md#release-exercise) remains native Notepad.

## Design decisions

| Record | Choice |
|---|---|
| [ADR 029](../../decisions.md#029--separate-terminal-text-from-interactive-operations), [ADR 030](../../decisions.md#030--support-grid-and-flowing-terminal-sessions) | Plain UTF-8 output through WRITE. Interactive terminal operations are typed and granted separately. Grid and flow terminal layouts. |
| [ADR 067](../../decisions.md#067--bind-declared-actions-to-caller-selected-resources) | An application declares the actions it understands. The user selects the resource. |
| [ADR 068](../../decisions.md#068--publish-new-documents-on-first-save) | A new document appears only on its first successful save. |
| [ADR 071](../../decisions.md#071--let-the-shell-authorize-save-as), [ADR 072](../../decisions.md#072--keep-the-editor-responsive-during-publication) | The launching shell authorizes Save As. Editors stay responsive while saving. |
| [ADR 027](../../decisions.md#027--manage-installations-in-user-space) | One way to find, run, update, relocate and remove software, with stable application and installation identities. |
| [ADR 052](../../decisions.md#052--combine-synchronous-calls-with-waitable-operations) | Applications can wait for a slow operation and for input together. |
| [HW-11](../../hardware-profiles.md#graphics-api-and-vulkan-baseline) | Define windows, surfaces, buffer access, presentation and completion in native terms. |
| [HW-14](../../hardware-profiles.md#display-server-and-compositor) | Essential desktop services, including capture, use common native interfaces that do not change with the desktop shell. |
| [HW-15](../../hardware-profiles.md#hardware-acceleration) | Applications and services can use a library for GPU computation without a window or display access. Start with Vulkan compute. |

## Missing and open

- **Graphical apps.** No native window or toolkit API for applications.
- **Compute.** No GPU compute backend or acceleration library yet.
- **Desktop services.** No clipboard, notifications or desktop search.
- **Associations.** No file associations beyond declared actions.
- **Installed apps.** Installed commands support output only, with no document actions ([ADR 067](../../decisions.md#067--bind-declared-actions-to-caller-selected-resources)).

## Related topics

[23 · System libraries and ABI](23-system-libraries-and-abi.md) · [26 · Console, terminal and shell](../f-user-facing/26-console-terminal-and-shell.md) · [27 · Graphics stack](../f-user-facing/27-graphics-stack.md) · [34 · Software installation and updates](../g-lifecycle/34-software-installation-and-updates.md)

## Where to look

- **Source.** [`user/files/`](../../../../user/files/), [`shared/native/command.odin`](../../../../shared/native/command.odin), [`examples/greet/`](../../../../examples/greet/).
- **Manual.** [Native runtime and applications](../../../manual/08-native-runtime-and-apps.md), [Opening a document](../../../code/abi.md#opening-a-document), [Local applications guide](../../../guides/local-applications.md).

<!-- decision-index -->
## Decision coverage

[Code, checks and obligations](../../coverage.md) · Run `python3 tools/decisions.py lookup topic:24` for the full list.

**Live**

- [005 · Give applications narrow handles](../../decisions.md#005--give-applications-narrow-handles)
- [007 · Keep service methods in user space](../../decisions.md#007--keep-service-methods-in-user-space)
- [014 · Separate executable selection from boot packaging](../../decisions.md#014--separate-executable-selection-from-boot-packaging)
- [019 · Define native tools by their actions](../../decisions.md#019--define-native-tools-by-their-actions)
- [021 · Resolve names from granted collections](../../decisions.md#021--resolve-names-from-granted-collections)
- [028 · Separate each terminal session from its view](../../decisions.md#028--separate-each-terminal-session-from-its-view)
- [031 · Freeze the v0.1.0 MVP](../../decisions.md#031--freeze-the-v010-mvp)
- [068 · Publish new documents on first save](../../decisions.md#068--publish-new-documents-on-first-save)
- [071 · Let the shell authorize Save As](../../decisions.md#071--let-the-shell-authorize-save-as)
- [072 · Keep the editor responsive during publication](../../decisions.md#072--keep-the-editor-responsive-during-publication)
- [075 · Bind update approval to the exact build](../../decisions.md#075--bind-update-approval-to-the-exact-build)

**Partial**

- [027 · Manage installations in user space](../../decisions.md#027--manage-installations-in-user-space)
- [029 · Separate terminal text from interactive operations](../../decisions.md#029--separate-terminal-text-from-interactive-operations)
- [030 · Support grid and flowing terminal sessions](../../decisions.md#030--support-grid-and-flowing-terminal-sessions)
- [034 · Run a dedicated input service per graphical session](../../decisions.md#034--run-a-dedicated-input-service-per-graphical-session)
- [041 · Keep controls responsive when input queues fill](../../decisions.md#041--keep-controls-responsive-when-input-queues-fill)
- [042 · Let recipients read input when ready](../../decisions.md#042--let-recipients-read-input-when-ready)
- [052 · Combine synchronous calls with waitable operations](../../decisions.md#052--combine-synchronous-calls-with-waitable-operations)
- [067 · Bind declared actions to caller-selected resources](../../decisions.md#067--bind-declared-actions-to-caller-selected-resources)
- [077 · Reconcile interrupted editor saves](../../decisions.md#077--reconcile-interrupted-editor-saves)
- [085 · Release each buffer after its last use](../../decisions.md#085--release-each-buffer-after-its-last-use)
- [105 · Select windows by lifetime](../../decisions.md#105--select-windows-by-lifetime)
- [108 · Move retained images and adapt resize work](../../decisions.md#108--move-retained-images-and-adapt-resize-work)
- [111 · Close a window independently of its process](../../decisions.md#111--close-a-window-independently-of-its-process)
- [114 · Adapt resize feedback while waiting for content](../../decisions.md#114--adapt-resize-feedback-while-waiting-for-content)
- [119 · Switch individual windows in activation order](../../decisions.md#119--switch-individual-windows-in-activation-order)
- [130 · Secure capacity through resource owners](../../decisions.md#130--secure-capacity-through-resource-owners)
- [163 · Keep the live command visible during scrollback](../../decisions.md#163--keep-the-live-command-visible-during-scrollback)
- [166 · Bound v0.2.0 to one desktop and an installed editor](../../decisions.md#166--bound-v020-to-one-desktop-and-an-installed-editor)
- [HW-11 · Graphics API, Vulkan version, surface transport](../../hardware-profiles.md#accepted-choices)
- [HW-14 · Display server and compositor, recovery, focus, keyboard, input service placement](../../hardware-profiles.md#accepted-choices)

**Diagnostic**

- [096 · Measure the persistent candidate with an ordinary application](../../decisions.md#096--measure-the-persistent-candidate-with-an-ordinary-application)
- [116 · Make tiling policy replaceable](../../decisions.md#116--make-tiling-policy-replaceable)
- [117 · Split a selected pane explicitly](../../decisions.md#117--split-a-selected-pane-explicitly)

**Design**

- [HW-06 · Mobile support](../../hardware-profiles.md#accepted-choices)
- [HW-15 · Hardware acceleration](../../hardware-profiles.md#accepted-choices)

**Tentative**

- [135 · Share one audio graph across desktop and professional workloads](../../decisions.md#135--share-one-audio-graph-across-desktop-and-professional-workloads)
- [137 · Negotiate audio streams through one native interface](../../decisions.md#137--negotiate-audio-streams-through-one-native-interface)
- [141 · Isolate audio processing by authority and failure impact](../../decisions.md#141--isolate-audio-processing-by-authority-and-failure-impact)

<!-- /decision-index -->
