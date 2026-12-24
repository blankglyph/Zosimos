# Get started with the Zosimos graphical terminal

Zosimos boots in a 1920 × 1080 window on an x86-64 Linux desktop. Use a new directory for this walkthrough. A reset can lose unsaved work and the experimental disk format can change.

## Choose an execution profile

| Host and window | From the extracted kit | From source |
|---|---|---|
| KVM with Vulkan (default) | `python3 run.py` | `make run-mvp` |
| KVM with GTK | `python3 run.py --frontend gtk` | `make run-mvp FRONTEND=gtk` |
| TCG with GTK | `python3 run.py --accel tcg` | `make run-mvp ACCEL=tcg` |

KVM needs hardware virtualization, QEMU KVM support and access to `/dev/kvm`. Use TCG for software emulation if KVM is unavailable. The launcher stops if the chosen configuration cannot start. The same paired Virtio-GPU 2D guest and data disk work with all three choices. Type `shutdown` in the guest and wait for it to exit before switching.

## Choose a window

- **Vulkan** uses a separate X11 window with QEMU’s D-Bus display and keyboard. Leave room for an unscaled 1920 × 1080 client area. The tested x86-64 presenter needs glibc 2.38 or newer, GLib and GIO, Pixman, Vulkan, XCB with ICCCM and XKB, and xkbcommon with X11 support. The Vulkan driver must support FIFO latest-ready with four images, present ID and wait version 2, calibrated timestamps and display-stage presentation timing. Only the tested KVM and Vulkan configuration passed the 60 Hz software check. Physical delivery and tearing remain unverified.
- **GTK** uses QEMU’s own GTK window with host GL off. Select it if Vulkan, X11 or the D-Bus display is unavailable. It requires QEMU with GTK support and makes no timing guarantee. The GTK source launch does not compile the Vulkan presenter.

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

