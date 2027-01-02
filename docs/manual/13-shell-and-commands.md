# 13 · Shell and commands

The shell is an ordinary user program. It edits the command line and splits it into words. Commands such as `cd` change the shell’s own state. Others, including `echo` and the editor, run in separate processes. Each shell waits for its own foreground command, so a busy command in one terminal can leave the other prompt available.

Source: [`user/shell/main.odin`](../../user/shell/main.odin), [`namespace.odin`](../../user/shell/namespace.odin), [`user/files/main.odin`](../../user/files/main.odin), [`user/echo/main.odin`](../../user/echo/main.odin). Decisions: [008](../design/decisions.md#008--separate-the-executable-name-from-arguments), [019](../design/decisions.md#019--define-native-tools-by-their-actions), [021](../design/decisions.md#021--resolve-names-from-granted-collections).

## 13.1 What the shell holds

| Grant | Use |
|---|---|
| `os.input` | Read bytes on the serial boot |
| `os.output` | Print and delegate a [temporary branch](../design/decisions.md#062--scope-terminal-output-to-the-command) to each command |
| `os.launcher` | Launch programs |
| `os.commands` | Register an operation and obtain a single-use launch ticket for this terminal |
| `os.power` | Main graphical shell only. Request storage barriers and a guest power change through init. |
| `os.disk_choice`, `os.disk_grant` | Main graphical shell with persistent storage. Ask init which volumes have no disk, and for the narrow right to look at a drive or admit a confirmed one. |
| `os.inspect`, `os.stop` | Separate desktop shell grants to list and stop managed commands |
| `os.collections` | Resolve `@home`, `@documents` and the other standard collections (when storage exists) |
| `os.shell.start` | On the grid, register the shell with the terminal and request a [foreground controller](12-terminal-and-input.md#changing-the-reader). The shell acquires a fresh reader and line editor from that controller and requests a clear grant on demand. |

It starts in `@home`, prints `Zosimos v0.1` and shows the prompt `zosimos> `. Launched under the selector `workspace`, the same binary becomes a [workspace shell](#139-workspace-shells).

## 13.2 Typing a command

- A line holds at most **256** printable ASCII bytes. Enter (CR, LF or CR LF) submits it.
- **Serial terminal.** The shell echoes each character itself. Backspace and Delete erase the last character (`\b \b`). Other control keys are not supported.
- **Graphical terminal.** Left, Right, Home and End move the caret. Typing inserts at the caret, Backspace erases before it and Delete erases under it. After each key the shell sends the whole line and caret to the session with LINE_EDIT, so the session displays exactly what the shell holds. Lines can wrap across rows.
- **Graphical history.** Up recalls an older command. Down moves forward. Past the newest command, Down restores your unfinished text and caret. Editing a recalled line leaves the stored original intact. Press Enter to run the displayed line. Browsing away from a recalled line discards edits to that copy.
- **Scope.** Each graphical shell keeps the last 32 nonblank submissions, including quotes, in memory. Repeating the same command consecutively stores it once. A workspace and a second terminal each start with empty history. Replacing a view preserves it. Restarting the shell clears it.
- **Errors.** After Enter, an oversized line reports the 256-character limit. Unsupported input prompts you to use printable ASCII. The rest of the line is ignored and nothing runs. On the graphical terminal the session also rejects a line that would no longer fit on screen.

### Clearing the screen

Type `clear` and press Enter on the normal graphical terminal. The prompt returns to the top of that window. Your directory, command history, queued input and the other terminal stay intact. Press Up twice to recall the command before `clear`. A workspace shares the same screen as its parent and keeps its own history. The serial and diagnostic shells explain that clearing requires a graphical grid shell.

### Tab completion

In the graphical shell, press **Tab** to complete the word at the caret. Press **Enter** to run it. Try `ec` and Tab to get `echo `, or `help wr` and Tab to get `help write `. The shell offers commands available in this context, including `exit` inside a workspace.

- A unique directory gets a trailing `/` so you can continue into it. A finished command or filename gets a separating space when there is room. Completion keeps arguments on either side.
- If `alpha` and `alpine` both exist, Tab after `read a` extends it to `read alp`. Press Tab again to see up to four matching names above your draft. Type more characters to narrow the matches. An ellipsis indicates more names or a shortened preview.
- Use relative paths, `@collection/` names and local aliases. Only directories available to this shell can supply suggestions. Use `./@name` for a literal filename beginning with `@`. A workspace cannot complete paths outside its grants.
- Spaces and quotes stay part of a single argument. For example, completing `read my` can produce `read my\ file`. You can also start with `read "my` to get `read "my file"`. Literal text in `echo` and the contents argument of `write` stay untouched.

Only printable ASCII names can be inserted on the current grid. An unavailable directory, a changing listing, a missing match or a result longer than 256 bytes leaves the draft and caret unchanged. The serial console keeps its existing input rules.

## 13.3 Words and quoting

| Syntax | Meaning |
|---|---|
| Spaces | Separate words. Repeated spaces count as one separator. |
| `'text'` | Literal text, including spaces, backslashes and double quotes |
| `"text"` | Text with spaces. A backslash still quotes the next byte. |
| `\x` | Outside single quotes: the byte `x` literally |
| `""` or `''` | An empty word, preserved as an argument |

An unfinished quote prompts you to close it with the matching character. Double a trailing backslash to enter it literally. On the grid, press Up to recall and correct the original line. At most 128 words fit (enough for one-byte words separated by spaces). The shell handles quoting and word splitting. Init and programs receive the exact words as a counted vector.

```text
zosimos> echo "a   b" "" c
a   b  c
zosimos> echo a\ b "x\"y"
a b x"y
```

## 13.4 Running a command

1. An empty line does nothing.
2. `help` lists available commands. Try `help write` for syntax or `help keys` for editing controls. The grid also offers `clear`. Desktop shells have `ps`, `stop ID`, `shutdown` and `reboot`. Storage commands appear when storage is available.
3. `exit` ends a workspace shell. In the supervised shell it is an ordinary command name.
4. Storage commands ([13.6](#136-command-reference)) run inside the shell and launch `files` when they need to touch a document.
5. Anything else is launched by selector with **only** the shell's output delegated as `os.output`, and the shell waits for the result. On the persistent grid, a main shell tries a personal command after a boot index miss. Tab includes active personal commands there.

| Result | Message |
|---|---|
| Empty or oversized selector | `Use a command name of 1 to 255 bytes.` |
| Unknown selector | `Unknown command. Type help for a list.` |
| A window application | `Open this app from the desktop.` Press **F5** and enter its name. |
| Launch capacity exhausted | `Cannot start. Wait for a program to exit.` |
| Other launch error | [Advice for the reported failure](../../user/shell/errors.odin), including denied access or a missing bundled tool |
| Exit code 0 | (nothing) |
| Nonzero exit code | `command exited with code N` (signed) |
| Fault | `Command faulted. Check for changes.` |
| Authorized stop | `Command stopped. Check for changes.` |
| WAIT failed | `Status unknown. Check before retrying.` |

The [runtime](../code/abi.md#choosing-output) revokes the command’s output copies before the shell prints another prompt. Even a surviving helper gets `CLOSED` on a late write. Independent destinations remain under their own grants.

A private boot role such as `init`, `shell`, `scene` or `keyboard` gets the same response as an unknown command. For a missing file, use `pwd`, `ls` or `collections` to check names in your current workspace. A failed launch can occur after opening or creating a file. Check the destination before repeating a write. If a graphical editor or workspace fails and input stops, press **Ctrl+]** to resume.

## 13.5 Paths and bindings

Names are always resolved relative to grants the shell holds ([ADR 021](../design/decisions.md#021--resolve-names-from-granted-collections)). There is no global root. Type `ls @` to see all the starting points in this shell, then `ls @home` or another listed name to explore it.

- **`@name`** selects a starting point: one of the six standard collections (`@home`, `@documents`, `@projects`, `@downloads`, `@archive`, `@temporary`), a local alias created with `bind`, or in a workspace shell one of its granted directories.
- **Relative paths** start from the current directory. `/` separates components. `.` is the current directory and `..` its parent.
- **No escape.** `..` cannot go above the binding at the start of the path. A path starting with `/` is rejected. To name a local file that begins with `@`, write `./@name`.
- Each component must be a valid storage name: 1–255 bytes of exact UTF-8, case-sensitive, without NUL or `/`, and not `.` or `..`. The command line holds 256 bytes. `pwd` can display a path of up to 1,024 bytes. A longer path still permits relative navigation.
- [Relative paths follow the open directory](../design/decisions.md#069--keep-the-working-directory-by-grant) through renames. An explicit `@name` path always starts at its named binding. Completion and workspace creation follow these rules too. If a directory is deleted or the grant is lost, inspect the available `collections` and use `cd @name` to choose again.
- A command that operates on a named entry requires a child name. Use an explicit path such as `info @home/work` to inspect that entry. A bare `.`, `..` or binding can select a directory for navigation or listing.

The standard collections come from init on demand. Aliases (`bind @repo @projects/Zosimos`) hold an open directory grant until the shell exits. A shell can hold six aliases. An alias cannot shadow a standard or workspace name.

## 13.6 Command reference

A storage command with the wrong number of arguments prints the same usage as `help command` before opening a path. With valid syntax, the shell opens exactly the object a command needs and delegates that grant to a fresh `files` process. `files` receives no collection resolver. Save As requires a separate choice by the user for each new document.

| Command | What the shell does | What `files` receives |
|---|---|---|
| `ps` | List managed commands in both terminals from a desktop shell | Nothing |
| `shutdown`, `reboot` | [Flush storage and power off or restart](../design/decisions.md#078--require-a-live-storage-barrier-before-guest-power-changes). Finish active jobs, resolve retained drafts in both terminals and close an open window application first. If a disk never started and `@temporary` holds anything, [answer one question](../guides/getting-started.md#shut-down-without-a-disk). [Permanent loss of temporary storage](../design/decisions.md#080--allow-guest-power-after-confirmed-temporary-provider-retirement) alone does not prevent either command. | Nothing |
| `stop ID` | Stop that exact command from a desktop shell | Nothing |
| `ls @` | Lists collection names and local aliases side by side. A workspace lists only its own names. | — |
| `collections` | Lists aliases and starting points. Unavailable ones show `offline`. | — |
| `storage` | Same, plus `persistent` or `volatile`, transport, volume ID, free and total 4 KiB blocks, and `read-only` for a read-only grant or a damaged volume. Says when startup left out a disk, and whether a chosen one is only for this boot. | — |
| `storage use` | From a main graphical shell, shows each disk that startup did not recognize, or why it cannot be used. After a fresh `yes` and Enter it uses one [for this boot](14-storage.md#choosing-an-unrecognized-disk). In a VM the launcher must agree first. | Nothing |
| `storage keep` | For a disk chosen with `storage use`. After another fresh `yes` it [opens by itself](14-storage.md#keeping-a-chosen-disk) at later starts, once Zosimos has shut down or restarted. Asked again, it shows that this is pending. `storage keep --cancel` drops it. | Nothing |
| `bind @NAME PATH` | Opens `PATH` and keeps it as alias `@NAME` | — |
| `pwd` | Reads the current names up to the selected binding and prints the path | — |
| `cd PATH` | Opens `PATH` and makes it current | — |
| `ls [PATH]` | Opens a listing cursor on the directory | `object` = cursor. Prints names, directories with `/`. |
| `mkdir NAME` | Requests a grant for this name only | `creation`. Creates the directory after startup. |
| `info NAME` | Opens metadata | `object`. Prints volume, object ID, revision and byte size. |
| [`install PATH [--replace]`](../guides/local-applications.md#install-and-check-a-build) | Verify and register a personal app. Review a replacement and type `yes` then Enter to accept it. Esc cancels. | [Run the command by name](../guides/local-applications.md#run-an-installed-command) in either main terminal. |
| `apps` | List active personal builds, revision and SHA-256. | Persistent main shell. |
| [`apps --restore COMMAND`](../guides/local-applications.md#restore-a-previous-build) | Review the previous build for a current command. Tab completes installed names. | With fresh approval, switch future launches. Keep the outgoing build and all documents. |
| `apps --restore-id ID` | Restore by the number shown for a hidden name. | Same checks and approval, local to this home volume. |
| [`apps --remove COMMAND`](../guides/local-applications.md#uninstall-a-personal-app) | Remove the personal installation. Use Tab to complete the command. | Keeps documents, source packages and running builds. |
| `apps --remove-id ID` | Remove by the number shown for a hidden command name. | Local to this home volume. |
| `apps --prune` | Reclaim unused private seals. | Keeps active, previous and live builds. |
| `stage PATH` | [Validate and privately seal a package](../guides/local-applications.md#stage-a-private-copy). | Main shell with persistent storage. No registration or execution. |
| `open PATH with APP` | Opens one read-only document. Try `open note with files` or [`open greet.pkg with appcheck`](../guides/local-applications.md#check-a-package-in-the-guest). | A [declared reader](../design/decisions.md#067--bind-declared-actions-to-caller-selected-resources) receives the document and output. |
| `read NAME` | Opens the document read-only | `object`. Prints the contents. |
| `write NAME "TEXT"` | Opens a writable document or prepares creation of a missing name | `object` or `creation`. Publishes the name with its first contents, or replaces an existing revision. |
| `edit NAME` | Opens a writable document or prepares creation of a missing name | `object` or `creation`, plus `save-as`, `keyboard` and, on the grid, `line` and `draft`. The draft grant lasts through picker rotation. See [13.8](#138-the-editor). |
| `edit` | Recover a retained grid draft in its original context | Same interactive and picker grants, without a document or creation grant. |
| `edit discard draft` | Release a retained draft without reopening | The shell uses its own foreground controller. |
| `copy SRC DEST` | Opens the source document or directory and the destination directory. A `DEST` ending in `/` keeps the source name. Refuses to copy a directory into itself. | `object` and either `new-file` for a single document or `destination` for a tree up to six levels deep. Never overwrites. |
| `move OLD NEW` | On one volume, select one source and one vacant destination. Preserve identity and open sessions. Directory renames must stay within their parent. | `object` = move source, `move-to` = destination name grant. The [provider publishes both changes atomically](../design/decisions.md#070--move-documents-atomically-within-a-volume). |
| `move OLD DIR/NEW` | Across volumes, opens the document and prepares one destination name | `object`, `new-file`. Copies and verifies the document, then keeps the source and prints `copy verified, source retained until explicit remove`. Use `copy` for directories. |
| `remove NAME` | Opens a manager and the entry's metadata | `object`, `entry`. Removes a document or an empty directory. |
| `workspace PATH` or `workspace PROJECT SOURCE OUTPUT TEMP` | Opens the directories and launches a workspace shell | See [13.9](#139-workspace-shells) |

[Each grid terminal](../design/decisions.md#066--protect-one-foreground-command-per-terminal) can launch a small foreground command even when ordinary task slots are full. A new workspace or larger program can still be refused. If launch fails, `write`, `edit` and `mkdir` leave the new name absent. Stopping a command after the provider accepts Commit may still publish the complete file. Check the contents before retrying.

Save results print `saved revision N (durable)` on a disk volume or `saved revision N (volatile)` on a RAM provider. Each save replaces the whole document. The previous revision stays intact until the new one is published.

## 13.7 Error messages

| Message | Cause |
|---|---|
| `invalid name or request` | Bad path, bad name or malformed request |
| `access denied` | The grant does not permit the operation, or a path escaped its binding |
| `provider unavailable` | Run `storage` to check the volume. Reopen the path when it is available. A [failed mount](14-storage.md#149-failure-behaviour) can leave it offline for the session. |
| `not found` | No such entry |
| `already exists` | Name taken |
| `directory not empty` | `remove` on a nonempty directory |
| `wrong object type` | A document where a directory was expected, or the reverse |
| `capacity exhausted` | No free slot, session, entry or contiguous space |
| `revision conflict` | Someone saved first |
| `damaged volume` | The provider could not verify the data. A read failure during mount can also trigger this warning. The volume is read-only. |
| `save uncertain, reopen before retry` | The system could not confirm the outcome of the commit. The new revision may already be present. |
| `busy` | A session is already in use |
| `storage I/O error` | Device failure or another unexpected error |

After an uncertain `write`, use `read NAME` and `info NAME` to check the contents and revision before deciding whether to write again. A second `write` can replace a newer edit. If the provider is unavailable, check `storage` and wait for access to return. Seeing the new text alone cannot confirm that the [final flush](14-storage.md#146-saving-durability-and-recovery) succeeded.

## 13.8 The editor

**Save keeps your place.** Press Ctrl+S to save and continue writing. Use Ctrl+Q when you want to return to the shell.

`edit NAME` opens the selected document at the start of line 1. A new name stays private until you save. Discarding the draft leaves it absent. On the grid, five numbered lines follow the caret. The marker before the line number identifies the active line. A `<` before the text or `>` at the right edge means that some text is out of view.

| Key | Action |
|---|---|
| Arrows | Move one character or line. Vertical movement remembers the preferred column across short lines. |
| Home, End | Go to the beginning or end of the line. |
| Enter | Split at the caret. |
| Backspace, Delete | Remove the preceding or following character. At a line boundary, join the lines. |
| Ctrl+S | Save the current text and keep the editor open. Creates a new file even when empty. Unchanged existing files need no write. |
| Ctrl+Shift+S or Ctrl+K | Save As. Choose a new name for the current text. On serial use Ctrl+K. |
| Ctrl+R | Reload an existing document. A new draft has no saved revision. |
| Ctrl+Q | Quit a clean document. With unsaved changes choose Ctrl+S to save and quit, Ctrl+Q again to discard, or Esc to cancel. |

The action bar uses `^` for Ctrl. To save a copy, press Ctrl+K and then Enter to accept a suggestion such as `note-copy.txt`. Type to replace the suggestion or move the caret to edit it. Enter a path literally, including spaces, without shell quotes. You can use a writable `@collection` even if the original folder has gone away. Esc returns to the intact draft. **Ctrl+C stops the entire editor.**

You can continue editing during a save. The save contains only the text at the time of the request. For example, `Saved r2 durable. Unsaved edits.` means revision 2 reached disk and later edits still need saving. A volatile save lives in memory. After a successful Save As, Ctrl+S saves further edits to the new copy. A failed save keeps the latest draft.

**[Save and quit](../design/decisions.md#183--keep-the-terminal-editor-open-on-save)** applies to one save. Esc during the write cancels the exit. The save can still finish. Editing, even if the edit is undone or refused, also keeps the editor open. A conflict or a missing reply cancels the exit. Wait for the result before saving again, reloading or quitting. Ctrl+C cannot undo a commit that storage already accepted. If a rescue copy fails while the original save remains uncertain, check the original even if the text matches an earlier save.

**Recovering a stopped edit.** After a stop or crash, use `edit` without a filename at the original prompt. Press Ctrl+] first if the title says input was lost. The [terminal](../design/decisions.md#079--keep-a-private-recovery-copy-in-each-terminal) restores the text and caret. If you saved `mine` and then typed `x`, the original file can contain `mine` while the recovered draft contains `minex`. A prior save marked unknown still needs checking. If the message includes `Older unknown`, the durable or absent result applies only to the most recent save. Check the earlier destination separately. Ctrl+S opens Save As. Choose an unused name.

To release the draft without opening it, run `edit discard draft`. A nested workspace must resolve its own draft before exiting. If that workspace dies, the main shell can discard the orphan but cannot open it. Closing the window preserves its terminal. Resolve any pending draft before reboot or shutdown. The copy does not survive a reset.

Press Ctrl+R or Ctrl+Q twice in succession to replace or discard a changed draft. Any other key received by the editor cancels the confirmation. Text such as `.save` has no special meaning. On the serial diagnostic path use Ctrl+P and Ctrl+N for vertical movement, Ctrl+B and Ctrl+F for left and right, Ctrl+A and Ctrl+E for Home and End and Ctrl+D for Delete. On serial, wait for the new prompt before typing a destination, resuming after Save As or entering a shell command after Quit. Serial discards pending input at these handoffs for up to 100 ms of guest time. It cannot distinguish a delayed or continuous transmission from fresh input after that boundary.

The editor limits are 256 printable ASCII characters per line and 4 KiB in total including line endings. Existing LF and CRLF endings are preserved. Enter copies the current ending or, on the last line, the previous one. The default is CRLF. Saving adds no implicit newline. A refused insertion, split or join keeps the text and caret in place.

If another creator takes your new name, the editor keeps your draft. It cannot read or overwrite their file. A conflict on an existing file means another writer changed the document. Your draft stays open. Inspect the other version from the second terminal before reloading. A full disk also leaves your draft open so you can free space and retry Ctrl+S. After a lost reply the editor [checks the original operation](../design/decisions.md#077--reconcile-interrupted-editor-saves) while you keep typing. At `^S Check`, Ctrl+S checks the earlier save again without writing and keeps the editor open. After a confirmed absence, use a separate save action to retry. You can still save a copy elsewhere. Inspect the uncertain destination separately. A failed reload retains the draft. Use a fresh open after a provider failure.

## 13.9 Workspace shells

`workspace PATH` launches a nested shell confined to one directory, seen as `@project`. The four-argument form grants four directories:

| Name in the child | Source | Rights |
|---|---|---|
| `@project` | First path | As opened |
| `@source` | Second path | Read-only (re-opened as a view) |
| `@output` | Third path | As opened |
| `@temporary` | Fourth path | As opened |

The workspace receives `launch` and output. On the grid it also receives a `commands` launcher and its own `foreground` controller and requests a separate interactive pair. When the parent resumes, the terminal revokes the entire workspace branch and issues a fresh pair to the parent. Each shell keeps its own history and working directory across [nested launches](12-terminal-and-input.md#changing-the-reader). On serial the workspace receives `keyboard` directly. Without `os.collections`, `ls @documents` reports `not found`. The workspace sees only `@project`, its other granted names and aliases it binds inside them. Two workspace shells can both use `@project/README.md` and mean different documents. `exit` returns to the parent, which keeps its own current directory and aliases. Choose disjoint directories if `@source` must stay read-only through every route.

## 13.10 The `echo` program

`echo` writes its arguments separated by single spaces, then CR LF, to `os.output`, and exits 0. Any write failure exits 1. It is deliberately a separate executable, so even the simplest command exercises lookup, launch, output delegation and collection.

## 13.11 Stopping a command

Press **Ctrl+C** in the focused grid terminal to interrupt file lookup, path completion, editor startup or a running program, including a command inside a workspace. The graphical editor keeps a [recovery copy](#138-the-editor) of acknowledged changes. Use Ctrl+Q for a normal return. Wait for the prompt before typing again. The shell clears pending keystrokes on a stop.

From a second desktop shell run `ps`. Each row shows the ID, state and name. A `preparing` row can be stopped before launch. The same ID follows the running or blocked task. For example, to stop ID 6 enter `stop 6`. A blocked program may simply be waiting for input. File operations and the editor run as `files`. If the command already finished, run `ps` again. IDs are unique within a boot.

[Process control](../design/decisions.md#063--limit-process-control-to-authorized-commands) covers managed commands in the two terminals. Workspace shells lack the desktop list and stop grants. Services, shells and independently launched helpers stay outside this list. Check for changes after a stop because the filesystem may have already committed an operation. Background jobs, pipelines and redirection remain outside the MVP.
