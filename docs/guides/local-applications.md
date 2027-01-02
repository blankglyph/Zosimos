# Build and install a local application

The example command is [greet](../../examples/greet/main.odin), an Odin command that writes `Hello from a local application!` and exits. It requests only `os.output`. **Import makes the package visible as a file.** Use `install` to register a verified personal copy and `apps` to check the result across cold boots. Run `greet` directly in either main terminal on the persistent grid. Use [the app manager](#uninstall-a-personal-app) to remove it.

The [graphical launcher](getting-started.md#install-and-stop-an-application) puts the package in Downloads when it creates the workspace. After installation, `greet --wait` deliberately waits after printing a message. Press **Ctrl+C** to stop it.

## Notices for a package

A local package contains the executable and application metadata. Distribute notices alongside it. For `greet`, include the [MIT](../../LICENSES/MIT.txt) or [Apache-2.0](../../LICENSES/Apache-2.0.txt) terms for the example and linked code. [Field](../../examples/field/NOTICE.txt) and [Notepad](../../examples/notepad/NOTICE.txt) also need the [font notice](../../user/console/font-license.txt). Include that notice when using the masks from the optional controls library in your own program. Check the [file map and third-party notices](../../LICENSING.md) for your dependencies.

## Build and verify the example package

Use the [Linux build tools](../../README.md#try-the-prototype) with Python 3.11 or later for TOML. Run these commands from the repository root.

```sh
make local-app
build/appcheck build/greet.pkg
make test-local-app
```

The first command builds `build/greet.pkg` independently of the boot image. The second checks the packaged bytes without executing them. The [Q35 tests](../../tools/test_application.py) use disposable volumes. They cover transfer, validation, staging, installation, recovery, execution from persistent storage and uninstall. Your graphical workspace stays untouched.

## Using the Odin heap

To use ordinary Odin allocation in an output-only command, keep the same manifest and entry convention. Select the [application context](../../shared/native/heap.odin) before the first ordinary call. This example builds a complete result before writing it.

```odin
package sample

import rt "os:native"

@(export)
user_main :: proc "c" () -> ! {
	context = rt.app_context()
	rt.exit(run())
}

run :: proc() -> int {
	message: [dynamic]byte
	defer delete(message)
	text := "Ready.\r\n"
	n, err := append(&message, ..transmute([]byte)text)
	if err != nil || n != len(text) { return 1 }
	written, status := rt.write(string(message[:]))
	if status != 0 || written != n { return 2 }
	return 0
}
```

The build still defaults to a nil allocator. Keep `context = runtime.default_context()` with an import of `base:runtime` to manage your own storage. The supplied heap takes its first private reservation on demand. Temporary allocation stays separate. The current implementation assumes a single task with exclusive access to its own heap.

- **Ownership.** A dynamic array retains its allocator, potentially even after a failed first request. Changing the context affects later defaults. For a slice, save the owner and release with `delete(slice, owner)`. Passing a slice to a nil allocator can silently leave it allocated. The supplied heap rejects detectable mismatches. An address reused for a new block cannot identify an old pointer.
- **Stable storage.** Pass `owner := rt.app_allocator(true)` to `make([]byte, 4096, owner)` for an address that cannot move on resize. Growth may fail. Request a private region directly if you need specific address room. For movable storage, reacquire pointers after growth. Neither option promises real-time performance.
- **Return.** Reducing length alone can keep capacity. Check both results from `shrink(&array)` after shortening. Whole unused pages of a large block return immediately. Small blocks can share pages. `rt.trim_heap()` returns the number of idle small-block pages released. Final free releases the empty reservation.
- **Refusal.** Check the operation's result first. Append can accept a prefix. Use `map_insert` for a checked insertion. A fixed buffer can fill without an allocator call. Keep the original document and undo state until the new result is complete. A failed resize preserves the original block. A later retry can succeed.

For diagnostics, compare `rt.allocation_failure().sequence` before and after the operation. A changed sequence identifies a new failure in the supplied heap. The last report survives cleanup and successful retries. With `import "os:heap"`, use `heap.advice(rt.allocation_failure().cause)` for an allocation-free explanation. This provisional helper cannot report errors from a different allocator or establish that output is complete. Heap statistics count payload and metadata pages separately from kernel mapping and record charges.

See [the installed index example](../../tools/memory_index/allocator.odin) and run `make test-memory-heap` on a development host to exercise growth and return beside a live edit.

## Bring a package to the graphical terminal

The [kit and `make run-mvp`](getting-started.md) already include `@downloads/greet.pkg`. Skip to [checking it in the guest](#check-a-package-in-the-guest) to use that copy. To import another build, shut down first. The current importer requires a [recognized workspace](storage.md#workspace-files-and-recovery). For a source build, substitute `.zosimos-mvp-paired` for `.zosimos-grid` below and use a fresh destination such as `@downloads/greet2.pkg`. Keep the published kit with its matching tools. Restart with the same launcher and use the new name throughout.

The following example uses the separate Bochs grid. For a new workspace, run `make run-display` once, wait for the prompt and type `shutdown`. With the VM stopped, import into a new name on that volume.

```sh
python3 tools/storage.py --folder .zosimos-grid import build/greet.pkg @downloads/greet.pkg
make run-display
```

In the guest, run `ls @downloads` and `info @downloads/greet.pkg`. You can copy the file or move it. The command stays unavailable until installation. The importer holds the workspace lock and refuses an occupied name. For a second build use a new destination such as `@downloads/greet2.pkg`.

## Open Field beside two terminals

[Field](../../examples/field/) is a small, independently installed graphical example for the **paired source build**. Use a disposable workspace. Keep a compatible OS and a backup. Older software may block changes to applications or the whole disk after a window package is registered.

Create the paired workspace once with `make run-mvp`. Type `shutdown` in the guest and wait for the launcher to exit. From the source directory, run

```sh
make local-app APP=examples/field
python3 tools/storage.py --folder .zosimos-mvp-paired import build/field.pkg @downloads/field.pkg
make run-mvp
```

1. In a main terminal, run `install @downloads/field.pkg`. Check both halves of the host fingerprint, the request for window v1 and the ability to edit a selected file. Approve with `yes` and **Enter**. You can still withhold access to any particular file.
2. Create a small file with `write @projects/tide hello`. Leave an unfinished command in each terminal. Press **F5**, wait for **Open app**, type `field` and press **Enter**. Check the displayed name. **Enter** opens the window and **Esc** cancels. Running `field` as a shell command tells you to use the desktop.
3. Choose the application on the task strip or press **F5**, then **Enter**. Wait for focus before typing. The [window controls](desktop.md#find-a-window) work on all three windows. A first click on inactive content selects it. Click again to place the caret.
4. Before editing, press **F4**. Choose **R** for read or **E** for edit. Enter `tide` and review the name and mode. **Esc** cancels. **Enter** authorizes Field to check that file. Field handles up to 256 bytes of plain ASCII text with line breaks. **Ctrl+S** saves to the selected editable revision. Wait for **Saved (durable)**.
5. If you have unsaved changes, Field refuses to switch, even if you pick the same name. Press **Ctrl+S** to save to the original editable file, then choose again. **Esc** dismisses the message. Field also keeps the original if the new text is too large or unsupported. If someone renames the proposed file before Field accepts it, **File changed. Choose again** leaves the original selected. Check the name before trying again. A successful switch ends access to the first file. Save before switching on older kits or with older packages that lack this check.
6. **F3** revokes access immediately. Save first. A changed destination or missing write access can leave a draft without a writable file. Copy out any text you need before discarding it. Check the destination after an unconfirmed save.
7. Close with **Ctrl+W**. If the text changed or closing interrupted queued typing, choose **Esc** to stay or **Y** to discard it. If the application stops responding, **F5**, **X**, then **Y** stops that instance and loses unsaved changes. Close the application before shutdown. Reopen with **F5** to start a fresh instance.

While saving, keep Field selected if you want it to receive further typing. Changing focus cancels unread keys, including any still waiting in Field after a save. A pending click can also be cancelled. If the title says **Input lost. Waiting for app**, stop typing. Wait for **Input lost. F5 then Enter**, release held keys, press **F5** then **Enter**, and wait for focus. Check the text before retyping. Applied edits survive. The save covers only the text submitted with **Ctrl+S**.

If the desktop reports a memory or connection limit, the two terminal slots remain available. A fixed desktop cannot open Field. An update changes the next launch. To try a second build use `make local-app APP=examples/field APP_DEFINES=-define:FIELD_EDITION=2 PACKAGE=build/field-two.pkg`, import it under a new name and follow the [update steps](#install-and-check-a-build). The open window still reads **One** until you close it. The replacement reads **Two**. Reinstall the exact first package with approval to return to **One**.

## Try Notepad

Use a disposable [paired workspace](#open-field-beside-two-terminals) with the current source build. With the guest shut down, run

```sh
make local-app APP=examples/notepad PACKAGE=build/notepad.pkg
python3 tools/storage.py --folder .zosimos-mvp-paired import build/notepad.pkg @downloads/notepad.pkg
make run-mvp
```

1. Run `install @downloads/notepad.pkg`. Check the fingerprint, window permission and selected-file editing request. Confirm with `yes` and **Enter**. Create a small sample with `write @projects/tide hello` in a fresh workspace.
2. Press **F5**, type `notepad`, press **Enter**, check the name and press **Enter** again. Press **F4**, choose **R** to read or **E** to edit, enter `tide` and confirm the file and mode. You can also focus Notepad and press **Ctrl+O**. Only a selected editable file can be saved in place.
3. Type text. Use **Left**, **Right**, **Home**, **End**, **Enter**, **Backspace** and **Delete**. Use **Shift** with the arrows to select, or click and drag. **Esc** during a drag restores the previous selection. The wheel scrolls without moving the caret. A star marks changes. Click **Save**, use **File** then **Save**, or press **Ctrl+S**. **Tab** moves between text, File and Save. **Enter** activates a focused control. You can also press **Space**. Saving with Space leaves focus on Save or the File menu. Clicking back into the text while holding Space keeps its repeats out of your draft. Release Space and wait for text focus before typing another space. After changing documents or returning from a dialog or menu by pointer, wait for text focus and press a key afresh. A repeat or an ambiguous batch during that transition can be ignored. **Esc** returns to the text. Unsupported Control shortcuts leave the text unchanged.
4. Check the status at the bottom. You can keep typing during a save. Save later edits separately. If a save is unconfirmed, check the file before taking further action. **Ctrl+W** closes the window. When asked about changes, **Stay** has focus. Press **Esc** to keep editing. After any pending save finishes, choose **Discard** or press **Y** to give up remaining edits.

Use **Ctrl+N** for a blank document. **Ctrl+S** asks for a name the first time you save it. Use **Ctrl+Shift+S** or **Ctrl+K** for Save As. An existing name is refused. The copy becomes the current file after a confirmed save and switch. To use the menu, press **Tab** until File has focus, press **Enter**, then choose Save, Save As, Open or New with **Up**, **Down** and **Enter**.

If you choose a different file while editing, review both names. Use **Left** and **Right** to inspect long names. **Cancel** has focus. **Esc** keeps the draft. **Tab** moves among the actions. **Save** writes your draft to its own file before opening the other file. **Ctrl+K** saves it under a fresh name instead. **Discard** applies only if the new file opens. If the file changed, choose it again. Selecting the same file preserves your edits, including when you switch to read-only access.

You can keep typing during publication. Editing cancels the pending switch, even if you undo the edit. **Esc** during that save cancels the switch and lets the save finish. When closing, choose **Save** to save and close. If you requested Close during an earlier save, check the result and answer again. If a save remains unconfirmed, check the file. Use **Ctrl+K** to rescue your draft separately.

In the trusted strip, type a name directly under `@projects` or enter part of a name and press **Tab** to browse. Use **Up** and **Down** or click the arrows' labels. **F** copies the exact row into the field for editing. **Tab** from a row returns to the filter. Press **Enter** to review. Inspect every page with the arrows. **Enter** advances a page and approves only on the final page. The field follows the caret. Correct any overflow before submission. A filename can occupy 255 UTF-8 bytes. Unsupported bytes, spaces and the backslash appear as `\xHH` in hexadecimal. Never type the escape spelling as a substitute for a listed name. If a file changes, start again. **Esc** cancels.

With focus in the text, press **Ctrl+A** to select all, **Ctrl+C** to copy, **Ctrl+X** to cut and **Ctrl+V** to paste. The clipboard lasts only within this running Notepad. It survives a file switch. You can select and copy from a read-only file.

**Ctrl+Z** undoes one change and restores its selection. **Ctrl+Y** or **Ctrl+Shift+Z** redoes it. Saving keeps the history. A new change after undo replaces the redo branch. Opening another file clears the history. Notepad keeps the last 64 changes, counting each typed character as one and a whole paste as one.

If Notepad says **No undo memory**, the edit did not happen. Keep the selection, free memory by closing another program and repeat the edit. Undo and redo still work. **Saved earlier** means an earlier save finished while the edit was refused. Check the text before saving again. If the note is full, shorten it or select enough text to replace. A refused edit stops a pending switch. **Saved earlier. Full at 256 bytes** means only the earlier text was saved.

This [Notepad package](../../examples/notepad/) accepts up to 256 bytes of printable ASCII and line feeds. An unsupported or oversized file leaves the current draft intact. After **F3** withdraws access, use **Ctrl+K** for a new file. Use the matching desktop build. Earlier scenes may lack document selection support. The [desktop exercise](../manual/18-roadmap-and-limits.md#release-exercise) describes the full goal.

### Use the optional controls

Odin applications can import `ui "os:controls"`. [Notepad](../../examples/notepad/paint.odin) builds a fresh description for each update. The [direct Field client](../../examples/field/gestures.odin) uses the same window input without importing this library. Neither route changes the package grant.

- Use a stable, nonzero key per control and a separate action number. Build up to eight items with [ui.add](../../shared/controls/frame.odin). A duplicate or excess key invalidates the whole frame. Labels borrow their strings through paint. Keep the focus key across reorderings.
- Keep a distinct description or the data to rebuild it for the last **presented** image. [Check the input sample](../../examples/notepad/view.odin) against that image and the current document before matching the visible and live items with `ui.click`. Clear the press on cancellation. A matched click can explain a disabled command. Check availability again before acting.
- Keep bytes and caret in the application. Keep the selection anchor and scroll offset in bytes. Supply [ui.measure](../../shared/controls/text.odin) with one position per byte plus the final caret. Use the same layout for clicking and painting. Scratch positions can be discarded after each use. When layout fails, display a refusal, keep the draft and suppress actions until a valid image is presented.

## Check a package in the guest

From the graphical terminal, run

```text
open @downloads/greet.pkg with appcheck
```

The checker reads only the selected document. For the example, look for `Package valid. No installation made.`, `Command "greet"` and `Requests os.output only.` Compare the two lines under `Package SHA-256` in order with the 64 digits printed by `make local-app`. A mismatch means the bytes differ. Check which build you imported before going further. A match alone cannot establish who made the program or whether it is safe to run.

Use **Ctrl+C** to stop a check. If the package changes during the read, inspect the file and run the command again. A valid result applies only to the version just read. The checker never executes or installs it. Type `help open` for a reminder of the syntax.

## Stage a private copy

Use a main shell in the same persistent graphical workspace. If you are in a workspace, type `exit` to return to the main shell. Use a disposable workspace for experiments. Staging separately is optional. Each distinct build occupies space until it is [reclaimed](#install-and-check-a-build). Use the current guest and image tools with a volume that contains seals.

```text
stage @downloads/greet.pkg
```

The command checks the selected document again, copies that revision into private storage and verifies the stored bytes. Expect `Package sealed privately. No install.` and the same SHA-256 fingerprint as the host build. You can edit, move or remove the imported file without changing the sealed copy. It has no user path. Staging alone leaves `greet` unavailable.

- **Retrying** the same build checks the existing copy and prints `Already sealed. Verified again.` This works across cold boots and needs no second copy.
- **Ctrl+C** can stop the command. If publication had already started, the seal might have completed. After an interruption or uncertain result, retry the exact same package and compare the fingerprint.
- **If the source changed**, inspect it again before retrying. A full volume needs a free entry and enough contiguous space for the complete new package. Use `storage` to check the volume.

## Install and check a build

From a main shell on the persistent graphical guest, run

```text
install @downloads/greet.pkg
apps
```

Expect `Installed. Use apps to check the build.` followed by `Command "greet"`, `Revision 1` and the SHA-256 when you run `apps`. Compare the two digest lines with the host package. You can remove the imported file once installation succeeds.

The installer checks the selected file itself. You can skip both `appcheck` and `stage`. Reinstalling identical bytes verifies the stored copy and keeps the same revision. A first install needs space for the package and one record page, plus a free index slot for each new object. A replacement also needs a fresh record page while the old one remains live.

- **To update**, run `install PATH` in a main terminal. Compare the old and new commands, the installed revision and both full SHA-256 fingerprints. Check the new fingerprint against one you trust. Anyone can copy an application UUID. The two `greet` builds request only terminal output (`os.output`). A window package also lists its window and selected file access. Use Space to advance through long, escaped names.
- **To approve**, type `yes` and press Enter at the prompt. Enter alone or Esc cancels. Ctrl+C stops the command. The optional `--replace` spelling still requires confirmation. If another terminal changes the file or installation, check `apps` and the file before starting again.
- **After an interruption**, use `apps` before retrying. If the provider restarted, use `cd @home` or an explicit collection path to get a fresh directory grant. If the installer cannot confirm what happened, compare the listed build with the expected digest. An update keeps the previous build for rollback. Use [Restore](#restore-a-previous-build) to switch back.
- **To free space**, use `apps --prune`. This removes all unused private seals on the home volume, including standalone stages that no longer have a live grant. It keeps the active build, one previous build per installation and every build still loading or running. It never removes imported documents or uninstalls an app. Keep source files for any other builds you want to retain.

If `apps` shows **Needs newer Zosimos**, the command remains reserved. You can still save documents and run other supported apps. Return to the version that installed the build before running it, changing installations or pruning that volume. Keep the current and previous packages. The v0.1.0 reader can refuse persistent changes when it encounters an unfamiliar app.

If two apps claim the same build, Zosimos treats the volume as damaged. It refuses app operations and persistent changes. You can still read healthy documents. Anything you save in `@temporary` disappears at shutdown.

Use current guest and host tools together. [Record a workspace from v0.1.0](../manual/14-storage.md#recording-an-older-workspace), or [convert one from before it](storage.md#convert-a-workspace-from-before-v010), before importing or installing packages.

## Restore a previous build

If `apps` lists **Rollback**, one previous package is kept on the home volume. In a main terminal, use the **current** command. Tab completes it. If the name is hidden, use `apps --restore-id ID` with the number shown by `apps`.

```text
zosimos> apps --restore greet
```

1. Compare **Now** and **Next**. Check both names and the full SHA-256 fingerprints against trusted copies. A matching application ID alone cannot identify the publisher. Use Space to advance through long names and review access.
2. Check which of these builds were running when you started the review. Open instances keep their build. The compatibility check covers Zosimos and the requested interfaces. It cannot tell whether an older app understands a newer file. Keep a copy before editing that file.
3. Press Esc to cancel, or type `yes` and press Enter at **Restore?**. Use `apps` to check the new revision. Launch the command shown as **Next**. To switch back, repeat with the current name and approve again.

This works offline after deleting the imported packages and using `apps --prune`. The installation keeps its identity. Only the next launch changes. Documents and open drafts stay in place. Another update can displace the retained build.

If the command is taken, the package cannot be verified, or the installation changed during review, check `apps` and resolve the conflict before starting again. If no build remains, use `install` with a verified package. Even a restore needs free space for a new record. On an uncertain outcome, check the active fingerprint and revision after storage recovery before deciding what to do. Repeating a successful restore would switch back.

## Run an installed command

In either main terminal, type `gre` and press Tab to complete the name, or enter the command directly.

```text
zosimos> greet
Hello from a local application!
zosimos>
```

Restart the VM with the same persistent volume and run `greet` again. You need neither the source package nor another installation. Shell commands and bundled tools take priority. Restricted workspaces cannot use personal commands. The launched program receives its arguments and output only.

Use Ctrl+C to cancel loading or stop the running command. In the other terminal, `ps` shows the same ID through both phases. Use `stop ID` to stop it there. Updating the app changes future launches. A running process keeps the exact build it started with.

If the build changes during loading, check `apps` before retrying. If verification fails, compare the listed digest with the trusted source and check `storage` for volume problems. A failed attempt never falls back to a previous build.

## Uninstall a personal app

From either main shell, check the command and build with `apps`. To remove the example, enter

```text
zosimos> apps --remove greet
App removed. Documents kept.
```

Use the command name shown by `apps`. Tab completes installed names after `apps --remove `. If the listing hides a long or special name, use the displayed number with `apps --remove-id ID`. The number identifies that installation on this home volume. Reinstallation assigns a new number.

The personal command disappears from `apps`, Tab completion and new launches on this home volume, including after restart. The original package and all user documents stay in place, even a document named `greet`. **Keep `remove PATH` for deleting a document or empty directory.** It cannot uninstall an app.

**A backup made before removal can still contain the app.** Registrations live on the home volume. Restoring an older version can bring back both a command and the files it used. If a command reappears, check [which workspace is active](storage.md#workspace-files-and-recovery) and use `apps` to check the build before running or removing it again.

Running copies can finish. Use `ps` to check them. Uninstall frees any unused active and rollback builds immediately. After remaining copies exit, `apps --prune` can reclaim their builds. That command also removes unused standalone stages.

If removal is interrupted or the app changes, check `apps` before retrying. An update or a fresh installation may now own the command. If storage is unavailable, check `storage` and wait for the home volume to recover. To reinstall the example, run `install @downloads/greet.pkg` again.

## Build from a separate source directory

Copy [the example directory](../../examples/greet) to a working directory of your choice. Keep its [app.toml](../../examples/greet/app.toml) beside the Odin source. From the OS repository, choose the source and package paths explicitly.

```sh
make local-app APP=/path/to/mytool PACKAGE=build/mytool.pkg
```

For a new product, generate its own UUID once, for example with `python3 -c 'import uuid; print(uuid.uuid4())'`. Keep that ID for subsequent builds. Choose a `command` distinct from shell commands, boot roles and bundled tools. A short printable name is easiest to verify on screen. The checker hides names that could inject terminal output or be mistaken for a truncated name. Use the matching native ABI and request only the output capability supported by this first example. The [package checker](../../shared/application/package.odin) checks the layout and executable against the current OS. A diagnostic SHA-256 identifies the host build. It does not authenticate a publisher or authorize an installation.
