# Get started with the Zosimos graphical terminal

Zosimos runs in a 1920 × 1080 window on an x86-64 Linux desktop. Use a new directory for your first launch. A reset can lose unsaved work.

The **published v0.1.0 kit** and a **current source build** have the same shell banner. The published kit has fixed, keyboard-only terminals and labels the active one **Focused**. Current builds show a teal title bar and a text cursor in the active terminal. A current build supports [two floating terminals](desktop.md) with mouse and keyboard controls. The source build adds startup reporting, a separate GTK window and checks of the host file behind each virtual disk. Keep each workspace with its own launcher.

If you are reading `README.md` from a ZIP built from source, the [keyboard reference](#keyboard-reference) and [recovery steps](#recovery) are included below. In current kits, open `LICENSING.md`, `LICENSE`, `LICENSES/` and `user/console/font-license.txt` here to read the terms offline.

**Matching source.** Keep the original ZIP. Obtain the accompanying source archive from the same distributor. For a published kit use the source for its exact tag on the [releases page](https://github.com/blankglyph/Zosimos/releases). For a local or modified build, request the complete source used to build it from the provider, identifying it by the output of `sha256sum zosimos-mvp.zip`. The shell banner alone cannot identify a build. Links in this guide are relative to `docs/guides/getting-started.md` in that source tree.

## Choose an execution profile

| Host and window | From the extracted kit | From source |
|---|---|---|
| KVM with Vulkan (default) | `python3 run.py` | `make run-mvp` |
| KVM with GTK | `python3 run.py --frontend gtk` | `make run-mvp FRONTEND=gtk` |
| TCG with GTK | `python3 run.py --accel tcg` | `make run-mvp ACCEL=tcg` |
| TCG with keyboard-only QEMU GTK (current builds) | `python3 run.py --accel tcg --frontend qemu-gtk` | `make run-mvp ACCEL=tcg FRONTEND=qemu-gtk` |

KVM needs hardware virtualization, QEMU KVM support and access to `/dev/kvm`. Use TCG for software emulation if KVM is unavailable. The launcher stops if the chosen configuration cannot start. The same paired Virtio-GPU 2D guest and data disk work with every supported window. Type `shutdown` in the guest and wait for it to exit before switching.

## Choose a window

- **Vulkan** uses a separate X11 window with QEMU’s D-Bus display, keyboard and pointer. Leave room for an unscaled 1920 × 1080 client area. The tested x86-64 presenter needs glibc 2.38 or newer, GLib and GIO, Pixman, Vulkan, XCB with ICCCM and XKB, and xkbcommon with X11 support. The Vulkan driver must support FIFO latest-ready with four images, present ID and wait version 2, calibrated timestamps and display-stage presentation timing. Only the tested KVM and Vulkan configuration passed the 60 Hz software check. Physical delivery and tearing remain unverified.
- **Zosimos GTK** in current builds draws in software. It needs GTK 3, QEMU’s D-Bus display and the same native 1920 × 1080 X11 setup and input libraries as the Vulkan window. It requires no Vulkan driver. Leave room for the full client area at 100% scaling.
- **QEMU GTK** uses QEMU’s own window with host GL off. If X11 or the D-Bus display is unavailable, select `qemu-gtk` with either accelerator. This mode requires QEMU with GTK support, omits both pointing devices and retains the keyboard and its standby. Use Ctrl+] to switch terminals. Closing this window ends the VM and risks unsaved work. The published v0.1.0 kit uses this window for `gtk` and has no `qemu-gtk` flag. Neither GTK path makes a timing guarantee.

## Start from the image kit

Download **`zosimos-mvp.zip`** and **`zosimos-mvp.zip.sha256`** from the [v0.1.0](https://github.com/blankglyph/Zosimos/releases/tag/v0.1.0) release into the same directory. Use the two files under **Assets**. The source archives contain the code for [building from source](#start-from-source).

Use a Linux desktop with Python 3.11 or later, `qemu-system-x86_64` with the selected display backend and combined x64 OVMF firmware. A split CODE/VARS pair alone will not work with this launcher. In the download directory, check the ZIP and extract it into a new folder. The commands stop if the checksum fails.

```sh
sha256sum -c zosimos-mvp.zip.sha256 &&
kit=$(mktemp -d "$HOME/zosimos-kit.XXXXXX") &&
python3 -m zipfile -e zosimos-mvp.zip "$kit" &&
cd "$kit" &&
chmod u+x presenter-interactive &&
pwd &&
python3 run.py
```

Keep the directory printed by `pwd` to reopen the same workspace. For GTK or TCG, substitute the corresponding [launch command](#choose-an-execution-profile) on the last line. Python’s ZIP extractor drops the executable bit. The `chmod` command restores it for the Vulkan presenter. When extracting a newly built kit this way, also run `chmod u+x presenter-gtk` before starting GTK. You can also extract with `unzip` and run one of the commands above from the extracted directory. Keep all extracted files together, including `pairing.py`, `provision.py` and `release.py` in kits built from current source. Use a terminal so that you can see errors and recovery prompts.

If firmware detection fails, point `OVMF` at the combined file, for example `OVMF=/usr/share/edk2/x64/OVMF.4m.fd python3 run.py`. The same override works with Make.

**Every copy is its own installation.** This applies to kits built from current source. The first start of a new copy, or the first import into it, gives it an identity of its own and says so once. Copies of the published v0.1.0 ZIP all share one identity, so mixing their files can make the guest save to the wrong copy without warning.

**Keep each workspace together.** Shut down the VM before moving or backing up the whole directory. Keep `boot.img`, `volume-0.img`, `mounts.json` and, if present, `pairing.json` from the same workspace together. To check a download, compare the ZIP with its checksum. The unpacked `boot.img` changes at the first start. Run `python3 run.py` in the same directory again to keep your work. Extract the ZIP into a different empty directory for a fresh start. Never extract over a workspace you want to keep. After you [restore a backup](storage.md#set-up-back-up-and-repair-a-kit), start it with the launcher files of the newest ZIP and choose the disk with `storage use`.

## Start from source

In addition to the VM tools above, install GNU Make, Odin, NASM, LLVM LLD (`ld.lld` and `lld-link`) and mtools (`mformat`, `mmd`, `mcopy`). Odin also needs a working host C toolchain with Clang, `ld` and development libraries to link the package checker. For either Zosimos window install `pkg-config`, a C compiler and development packages for `gio-unix-2.0`, `pixman-1`, `xcb-icccm`, `xcb`, `xkbcommon-x11`, `xkbcommon` and `xcb-xkb`. Add `gtk+-3.0` for GTK and `cairo` plus `vulkan` with recent headers supporting the extensions above for Vulkan. A complete kit build needs both. A source launch with `FRONTEND=qemu-gtk` skips both presenter builds. The reference environment uses Odin `dev-2026-12:709b1cf51` and QEMU 11.1.3. From the repository root run

```sh
make run-mvp
```

The first launch builds the OS and example separately and creates `.zosimos-mvp-paired/`. Subsequent launches preserve the volume and its Downloads folder. This workspace survives `make clean`. For a **fresh workspace** without changing your usual one, run

```sh
work=$(mktemp -d "$HOME/zosimos-work.XXXXXX") &&
printf 'Workspace saved in %s\n' "$work" &&
make run-mvp MVP_FOLDER="$work"
```

Use the printed path as `MVP_FOLDER` to return. Add `ACCEL=tcg` or `FRONTEND=gtk` if needed. Only run one VM per workspace. To build a fresh kit, run `make mvp-image`. The archive in `build/zosimos-mvp.zip` includes a new volume with the example package. Your workspace stays private. Each build creates a new disk identity. When sharing a kit, supply the matching source including local edits and keep the original ZIP checksum with it. The published checksum applies only to the downloaded ZIP.

The current launcher records each disk in `pairing.json` beside `mounts.json`. Keep both files with the disk. Copying a used workspace, restoring a backup, replacing an image, an interrupted launch or a filesystem without supported file identities can leave storage offline. The launcher cannot approve an arbitrary replacement disk. See [how to set up, back up and repair a kit](storage.md#set-up-back-up-and-repair-a-kit).

Older source directories have separate targets, `make run-mvp-bochs` for `.zosimos-mvp/` and `make run-mvp-vulkan` for `.zosimos-mvp-vulkan/`. These select a display profile. They do not convert old disk records. Keep older workspaces with their matching tools.

## If the desktop never appears

QEMU may briefly show **Display output is not active** during normal startup. Check the launching terminal. The stage codes below apply to **current source builds**, including kits made with `make mvp-image`. The published v0.1.0 launcher predates this reporting. The launcher also tries to show an error dialog on X11 with Python Tk installed. Keep the code and launch command for support. You do not need to send your documents or disk.

- **Waiting for startup confirmation** means a stage has gone 30 seconds without confirmation. Check whether the VM is paused or the host is busy. If it says **first focused prompt**, the devices were admitted but the desktop has yet to confirm a prompt that accepts input. Give a slow boot time to finish. The warning clears on confirmation.
- **B1, B2 or BC** means missing NX protection, a loader failure or incompatible CPU features or settings. Check the CPU profile, original boot image and x64 OVMF installation.
- **B4 or B5** means the clock or its wakeup check failed before the desktop and storage could start. Check Q35 and ACPI settings and retry with less host load.
- **C5 or C6** means the PCI configuration window is missing or disagrees with the Q35 root. Check the original Q35 machine and firmware settings.
- **C7** means the loader and kernel disagree or memory placement failed. Use the complete matching boot image and restore the guest RAM settings.
- **C8** means no live approved selection was available for a required driver. Check the sealed kit and any earlier coordinator warning.
- **CE** means the VM has too little usable memory for the desktop, its drivers and the services it needs. The devices are not at fault. Restore the launcher's 2 GiB of RAM. The desktop normally refuses before using the display, and storage may still be active.
- **B7, B8 or B9** means display setup failed, the display missed its startup deadline or the keyboard failed to start. Check the launcher’s original Virtio devices and interrupt settings. Storage may still be active.
- **BE, BF or C0** means the display, keyboard or desktop stopped before the first prompt was confirmed. Avoid typing into a blank or frozen window. Follow recovery instructions only if you can see them. Storage may still be active.
- **Recovery copy** means startup used the second copy of the same build. Restore the complete boot image for this workspace before the next boot. **C2** means neither copy verified and startup stopped. With a current kit you can put back [`boot.img` from its ZIP](storage.md#set-up-back-up-and-repair-a-kit).
- **Persistent storage offline** means the guest could not start the disk service. The desktop may still accept work in `@temporary`. `shutdown` and `reboot` still work. If `@temporary` holds anything, Zosimos [asks first](#shut-down-without-a-disk), because it is lost.
- **Hardware coordinator stopped** means existing services may still work. Save accessible documents, shut down and check the boot kit.
- **BB** means an essential service stopped. During startup, check that the boot files came from the same build.

### If Zosimos stops while you are working

A **kernel panic**, **fatal kernel exception** or **essential service failure** stops the session. The picture is stale. A save you just started may or may not have reached disk. An **unexpected restart** means the previous session ended without a confirmed restart. The cause may be unknown. In the keyboard-only QEMU window the launcher pauses the VM after detecting an unexpected restart. If it cannot confirm the pause, it stops that VM.

Close the interrupted VM window using its close button or the window manager’s keyboard shortcut. Start the same workspace manually. If storage is offline, run `storage`, check the disk identity and use `storage use` only for the disk you recognize. Read your saved files before trying another save. Unsaved drafts can be lost.

A **display stopped** warning alone means the guest can still be working. Leave it running to let outstanding work finish. A slow or silent VM alone cannot confirm a failure.

### Storage messages

| Code | Meaning |
|---|---|
| C9 | No eligible data controller was found. |
| CA | The guest could not establish a unique drive, for example because two drives reported the same identity. |
| CB | The guest could not verify its boot source. |
| CC | The selected storage path did not become ready. |
| CD | Too little memory was available for the disk service. |
| CF | The disk did not match the recorded drive identity. Check the launcher message for the host’s reason. |
| C3 | Storage is offline without a more specific diagnosis. |

Keep the existing data disk. Once QEMU has stopped, check that the original workspace is intact. A missing or ambiguous disk can be reported even when memory is also short. The launcher does not retry a failed guest boot. If you can reach a prompt, use `shutdown`. Ctrl+C in the launching terminal forces an exit and can lose unsaved work. Wait for the VM to exit before reopening the same workspace with the [original launch command](#choose-an-execution-profile).

Wait for the prompt and text cursor before typing commands. Use **F12** only if the desktop asks you to.

## Edit and save

Wait for the text cursor at `zosimos>` in the guest window. If startup took long enough to trigger a warning, the current launcher reports `Zosimos confirmed the first focused prompt.` once the terminal is ready. Release any held keys before typing. Commands run in the focused terminal.

- **Find a file.** `ls @` lists the collections and aliases this shell can use. `ls @projects` lists the contents of Projects. Each shell has its own working directory.
- **Open or create a document.** `edit @projects/note` opens an existing note or starts a draft. A new name appears in the directory only after its first successful save.
- **Save.** Ctrl+S saves the text as it was when you pressed the keys. A **durable** confirmation includes the saved revision. Keep typing in the same editor. Later changes still need saving. Press Ctrl+Q to quit. At the quit prompt Ctrl+S saves and quits, Ctrl+Q discards changes and Esc cancels.
- **Save a copy.** Ctrl+K opens Save As. After a successful save the editor works on the copy. See [save messages and recovery](storage.md#work-in-the-shell) if the result is uncertain.

Ctrl+Enter opens a second terminal when there is room. Ctrl+] switches focus. Ctrl+W closes the focused **view**. Its session and any running command stay alive. Ctrl+Enter can reopen the view. Use Ctrl+] to focus it.

## Install and stop an application

A fresh graphical workspace includes `@downloads/greet.pkg`. The package is a file until you install it. In a main shell, `install @downloads/greet.pkg` registers a private build. Only install software you trust.

| Command | Result |
|---|---|
| `apps` | List installed builds. |
| `greet` | Print `Hello from a local application!` and exit. |
| `greet --wait` | Print a message and wait until stopped. Ctrl+C stops the focused command. From the other main shell, `ps` lists managed jobs and `stop ID` stops the one with that number. |
| `apps --remove greet` | Remove the installation. The downloaded package stays in Downloads. |

See [local applications](local-applications.md) for package checks, updates and removal.

## Restart and shut down

Save your work, finish active jobs in both terminals and close any open app. On the floating desktop, click **☿** at the bottom left and choose **Shut down**. Press **Escape** or click outside the menu to dismiss it before choosing. If the guest needs confirmation about temporary files, use the [terminal prompt](#shut-down-without-a-disk).

In a main shell, `reboot` restarts the guest and `shutdown` powers it off. If you chose an unrecognized disk in this session, `reboot` closes the window and opens a new one, and [asks about the disk again](../manual/14-storage.md#how-a-session-ends). Wait for QEMU to exit before moving the workspace. Durable documents and installed applications survive a restart. Files under `@temporary` disappear.

**If the launcher reports an error as it exits**, keep the workspace intact and check the last messages from the launcher. A closed terminal or log pipe can hide a warning. Python can return status `120` if it cannot finish writing output, even after the VM exits normally. A VM or storage error can occur in the same run. Wait for QEMU to stop, check any reported drive problem and use a working terminal for the next start. Verify your files before relying on a save.

### Shut down without a disk

If a disk is missing or was never opened, `shutdown` and `reboot` work as usual. If `@temporary` then holds files or folders, they may be your only copy. Zosimos asks once:

```text
A disk is offline. Files in @temporary
will be lost.
Shut down anyway? yes + Enter or Esc>
```

Type `yes` and press Enter to go on. Any other key keeps the system on with everything in place. The other terminal keeps working while the question is open. If something in `@temporary` changes meanwhile, your `yes` no longer counts and nothing is shut down, even if you removed the last file. Type the command again. It asks again only if files are left. The missing disk is not changed and opens at the next start as before.

A disk that was already in use and then failed is different. Zosimos refuses to shut down until that disk confirms its last writes.

If an unsaved draft blocks shutdown, return to its shell and run `edit` to recover the text under a fresh name. Use `edit discard draft` only if you intend to lose that draft.

## Point and scroll in current builds

In Zosimos GTK and Vulkan, click inside a terminal and wait for the text cursor before typing. Turn the wheel over either terminal to read earlier output without moving keyboard focus. In the focused terminal you can also drag the scroll bar or press **Shift+Page Up**. Use **Shift+Page Down** until the separator disappears to return without running your command.

On the floating desktop, drag the title to move a window or an edge to resize it. Click a terminal’s name on the bottom strip to retrieve it, even when both terminals are minimized. Use **−**, **□** and **×** at the top right of the window to minimize, maximize or close it. The overlapping squares restore its previous size. **Ctrl+Enter** reopens it. After cancelling a resize with **Escape**, wait for the original size to return before closing.

Try [two unfinished commands](desktop.md#try-two-unfinished-commands) to see which terminal receives input. The [desktop guide](desktop.md) covers the window menu, keyboard adjustments, resizing limits and [pointer recovery](desktop.md#after-an-interruption).

## Keyboard reference

The editor writes `^` for Ctrl. Use the US keyboard layout. **Ctrl+]** means hold Ctrl and tap the right square bracket key. Wait for the text cursor before typing. Try `help`, `help keys` and `help edit` at the prompt.

| Context | Keys | Effect |
|---|---|---|
| Desktop | Ctrl+Enter, Ctrl+W | Open or reopen a terminal, close the focused view. Closing keeps its job alive and focuses the remaining visible terminal, if any. |
| Desktop | Ctrl+] | Switch terminals, toggle focus with one window or resume after recovery. |
| Floating desktop | Left Alt+Tab, Left Alt+Shift+Tab | Choose a window, including a minimized one. Escape cancels. |
| Floating desktop | Ctrl+Space then N, X or H | Minimize, maximize or restore, show or hide the hints. |
| Desktop (current builds) | Ctrl+Space or F6 | Open the [window menu](desktop.md#move-and-resize). Arrows or Tab select a command. Enter runs it. |
| Floating desktop | F7, F8 | Move or resize the focused window. Restore a maximized window first. |
| Moving or sizing | Arrows, Shift+arrows, Tab | Adjust, fine-tune, change the resize corner. Enter finishes and Escape cancels. |
| Terminal (current builds) | Shift+Page Up, Shift+Page Down | Page through output in the focused terminal without changing the draft. |
| Foreground job | Ctrl+C | Stop the focused command, including an editor. Check for changes before retrying a write. |
| Shell | Enter, Tab | Run the line, complete a command, help topic or path. |
| Shell | Up, Down | Recall older or newer commands. Down past the newest returns to your draft. |
| Shell and editor | Left, Right, Home, End | Move the caret or jump to a line boundary. |
| Shell and editor | Backspace, Delete | Erase to the left or right. At a line boundary the editor can join lines. |
| Editor | Up, Down, Enter | Move between lines or split a line. |
| Editor | Ctrl+S | Save the current text. Wait for durable confirmation. |
| Editor | Ctrl+K or Ctrl+Shift+S | Save As. Type to replace the suggestion, Enter to save, Esc to return. |
| Editor | Ctrl+R, Ctrl+Q | Reload or quit. At the quit prompt use Ctrl+S to save and quit, Ctrl+Q to discard or Esc to cancel. |
| Application replacement | Space, Esc, `yes` then Enter | Page a long name when prompted, cancel, or approve the reviewed replacement. |

## Recovery

In Vulkan and Zosimos GTK a window close request reminds you to type `shutdown`. If the presenter exits unexpectedly, the launcher pauses the same VM and tries one replacement window. Refocus it to continue. A further loss prompts in the launching terminal. Press Enter to reconnect. Typing `poweroff` forces the VM off and can lose unsaved work. Reconnection requires QEMU to be running.

| What you see | What to do |
|---|---|
| `F11 resume pointer` or `F11 spare pointer` | Release the mouse buttons. Press and release **F11** once. Wait for the ordinary title and move the pointer before clicking again. With **Pointer offline**, use the keyboard. |
| `Input lost - Ctrl+]` or `Waiting - Ctrl+]` | Press **Ctrl+]** to resume or switch. Check the line before submitting it. |
| `Draft kept` after interruption | Run `edit` in that shell. Save the recovery copy under a new name. |
| `Terminal view unavailable` | Press **Ctrl+T** to retry the view. With healthy views this replaces the selected view. |
| `Stopped - Ctrl+]`, then `Retry with Ctrl+R` | Select the window with **Ctrl+]** and press **Ctrl+R** for one shell restart within its session. |
| `Terminal session ended` | Use the displayed **Ctrl+1** or **Ctrl+2** to start a fresh session. Unsaved text there may be lost. |
| `Display stopped` in the host window or launcher | The picture is stale. Input is disabled and F12 cannot restore this display. Work can continue without a picture. Even if the replacement window fails, the launcher lifts its own reconnect pause so a save can finish. A manually paused VM stays paused. Forcing an exit can lose unsaved work. Check the file on the next boot. |
| `Stopping desktop services...` or `Checking the standby keyboard...` | Wait without typing. |
| `Press and release F12 to retry the desktop.` or `Press and release F12 to use the spare keyboard.` | If F12 is already down, release it. Press and release **F12** once while the instruction is visible. |
| `Press and release F12 for the next step.` | In keyboard-only QEMU GTK, press and release **F12**. Wait for the next instruction. |
| `Press F11 to confirm the spare keyboard.` or `Press F11 to confirm desktop recovery.` | Release any held keys. Press **F11** once when you’re ready to restore the desktop. |
| `Restoring the desktop...` | Wait for the desktop to redraw before selecting a terminal. |
| `Keyboard unavailable` or any screen saying `Input is disabled for this boot.` | F12 cannot restore input. Resetting the VM can lose unsaved changes. |

After desktop recovery, reopen a terminal with **Ctrl+Enter** if the desktop is empty. Press **Ctrl+]** to select a terminal and wait for the text cursor before typing. If a session ended during a save, check the destination before repeating the command.

The paired display can reset once after a graphics failure. If it fails again, the picture can freeze. When the host reports **Display stopped**, ignore any F12 prompt or text cursor still on screen. A forced restart can lose unsaved work. Reopen the same workspace and check the destination of any interrupted save.

## Supported VM and limits

The launcher uses x86-64 Q35 with one virtual CPU, 2 GiB RAM and combined x64 OVMF. By default the 1920 × 1080 display is Virtio-GPU 2D at PCI slot 8. The guest uses a 16 MiB Virtio block disk at slot 5, a Virtio keyboard at slot 9 and a read-only UEFI boot drive. The serial console, networking, legacy keyboard, PIT and HPET are disabled. To attach the same disk through a separate SATA controller instead, add `--controller sata` to `run.py` or `CONTROLLER=sata` to `make run-mvp`. You can change this at any start. Starting from a SATA drive is unsupported. Trust the host, firmware, emulated devices and drivers. The VM has no enforced IOMMU isolation. Physical machines are unsupported.

The [current paired launcher](../../tools/mvp_vm.py) also supplies a standby keyboard. Vulkan and Zosimos GTK add a Virtio tablet for absolute pointing and a spare tablet. QEMU GTK keeps the keyboards only.

The two terminal sessions accept US keyboard input and display printable ASCII directly. Other text uses a [code point preview](../manual/12-terminal-and-input.md#127-the-view). Files under `@temporary` disappear on reboot. Installed commands receive terminal output access only. One [installed window application](local-applications.md#open-field-beside-two-terminals) can run beside the terminals and use a file you select for it. The prototype displays `v0.1` and uses native ABI 22.

## Check a source build

Both `make test-mvp` and `make test-mvp-paired` build the full kit, so even headless runs need the presenter build dependencies listed above. Run `make test-mvp` for TCG or `make test-mvp ACCEL=kvm` for KVM. The headless test boots two fresh copies of the kit, checks the active accelerator, types through the virtual keyboard, compares guest pixels and verifies each saved disk after guest shutdown. It leaves existing workspaces alone.

Use `make test-mvp-paired` for the same checks plus delayed output, focus, recovery and saved data checks on disposable disks. Add `ACCEL=kvm MVP_WINDOW=1` to run the two acceptance passes with GTK windows. Keep the keyboard idle during those automated runs. They check guest pixels and cannot verify monitor timing.

For the current desktop, run `make test-floating`, `make test-window-controls` and `make test-tasks` with the [shared baseline](../manual/16-testing.md#whole-system-testing) on the same revision. These tests cover movement, keyboard adjustment, switching and recovery.

Use `make test-mvp-vulkan` on a compatible KVM desktop to check the packaged presenter, focus changes, remapping, reconnection and editing through the host keyboard path. Leave the test window focused during typing. These tests use disposable disks.
