# 26 · Console, terminal and shell

[Design by topic](../README.md) › [F · User-facing](README.md) · Previous: [25 · Resource limits and accounting](../e-programs/25-resource-limits-and-accounting.md) · Next: [27 · Graphics stack](27-graphics-stack.md)

**Status: Implemented** for the v0.1.0 scope: two supervised graphical terminals and a serial console. Scrollback, live resizing and background jobs are missing.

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
    SESS -->|"pulls keys and status"| INPUT["Input service"]
    INPUT -->|"reads raw events"| KBD["Keyboard driver"]
    VIEW["Terminal view"] -->|"reads snapshots"| SESS
    VIEW -->|"PAINT"| COMP["Compositor"]
    COMP -->|"PRESENT"| DISP["Display"]
    COMP -->|"activates the focused target"| INPUT
    DESK["Desktop supervisor"] -->|"session control"| SESS
    DESK -->|"layout and focus point"| COMP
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
| [ADR 036](../../decisions.md#036--version-terminal-snapshots-and-redraw-changed-regions), [ADR 038](../../decisions.md#038--let-the-session-control-grid-resizing) | Versioned snapshots and selective redraw. Only the session commits a grid size change. |
| [ADR 062](../../decisions.md#062--scope-terminal-output-to-the-command), [ADR 063](../../decisions.md#063--limit-process-control-to-authorized-commands), [ADR 064](../../decisions.md#064--control-foreground-work-from-preparation-through-completion) | Scope output to each command. `ps`, `stop` and Ctrl+C reach only authorized commands, including during preparation. |
| [ADR 069](../../decisions.md#069--keep-the-working-directory-by-grant), [ADR 073](../../decisions.md#073--page-directory-listings-with-optional-literal-filters) | The working directory is a live grant. Path completion uses paged, filtered listings. |

## Missing and open

- **Display.** Scrollback, live resizing and incremental snapshots. Each terminal is a fixed 44 × 8 grid.
- **Editing.** General editing regions and rich text updates.
- **Jobs.** Commands for background and suspended jobs.
- **Compatibility.** A VT adapter for programs that expect escape sequences.

## Related topics

[24 · Application platform](../e-programs/24-application-platform.md) · [27 · Graphics stack](27-graphics-stack.md) · [28 · Input](28-input.md) · [32 · Service management](../g-lifecycle/32-service-management.md)

## Where to look

- **Source.** [`user/shell/`](../../../../user/shell/), [`user/compositor/terminal_session.odin`](../../../../user/compositor/terminal_session.odin), [`shared/terminal/`](../../../../shared/terminal/), [`user/console/main.odin`](../../../../user/console/main.odin).
- **Tests.** [`tools/test_grid.py`](../../../../tools/test_grid.py), [`tools/test_terminal_session.py`](../../../../tools/test_terminal_session.py).
- **Manual.** [Terminal and input](../../../manual/12-terminal-and-input.md), [Shell and commands](../../../manual/13-shell-and-commands.md).
