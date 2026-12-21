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

**Graphical direction.** The accepted design defines windows, surfaces, buffer access, presentation and completion in native terms. Ordinary apps would not need Vulkan ([HW-11](../../hardware-profiles.md#graphics-api-and-vulkan-baseline)). Essential desktop services stay the same when the user changes desktop shells ([HW-14](../../hardware-profiles.md#display-server-and-compositor)). None of this is implemented.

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
