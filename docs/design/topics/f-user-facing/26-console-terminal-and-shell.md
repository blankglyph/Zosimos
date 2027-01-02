# 26 · Console, terminal and shell

[Design by topic](../README.md) › [F · User-facing](README.md) · Previous: [25 · Resource limits and accounting](../e-programs/25-resource-limits-and-accounting.md) · Next: [27 · Graphics stack](27-graphics-stack.md)

**Status: Implemented** for the v0.1.0 scope: two supervised graphical terminals and a serial console. The current paired desktop adds [scrollback](../../../manual/12-terminal-and-input.md#123-the-sessions-text-model) and [resizable floating terminals](../../../guides/desktop.md). Background jobs remain open.

## Overview

Three pieces cooperate in a text interface:

- **Console.** The most basic text device, used for boot and diagnostic messages.
- **Terminal.** Displays text, tracks a cursor and delivers keystrokes.
- **Shell.** Reads command lines, finds programs, starts them with arguments and reports how they ended.

In Unix-like systems the terminal protocol mixes text with escape sequences that move the cursor or change colors, and job control lets several commands share one terminal.

## How it works

**Three separate processes per terminal** ([manual 12.1](../../../manual/12-terminal-and-input.md#121-architecture)):

| Process | Owns | Survives |
|---|---|---|
| [Terminal session](../../../../user/compositor/terminal_session.odin) | Text, caret, editing boundary, local input queue | View, compositor and shell replacement |
| [Shell](../../../../user/shell/main.odin) | Current command, 32 recalled lines, working directory, job control | View replacement |
| Terminal view | Nothing durable. It draws the session's snapshot | Nothing. A new view redraws from the session |

Programs keep running and writing while a window is closed, replaced or slow, because the session never waits for a view.

In this diagram arrows point from the caller to the service it calls:

```mermaid
flowchart LR
    SHELL["Shell"] -->|"READ, WRITE, LINE_EDIT"| SESS["Terminal session<br/>text, caret, input queue"]
    ECHO["echo"] -->|"WRITE only"| SESS
    SESS -->|"pulls input and status"| INPUT["Input service"]
    INPUT -->|"reads keys"| KBD["Keyboard driver"]
    INPUT -->|"paired pointer reports"| PTR["Tablet driver"]
    VIEW["Terminal view"] -->|"reads snapshots"| SESS
    VIEW -->|"PAINT"| COMP["Compositor"]
    COMP -->|"PRESENT"| DISP["Display"]
    COMP -->|"activates the focused target"| INPUT
    DESK["Desktop supervisor"] -->|"session control"| SESS
    DESK -->|"layout and window selection"| COMP
```

**Running a command.** When you type `write note hello` and press Enter:

1. The shell parses quoting itself. Only the shell interprets spaces and escapes.
2. It registers the operation with init and binds Ctrl+C before touching storage, so even a slow lookup can be cancelled ([ADR 064](../../decisions.md#064--control-foreground-work-from-preparation-through-completion)).
3. It resolves the path from its working directory grant and prepares narrow grants: an existing document, or permission to create one name.
4. It asks init to launch the program with those grants and a fresh branch of its output grant.
5. It waits for completion, then withdraws every copy of that output grant before printing the next prompt ([ADR 062](../../decisions.md#062--scope-terminal-output-to-the-command)).

```mermaid
sequenceDiagram
    participant U as User
    participant Sh as Shell
    participant I as Init
    participant P as Provider
    participant F as File tool
    participant T as Terminal session
    U->>Sh: write note hello, then Enter
    Sh->>Sh: parse words and quoting
    Sh->>I: register the operation, bind Ctrl+C
    Sh->>P: resolve "note" from the working directory
    P-->>Sh: grant to create exactly that one name
    Sh->>I: launch the file tool with the grant and an output copy
    F->>P: Begin, Write, Commit
    opt the tool prints something
        F->>T: WRITE through its scoped output copy
    end
    F->>F: exit
    Sh->>Sh: collect the exit, withdraw every output copy
    Sh->>T: draw the next prompt
```

**Text and editing authority are separate.** WRITE carries plain UTF-8. Escape sequences are just text. Editing the input line, clearing the screen and reading keys are separate, typed operations, granted only to the current foreground job ([ADR 029](../../decisions.md#029--separate-terminal-text-from-interactive-operations)).

**One foreground job.** Each terminal keeps a stack of job contexts: the shell, a nested `workspace` shell and the editor. Only the youngest may read input. Each activation gets fresh read and edit grants, and returning to a suspended shell gives it new ones. Undelivered keys never carry over to a different job ([ADR 033](../../decisions.md#033--give-each-terminal-one-foreground-job-at-a-time)).

```mermaid
flowchart LR
    subgraph STACK["Job contexts in one terminal, youngest first"]
        direction TB
        e["Editor<br/>active: holds fresh READ and LINE_EDIT"]:::active
        w["Workspace shell<br/>suspended: no input grants"]:::sus
        s["Main shell<br/>suspended: no input grants"]:::sus
        e ~~~ w ~~~ s
    end
    STACK -->|"editor exits"| R["Its grants are retired.<br/>The workspace resumes<br/>with new grants.<br/>Queued keys are discarded."]
    classDef active fill:#66bb6a,color:#000000,stroke:#2e7d32
    classDef sus fill:#eeeeee,color:#000000,stroke:#757575
```

**Snapshots.** The session numbers each committed change. A view fetches a complete snapshot, redraws only what changed against what it last presented and rebuilds fully after any replacement ([ADR 036](../../decisions.md#036--version-terminal-snapshots-and-redraw-changed-regions)).

**Resizing and history.** The paired grid starts at 44 columns and eight rows. The session keeps up to 64 rows in total. Scrolling exposes earlier output above a separator while keeping the active command visible. A wheel step can move the other terminal’s viewport without changing the keyboard target.

The [scene](../../../../user/compositor/composition.odin) uses a separate size grant to propose a change. The [session](../../../../user/compositor/session_size.odin) previews it on a copy. It [rewraps soft lines](../../../../shared/terminal/reflow.odin), preserves hard breaks and checks that the current prompt and the full line edit can still fit. The session applies the size to the latest text after display confirmation. If reflow would lose retained text, the previous grid stays in use. A launch without space for the larger surfaces can still use the fixed grid.

**Shell features.** Command recall, Tab completion for commands, help topics and paths, command-specific help and failure messages that suggest a next step ([ADR 019](../../decisions.md#019--define-native-tools-by-their-actions)). Paths start from named bindings such as `@projects` ([14 · File systems](../c-data/14-file-systems.md)).

**Serial console.** On serial boots an essential [console](../../../../user/console/main.odin) drives COM1 and serves the same READ and WRITE operations to one shell.

## Design decisions

| Record | Choice |
|---|---|
| [ADR 008](../../decisions.md#008--separate-the-executable-name-from-arguments), [ADR 015](../../decisions.md#015--derive-argument-limits-from-the-launch-format) | Only the shell interprets quoting. Interactive lines hold 256 printable ASCII bytes and 128 words. |
| [ADR 009](../../decisions.md#009--wait-for-readiness-outside-a-call) | The console returns WOULD_BLOCK and publishes readiness instead of blocking. |
| [ADR 017](../../decisions.md#017--supervise-the-shell-in-init) | Init supervises each shell with four automatic attempts per terminal per boot. The [grid retry control](../../decisions.md#081--allow-one-user-requested-shell-retry-in-the-original-terminal) can request one more. |
| [ADR 019](../../decisions.md#019--define-native-tools-by-their-actions) | Keep quoting, navigation, help, recall, Tab completion and failure messages in the shell. Tools operate on delegated objects. |
| [ADR 028](../../decisions.md#028--separate-each-terminal-session-from-its-view) | Each terminal session is a service independent of the window that shows it. |
| [ADR 029](../../decisions.md#029--separate-terminal-text-from-interactive-operations), [ADR 030](../../decisions.md#030--support-grid-and-flowing-terminal-sessions) | Plain text is separate from editing authority. Grid layout is the default. Flow layout is optional. |
| [ADR 033](../../decisions.md#033--give-each-terminal-one-foreground-job-at-a-time) | One foreground job per terminal, with fresh grants on every activation. |
| [ADR 183](../../decisions.md#183--keep-the-terminal-editor-open-on-save) | Keep editing after Save or Save As. Offer Save and quit from the quit prompt. Escape or another edit during publication keeps the draft open. |
| [ADR 036](../../decisions.md#036--version-terminal-snapshots-and-redraw-changed-regions), [ADR 038](../../decisions.md#038--let-the-session-control-grid-resizing) | Versioned snapshots and selective redraw. Only the session commits a grid size change. |
| [ADR 062](../../decisions.md#062--scope-terminal-output-to-the-command), [ADR 063](../../decisions.md#063--limit-process-control-to-authorized-commands), [ADR 064](../../decisions.md#064--control-foreground-work-from-preparation-through-completion) | Scope output to each command. `ps`, `stop` and Ctrl+C reach only authorized commands, including during preparation. |
| [ADR 069](../../decisions.md#069--keep-the-working-directory-by-grant), [ADR 073](../../decisions.md#073--page-directory-listings-with-optional-literal-filters) | The working directory is a live grant. Path completion uses paged, filtered listings. |

## Missing and open

- **Display.** Incremental snapshot transfer and a general resize notification for applications. The built-in editor keeps a 44-column editing area even in a wider terminal.
- **Editing.** General editing regions and rich text updates.
- **Jobs.** Commands for background and suspended jobs.
- **Compatibility.** A VT adapter for programs that expect escape sequences.

## Related topics

[24 · Application platform](../e-programs/24-application-platform.md) · [27 · Graphics stack](27-graphics-stack.md) · [28 · Input](28-input.md) · [32 · Service management](../g-lifecycle/32-service-management.md)

## Where to look

- **Source.** [`user/shell/`](../../../../user/shell/), [`user/compositor/terminal_session.odin`](../../../../user/compositor/terminal_session.odin), [`shared/terminal/`](../../../../shared/terminal/), [`user/console/main.odin`](../../../../user/console/main.odin).
- **Tests.** [`tools/test_grid.py`](../../../../tools/test_grid.py), [`tools/test_terminal_session.py`](../../../../tools/test_terminal_session.py), [floating windows](../../../../tools/test_floating.py), [keyboard adjustment and refusal](../../../../tools/test_window_controls.py), [switching and recovery](../../../../tools/test_tasks.py).
- **Manual.** [Terminal and input](../../../manual/12-terminal-and-input.md), [Shell and commands](../../../manual/13-shell-and-commands.md).

<!-- decision-index -->
## Decision coverage

[Code, checks and obligations](../../coverage.md) · Run `python3 tools/decisions.py lookup topic:26` for the full list.

**Live**

- [008 · Separate the executable name from arguments](../../decisions.md#008--separate-the-executable-name-from-arguments)
- [009 · Wait for readiness outside a call](../../decisions.md#009--wait-for-readiness-outside-a-call)
- [011 · Name startup grants and report I/O progress](../../decisions.md#011--name-startup-grants-and-report-io-progress)
- [015 · Derive argument limits from the launch format](../../decisions.md#015--derive-argument-limits-from-the-launch-format)
- [016 · Delegate output at launch](../../decisions.md#016--delegate-output-at-launch)
- [017 · Supervise the shell in init](../../decisions.md#017--supervise-the-shell-in-init)
- [019 · Define native tools by their actions](../../decisions.md#019--define-native-tools-by-their-actions)
- [021 · Resolve names from granted collections](../../decisions.md#021--resolve-names-from-granted-collections)
- [028 · Separate each terminal session from its view](../../decisions.md#028--separate-each-terminal-session-from-its-view)
- [031 · Freeze the v0.1.0 MVP](../../decisions.md#031--freeze-the-v010-mvp)
- [033 · Give each terminal one foreground job at a time](../../decisions.md#033--give-each-terminal-one-foreground-job-at-a-time)
- [036 · Version terminal snapshots and redraw changed regions](../../decisions.md#036--version-terminal-snapshots-and-redraw-changed-regions)
- [044 · Schedule key repeat in the input service](../../decisions.md#044--schedule-key-repeat-in-the-input-service)
- [060 · Activate input after the selected frame](../../decisions.md#060--activate-input-after-the-selected-frame)
- [061 · Contain repeated view failures](../../decisions.md#061--contain-repeated-view-failures)
- [062 · Scope terminal output to the command](../../decisions.md#062--scope-terminal-output-to-the-command)
- [063 · Limit process control to authorized commands](../../decisions.md#063--limit-process-control-to-authorized-commands)
- [064 · Control foreground work from preparation through completion](../../decisions.md#064--control-foreground-work-from-preparation-through-completion)
- [065 · Keep window control independent of renderer progress](../../decisions.md#065--keep-window-control-independent-of-renderer-progress)
- [066 · Protect one foreground command per terminal](../../decisions.md#066--protect-one-foreground-command-per-terminal)
- [068 · Publish new documents on first save](../../decisions.md#068--publish-new-documents-on-first-save)
- [069 · Keep the working directory by grant](../../decisions.md#069--keep-the-working-directory-by-grant)
- [071 · Let the shell authorize Save As](../../decisions.md#071--let-the-shell-authorize-save-as)
- [072 · Keep the editor responsive during publication](../../decisions.md#072--keep-the-editor-responsive-during-publication)
- [073 · Page directory listings with optional literal filters](../../decisions.md#073--page-directory-listings-with-optional-literal-filters)
- [078 · Require a live storage barrier before guest power changes](../../decisions.md#078--require-a-live-storage-barrier-before-guest-power-changes)
- [079 · Keep a private recovery copy in each terminal](../../decisions.md#079--keep-a-private-recovery-copy-in-each-terminal)
- [081 · Allow one user-requested shell retry in the original terminal](../../decisions.md#081--allow-one-user-requested-shell-retry-in-the-original-terminal)
- [083 · Contain session loss to one terminal](../../decisions.md#083--contain-session-loss-to-one-terminal)
- [103 · Integrate the host window with the guest keyboard](../../decisions.md#103--integrate-the-host-window-with-the-guest-keyboard)
- [183 · Keep the terminal editor open on Save](../../decisions.md#183--keep-the-terminal-editor-open-on-save)

**Partial**

- [027 · Manage installations in user space](../../decisions.md#027--manage-installations-in-user-space)
- [029 · Separate terminal text from interactive operations](../../decisions.md#029--separate-terminal-text-from-interactive-operations)
- [030 · Support grid and flowing terminal sessions](../../decisions.md#030--support-grid-and-flowing-terminal-sessions)
- [038 · Let the session control grid resizing](../../decisions.md#038--let-the-session-control-grid-resizing)
- [040 · Bind input generations to authorized targets](../../decisions.md#040--bind-input-generations-to-authorized-targets)
- [041 · Keep controls responsive when input queues fill](../../decisions.md#041--keep-controls-responsive-when-input-queues-fill)
- [042 · Let recipients read input when ready](../../decisions.md#042--let-recipients-read-input-when-ready)
- [043 · Publish input status separately from queued keys](../../decisions.md#043--publish-input-status-separately-from-queued-keys)
- [067 · Bind declared actions to caller-selected resources](../../decisions.md#067--bind-declared-actions-to-caller-selected-resources)
- [077 · Reconcile interrupted editor saves](../../decisions.md#077--reconcile-interrupted-editor-saves)
- [111 · Close a window independently of its process](../../decisions.md#111--close-a-window-independently-of-its-process)
- [130 · Secure capacity through resource owners](../../decisions.md#130--secure-capacity-through-resource-owners)
- [157 · Recover a stalled pointer without replaying input](../../decisions.md#157--recover-a-stalled-pointer-without-replaying-input)
- [158 · Keep a spare pointer available on paired Q35](../../decisions.md#158--keep-a-spare-pointer-available-on-paired-q35)
- [159 · Recover the desktop with a standby keyboard](../../decisions.md#159--recover-the-desktop-with-a-standby-keyboard)
- [161 · Let the scene controller collect pending targeting questions](../../decisions.md#161--let-the-scene-controller-collect-pending-targeting-questions)
- [162 · Retire a persistently unresponsive primary keyboard driver](../../decisions.md#162--retire-a-persistently-unresponsive-primary-keyboard-driver)
- [163 · Keep the live command visible during scrollback](../../decisions.md#163--keep-the-live-command-visible-during-scrollback)
- [164 · Acknowledge host input interruptions independently](../../decisions.md#164--acknowledge-host-input-interruptions-independently)
- [166 · Bound v0.2.0 to one desktop and an installed editor](../../decisions.md#166--bound-v020-to-one-desktop-and-an-installed-editor)
- [168 · Share window records across terminal and application owners](../../decisions.md#168--share-window-records-across-terminal-and-application-owners)
- [169 · Keep one exact native ABI and version application interfaces separately](../../decisions.md#169--keep-one-exact-native-abi-and-version-application-interfaces-separately)
- [170 · Protect complete RGB24 application images and recovery capacity](../../decisions.md#170--protect-complete-rgb24-application-images-and-recovery-capacity)
- [171 · Account for work in hierarchical resource groups](../../decisions.md#171--account-for-work-in-hierarchical-resource-groups)
- [175 · Back committed memory and reclaim idle caches by agreement](../../decisions.md#175--back-committed-memory-and-reclaim-idle-caches-by-agreement)
- [182 · Restore the previous application build offline](../../decisions.md#182--restore-the-previous-application-build-offline)

**Diagnostic**

- [032 · Keep text layout native and the shaper replaceable](../../decisions.md#032--keep-text-layout-native-and-the-shaper-replaceable)

**Design**

- [172 · Guarantee approved minimums and share spare capacity](../../decisions.md#172--guarantee-approved-minimums-and-share-spare-capacity)
- [173 · Share CPU time fairly and bound interactive preference](../../decisions.md#173--share-cpu-time-fairly-and-bound-interactive-preference)
- [177 · Share storage I/O fairly and advance urgent dependencies](../../decisions.md#177--share-storage-io-fairly-and-advance-urgent-dependencies)
- [189 · Compose capabilities per application action](../../decisions.md#189--compose-capabilities-per-application-action)
- [191 · Admit terminals and applications by available resources](../../decisions.md#191--admit-terminals-and-applications-by-available-resources)

<!-- /decision-index -->