Keep the directory printed by `pwd` to reopen the same workspace. For GTK or TCG, substitute the corresponding [launch command](#choose-an-execution-profile) on the last line. Python’s ZIP extractor drops the executable bit. The `chmod` command restores it for the presenter. You can also extract with `unzip` and run one of the commands above from the extracted directory. Keep `run.py`, `interactive.py` and `presenter-interactive` together. Use a terminal so that you can see errors and recovery prompts.

If firmware detection fails, point `OVMF` at the combined file, for example `OVMF=/usr/share/edk2/x64/OVMF.4m.fd python3 run.py`. The same override works with Make.

**Keep each workspace together.** Every extraction of the same ZIP has the same volume ID. Mixing files can make the guest save to the wrong copy without warning. Shut down the VM before moving or backing up the whole directory. Keep `boot.img`, `volume-0.img` and `mounts.json` from the same workspace together. Run `python3 run.py` in the same directory again to keep your work. Extract the ZIP into a different empty directory for a fresh start. Never extract over a workspace you want to keep.

## Start from source

In addition to the VM tools above, install GNU Make, Odin, NASM, LLVM LLD (`ld.lld` and `lld-link`) and mtools (`mformat`, `mmd`, `mcopy`). Odin also needs a working host C toolchain with Clang, `ld` and development libraries to link the package checker. For a Vulkan launch or a complete kit build, also install `pkg-config`, a C compiler, recent Vulkan headers with the extensions above and the development packages for `gio-unix-2.0`, `pixman-1`, `vulkan`, `xcb-icccm`, `xcb`, `xkbcommon-x11`, `xkbcommon` and `xcb-xkb`. The reference environment uses Odin `dev-2026-12:709b1cf51` and QEMU 11.1.3. From the repository root run

```sh
make run-mvp
```

The first launch builds the OS and example separately and creates `.zosimos-mvp-paired/`. Subsequent launches preserve the volume and its Downloads folder. This workspace survives `make clean`. For a **fresh workspace** without changing your usual one, run

```sh
work=$(mktemp -d "$HOME/zosimos-work.XXXXXX") &&
printf 'Workspace saved in %s\n' "$work" &&
make run-mvp MVP_FOLDER="$work"
```

Use the printed path as `MVP_FOLDER` to return. Only run one VM per workspace. To build a fresh kit, run `make mvp-image`. The archive in `build/zosimos-mvp.zip` includes a new volume with the example package. Your workspace stays private. Each build creates a new disk identity. The published checksum applies only to the downloaded ZIP.

Older source workspaces stay separate. Use `make run-mvp-bochs` for an existing `.zosimos-mvp/` Bochs workspace and `make run-mvp-vulkan` for the earlier `.zosimos-mvp-vulkan/` workspace. Keep each original `mounts.json` and disk together. The launcher refuses a workspace for a different guest display.

## If the desktop never appears

QEMU may briefly show **Display output is not active** during normal startup. Check the launching terminal. The launcher also tries to show an error dialog on X11 with Python Tk installed. Keep the code and launch command for support. You do not need to send your documents or disk.

- **Waiting for startup confirmation** means a stage has gone 30 seconds without confirmation. Check whether the VM is paused or the host is busy. If it says **first focused prompt**, the devices were admitted but the desktop has yet to confirm a prompt that accepts input. Give a slow boot time to finish. The warning clears on confirmation.
- **B1, B2 or BC** means missing NX protection, a loader failure or incompatible CPU features or settings. Check the CPU profile, original boot image and x64 OVMF installation.
- **B4 or B5** means the clock or its wakeup check failed before the desktop and storage could start. Check Q35 and ACPI settings and retry with less host load.
- **C5 or C6** means the PCI configuration window is missing or disagrees with the Q35 root. Check the original Q35 machine and firmware settings.
- **C7** means the loader and kernel disagree or memory placement failed. Use the complete matching boot image and restore the guest RAM settings.
- **C8** means no live approved selection was available for a required driver. Check the sealed kit and any earlier coordinator warning.
- **CE** means the VM has too little usable memory for the desktop, its drivers and the services it needs. The devices are not at fault. Restore the launcher's 2 GiB of RAM. The desktop normally refuses before using the display, and storage may still be active.
- **B7, B8 or B9** means display setup failed, the display missed its startup deadline or the keyboard failed to start. Check the launcher’s original Virtio devices and interrupt settings. Storage may still be active.
- **BE, BF or C0** means the display, keyboard or desktop stopped before the first prompt was confirmed. Avoid typing into a blank or frozen window. Follow recovery instructions only if you can see them. Storage may still be active.
- **Recovery copy** means startup used the second copy of the same build. Restore the complete boot image for this workspace before the next boot. **C2** means neither copy verified and startup stopped.
- **Persistent storage offline** means the guest could not safely start the disk service. Without a response from the configured disk, `shutdown` and `reboot` are refused. Keep the VM running while you copy out any work you need. A forced exit loses drafts and everything in `@temporary`. Once the VM has stopped, check the original boot image and connect only its paired data disk. C9 indicates no eligible controller, CA multiple candidates, CB missing proof of boot origin, CC an unavailable selected path and CD too little memory for the disk service. C3 is the general offline warning. Check that the original paired disk is the only data device.
- **Hardware coordinator stopped** means existing services may still work. Save accessible documents, shut down and check the boot kit.
- **BB** means an essential service stopped. Check that the boot files came from the same build.

Keep the existing data disk. The launcher does not retry a failed guest boot. If you can reach a prompt, use `shutdown`. Ctrl+C in the launching terminal forces an exit and can lose unsaved work. Wait for the VM to exit before reopening the same workspace with the [original launch command](#choose-an-execution-profile).

Wait for the prompt and **Focused** before typing commands. Use **F12** only if the desktop asks you to.

## Edit and save

Focus the **Zosimos window** and release any held keys before typing. Wait for `zosimos>` and the **Focused** label, then run these commands one at a time. Use a new project name if `demo` already exists and substitute it throughout the walkthrough.

```text
echo hello
ls @
mkdir @projects/demo
cd @projects/demo
write note first
edit note
```

The `ls @` command lists the collections and aliases in this shell. Use `ls @projects` to see what’s inside that collection.

Press **End**, type ` second` including the leading space, then press **Ctrl+S**. Wait for `saved revision 2 (durable)` and the prompt. A save returns you to the shell if you make no further edits. If you keep typing during a save, the editor stays open. Save again to keep those later edits.

Press **Ctrl+Enter** to open the second terminal. Run `read @projects/demo/note` there and check for `first second`. Each shell has its own working directory. Hold **Ctrl** and tap **]** repeatedly to switch between them. Close a window with **Ctrl+W**. The remaining window takes focus. Reopen the closed window with **Ctrl+Enter**. Press **Ctrl+]** to focus after reopening. The original shell and its work are still there.

## Install and stop an application

In a main terminal, run the following commands one at a time. The example in Downloads starts uninstalled. Only install software you trust.

```text
install @downloads/greet.pkg
greet
greet --wait
```

The first invocation prints `Hello from a local application!`. The second deliberately waits indefinitely. Press **Ctrl+C** to stop it and run `echo ready`. Alternatively, while the application waits, use **Ctrl+]** to reach the other main terminal, run `ps`, then use `stop ID` with the displayed number.

Run `reboot` and wait for the new prompt. Run `read @projects/demo/note` and `greet` again. Both should work without recreating or reinstalling anything. Use `apps --remove greet` to uninstall the command, then read the document again. The original downloaded package remains available.

Finish with `shutdown` and wait for QEMU to exit. Finish active jobs in both terminals first. If a draft blocks shutdown, return to its owning shell and run `edit` to recover the text under a fresh name. Use `edit discard draft` only if you intend to lose that draft.

## Keyboard reference

The editor writes `^` for Ctrl. Use the US keyboard layout. **Ctrl+]** means hold Ctrl and tap the right square bracket key. Wait for **Focused** before typing. Try `help`, `help keys` and `help edit` at the prompt.

| Context | Keys | Effect |
|---|---|---|
| Desktop | Ctrl+Enter, Ctrl+W | Open or reopen a terminal, close the focused view. Closing keeps its job alive and focuses the remaining window. |
| Desktop | Ctrl+] | Switch terminals, toggle focus with one window or resume after recovery. |
| Foreground job | Ctrl+C | Stop the focused command, including an editor. Check for changes before retrying a write. |
| Shell | Enter, Tab | Run the line, complete a command, help topic or path. |
| Shell | Up, Down | Recall older or newer commands. Down past the newest returns to your draft. |
| Shell and editor | Left, Right, Home, End | Move the caret or jump to a line boundary. |
| Shell and editor | Backspace, Delete | Erase to the left or right. At a line boundary the editor can join lines. |
| Editor | Up, Down, Enter | Move between lines or split a line. |
| Editor | Ctrl+S | Save the current text. Wait for durable confirmation. |
| Editor | Ctrl+K or Ctrl+Shift+S | Save As. Type to replace the suggestion, Enter to save, Esc to return. |
| Editor | Ctrl+R, Ctrl+Q | Reload the saved revision or quit. Repeat the same shortcut if asked to confirm losing changes. |
| Application replacement | Space, Esc, `yes` then Enter | Page a long name when prompted, cancel, or approve the reviewed replacement. |

## Recovery

In Vulkan mode a window close request reminds you to type `shutdown`. If the presenter exits unexpectedly, the launcher pauses the same VM and tries one replacement window. Refocus it to continue. A further loss prompts in the launching terminal. Press Enter to reconnect. Typing `poweroff` forces the VM off and can lose unsaved work. Reconnection requires QEMU to be running.

| What you see | What to do |
|---|---|
| `Input lost - Ctrl+]` or `Waiting - Ctrl+]` | Press **Ctrl+]** to resume or switch. Check the line before submitting it. |
| `Draft kept` after interruption | Run `edit` in that shell. Save the recovery copy under a new name. |
| `Terminal view unavailable` | Press **Ctrl+T** to retry the view. With healthy views this replaces the selected view. |
| `Stopped - Ctrl+]`, then `Retry with Ctrl+R` | Select the window with **Ctrl+]** and press **Ctrl+R** for one shell restart within its session. |
| `Terminal session ended` | Use the displayed **Ctrl+1** or **Ctrl+2** to start a fresh session. Unsaved text there may be lost. |
| Full-screen desktop retry | Press and release **F12** once. Wait for the desktop to redraw. |

Use **Ctrl+]** to restore focus after a restart. If a session ended during a save, inspect the destination before repeating the command.

The paired display can reset once after a graphics failure. If it fails again, the last image can stay on screen with **Focused** still visible and input disabled. Only press F12 when the recovery prompt appears. If the VM remains unresponsive, a forced restart can lose unsaved work. Reopen the same workspace and check the destination of any interrupted save.

## Supported VM and limits

The launcher uses x86-64 Q35 with one virtual CPU, 2 GiB RAM and combined x64 OVMF. The 1920 × 1080 display is Virtio-GPU 2D at PCI slot 8. The guest uses a 16 MiB Virtio block disk at slot 5, a Virtio keyboard at slot 9 and a read-only UEFI boot drive. Serial, networking, legacy keyboard, PIT and HPET are disabled. Trust the host, firmware, emulated devices and drivers. The VM has no enforced IOMMU isolation. Physical machines are unsupported.

The two-window terminal uses an ASCII grid. There is no mouse interface. Files under `@temporary` disappear on reboot. Local applications currently receive output access only. The prototype displays `v0.1` and uses native ABI 22.

## Check a source build

Both `make test-mvp` and `make test-mvp-paired` build the full kit, so even headless runs need the presenter build dependencies listed above. Run `make test-mvp` for TCG or `make test-mvp ACCEL=kvm` for KVM. The headless test boots two fresh copies of the kit, checks the active accelerator, types through the virtual keyboard, compares guest pixels and verifies each saved disk after guest shutdown. It leaves existing workspaces alone.

Use `make test-mvp-paired` for the same checks plus delayed output, focus, recovery and saved data checks on disposable disks. Add `ACCEL=kvm MVP_WINDOW=1` to run the two acceptance passes with GTK windows. Keep the keyboard idle during those automated runs. They check guest pixels and cannot verify monitor timing.

Use `make test-mvp-vulkan` on a compatible KVM desktop to check the packaged presenter, focus changes, remapping, reconnection and editing through the host keyboard path. Leave the test window focused during typing. These tests use disposable disks.
