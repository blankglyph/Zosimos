# ☿ Zosimos

Zosimos is an experimental x86-64 operating system for learning how a daily-use terminal and desktop can be built on a small microkernel. The prototype boots from our UEFI loader, runs a supervised shell with a graphical or serial terminal, and launches a fresh native Odin program each time you type `echo`. [Learn how capabilities let `echo` print without reading your keystrokes](docs/guides/capabilities.md).

> **Experimental development**
>
> Expect breaking changes while the system is experimental. The [v0.1.0 release](docs/design/decisions.md#031--freeze-the-v010-mvp) includes a terminal editor in QEMU. The [v0.2.0 goal](docs/manual/18-roadmap-and-limits.md#187-v020-windowing-desktop) is to run a native graphical Notepad that can create, open, edit and save plain-text files.

[Manual](docs/manual/README.md) · [Documentation index](docs/README.md) · [Code reference](docs/code/README.md) · [Design decisions](docs/design/decisions.md) · [Testing](docs/manual/16-testing.md) · [Before making changes](CONTRIBUTING.md)

## Try the prototype

On Linux, put Odin, GNU Make, NASM, Clang, the host linker `ld`, LLVM LLD (both `ld.lld` and `lld-link`), mtools, Python 3.11 or later and `qemu-system-x86_64` on your path. Install the host C development libraries and combined x64 OVMF firmware. For the graphical walkthrough, use QEMU with a graphical display backend. The tested host uses Void Linux, Odin `dev-2026-12:709b1cf51`, QEMU 11.1.3 and the combined firmware file `/usr/share/edk2/x64/OVMF.4m.fd`.

For the [graphical walkthrough](docs/guides/getting-started.md), run

```sh
make run-mvp
```

The default is **KVM with a host Vulkan window** on x86-64 Linux. See the [host requirements](docs/guides/getting-started.md#choose-a-window) for the X11, Vulkan and QEMU D-Bus dependencies. For QEMU’s GTK window use `make run-mvp FRONTEND=gtk`. Without KVM access use `make run-mvp ACCEL=tcg` for functional testing. Switching windows keeps the same guest and data disk.

The first launch builds the OS and a separate example application. Your files persist in `.zosimos-mvp-paired/`. Focus the Zosimos window, see the [keyboard reference](docs/guides/getting-started.md#keyboard-reference) and use `shutdown` in the guest to finish. To try it without a compiler, [extract the boot kit](docs/guides/getting-started.md#start-from-the-image-kit) into an empty directory and run `python3 run.py` there.

Use `make mvp-image` to build a fresh kit in `build/zosimos-mvp.zip`. Use `make test-mvp` to exercise the [full workflow](docs/manual/18-roadmap-and-limits.md#185-acceptance-test) twice on disposable copies.

### Serial shell

```sh
make image
make run
```

`make run` builds the image if necessary. QEMU uses one emulated CPU, 256 MiB RAM, a read-only virtual disk and the current terminal for serial I/O. Wait for the prompt after the firmware messages. If Make cannot find your combined firmware file, set `OVMF=/path/to/OVMF.fd` on the Make command line. A split CODE/VARS installation needs a combined image or an adapted QEMU command.

```text
Zosimos v0.1
zosimos> help
help [command]   show usage
echo [words]     print words
ls @  collections  storage  bind  workspace
pwd  cd  ls  mkdir  info  read  write
edit  copy  move  remove  open
zosimos> echo hello
hello
zosimos>
```

Use Backspace or Delete to erase the last character. Press Enter to run a line and Ctrl+C in the host terminal to stop QEMU. The shell accepts up to 256 printable ASCII bytes, runs one foreground command at a time and rejects oversized lines without executing a prefix. Spaces separate words. Single or double quotes preserve spaces and empty arguments. A backslash quotes the next byte outside single quotes. Try `echo "a  b" "" c`. `help` is built in. `echo` lives in its own executable. If the shell exits or faults, [init can replace it](docs/code/abi.md#shell-supervision) up to three times per boot. Other tasks keep running. The boot bundle stays read-only. `make run` uses volatile filesystems.

## See the shell on screen

Run `make run-display` on a graphical host. Type `echo hello` in the **QEMU window**. The normal image boots a [focused grid terminal](docs/manual/12-terminal-and-input.md#122-wiring-on-the-normal-graphical-boot) on Q35 at 1920 × 1080 with COM1 removed. The Virtio keyboard uses a US layout. Hold a letter or Backspace to repeat it. If the window reports input loss, press **Ctrl+]** to resume and check the draft before submitting it. Keep this configuration in a trusted VM because it lacks IOMMU enforcement.

- Press **Ctrl+Enter** to open a [second terminal](docs/manual/12-terminal-and-input.md#122-wiring-on-the-normal-graphical-boot) beside the first. Hold **Ctrl** and tap **]** each time you want to switch. If the selected terminal says `Waiting - Ctrl+]`, press **Ctrl+]** to [switch back](docs/manual/12-terminal-and-input.md#focus-in-the-compositor). Wait for `Focused` before typing. Each terminal keeps its own command, foreground reader and shell restart budget. Run `ls @` to see this shell’s collections and aliases. Use `ls @projects` to look inside one.
- Press **Ctrl+C** inside the grid to [stop the focused command](docs/manual/13-shell-and-commands.md#1311-stopping-a-command), including file lookup and editor startup. If you see `Draft kept`, use [edit without a filename](docs/manual/13-shell-and-commands.md#138-the-editor) in that shell to recover your text and caret. Save under a new name or use `edit discard draft` to forget it. In another desktop shell, run `ps` and then `stop ID` using the listed number. Check for changes before repeating a write.
- If the header says `Stopped - Ctrl+]`, press **Ctrl+]** to select that terminal. At `Retry with Ctrl+R`, press **Ctrl+R** for [one shell restart](docs/design/decisions.md#081--allow-one-user-requested-shell-retry-in-the-original-terminal). Press **Ctrl+]** at the new prompt to resume. Use `edit` to recover a retained draft.
- If a window says `Terminal session ended`, unsaved work in that terminal may be lost. Use its displayed **Ctrl+1** or **Ctrl+2** to [start fresh](docs/design/decisions.md#083--contain-session-loss-to-one-terminal), then **Ctrl+]** to focus. The other terminal remains available.
- If the whole screen offers a [desktop retry](docs/design/decisions.md#082--retry-a-stopped-desktop-through-the-boot-devices), press and release **F12** once. Wait for the windows to return, then press **Ctrl+]** to focus one. If the warning returns, you can try again. Resetting the VM can lose unsaved work.
- Press **Ctrl+W** to [close the focused window](docs/manual/12-terminal-and-input.md#keymap-and-shortcuts). Its shell and running program stay alive. The remaining window moves to the center and takes focus. Press **Ctrl+Enter** to reopen a window, even from an empty desktop. After reopening, press **Ctrl+]** to resume typing.
- Each [interactive job](docs/manual/12-terminal-and-input.md#changing-the-reader) has its own context. A nested workspace keeps its history and directory while you run `edit`. Exit the workspace to return to the parent shell.
- Wait for the new prompt or editor before typing after an interactive program change. The grid [discards queued keys on handoff](docs/manual/12-terminal-and-input.md#changing-the-reader). After a shell or interactive program fault, press **Ctrl+]** at the warning to resume.
- Type `clear` to clear just this screen. Up twice recalls the command you ran before `clear`. If a quote is unfinished, press Up to correct it and Enter to try again.
- Press **Tab** to [complete a command or path](docs/manual/13-shell-and-commands.md#tab-completion). Try `ec` followed by Tab, then type `hello` and press Enter.
- Press **Up** and **Down** to [recall commands](docs/manual/13-shell-and-commands.md#132-typing-a-command). Down past the latest command restores your draft and caret. Try `help keys` and `help write`.
- Use Left, Right, Home and End to move the caret. Type to insert, Backspace to erase before it and Delete to erase under it.
- Try `write note first` and `open note with files`. The [read-only action](docs/design/decisions.md#067--bind-declared-actions-to-caller-selected-resources) passes just the selected document and command output.
- Wait for a **durable** save. Use `reboot` to restart or `shutdown` to power off from a main graphical shell. Finish active jobs and resolve pending drafts in both terminals first. The guest can still shut down after [permanent loss of the temporary provider](docs/design/decisions.md#080--allow-guest-power-after-confirmed-temporary-provider-retirement). The graphical boot keeps files in `.zosimos-grid/` by default. [Upgrade a legacy workspace offline](docs/guides/storage.md#upgrade-an-existing-workspace) before starting the new guest. Only `@temporary` uses RAM. For a disposable session use `make run-volatile-display`.
- Press **Ctrl+T** to retry a [failed view](docs/manual/12-terminal-and-input.md#128-recovery). If all visible views are healthy, Ctrl+T replaces the selected view. Press **Ctrl+]** to refocus and finish the same command. With one working window, **Ctrl+]** toggles focus.

Run `make run-serial-display` for the [mirrored serial console](docs/manual/11-graphics-and-display.md#113-console-mirroring-and-display-recovery). Type in the host terminal. If the display service exits, serial output continues while init tries to restore the framebuffer.

Run `make run-virtio-display` to use the [Virtio-GPU 2D driver](docs/manual/10-devices-and-drivers.md#104-the-virtio-gpu-grant) instead. This builds a separate Q35 diagnostic image with a trusted DMA-capable display service and no IOMMU enforcement. Keep this image in the test VM. The ordinary image never requests the GPU grant. Both paths still render text on the CPU.

The [persistent kit](docs/guides/getting-started.md#choose-an-execution-profile) uses Virtio-GPU 2D. Only the tested KVM and Vulkan configuration passed the 60 Hz software check. Physical delivery remains unverified. Use `make test-mvp-paired` for [acceptance and fault tests](docs/manual/16-testing.md#persistent-paired-display) on disposable disks.

Use `make run-virtio-grid` to try [complete-frame presentation](docs/manual/11-graphics-and-display.md#paired-scanout) with two graphical terminals and the Virtio keyboard in a trusted Q35 VM. This opt-in image uses **volatile storage**. It defaults to KVM. Use `make run-virtio-grid ACCEL=tcg` for software emulation.

### Try the graphical terminal

The following diagnostics use separate test images and shortcuts.

Run `make run-terminal` on a graphical host. This Q35 diagnostic runs the existing shell in a [session with a detachable window](docs/manual/12-terminal-and-input.md#129-the-terminal-diagnostic). Type in the **host terminal**. COM1 still supplies synthetic keyboard events. The window shows the shell's output and focus status.

Type `echo h`, then press **Ctrl+R** to fault the compositor. The window returns inactive with the unfinished command intact. Press **Ctrl+]** to give it focus, type `ello` and press Enter. The result should be `hello`. With one visible window, **Ctrl+]** toggles focus. The image includes the shell and echo without storage services.

The default session uses a grid. **Ctrl+F** switches to an independent [flowing session](docs/manual/12-terminal-and-input.md#129-the-terminal-diagnostic). Press **Ctrl+]** to focus it. Run `echo file.ini WAVE.png printed twice` and press **Ctrl+W** to alternate between full and half reading width. **Ctrl+F** returns to the grid, again inactive. Both shells retain their own work.

In this diagnostic, **Ctrl+D** closes the window and **Ctrl+T** faults it. Either leaves the session running. While detached, **Ctrl+E** starts an output-only echo command and **Ctrl+U** tests [UTF-8 output and editing permissions](docs/manual/12-terminal-and-input.md#129-the-terminal-diagnostic). The session retains UTF-8. The view shows unsupported clusters as compact hex digits. Keyboard input is still synthetic ASCII. Press **Ctrl+]** once to reattach and again to focus. These bindings belong to the test supervisor. Run `make test-terminal-session` to [verify reattachment and detached output](tools/test_display.py#L376) headlessly.

For the optional [HarfBuzz experiment](tools/test_terminal_shaping.py), run `make test-terminal-shaping` or `make run-shaped-terminal`. Press **Ctrl+G** in the latter to compare Latin, Arabic and Devanagari in each session. This post-MVP test downloads the pinned source archive on first use and needs additional host tools and local fonts.

## Native interface

Zosimos now uses **native ABI 22**. The [migration guide](docs/guides/abi-migration.md) explains how to update existing programs. The prototype banner still says v0.1. Rebuild the loader, kernel and programs together with `make -B image` when moving from an older ABI.

- [Run a program](docs/code/abi.md#structured-launch) with an exact selector, up to 255 arguments and optional named grants. They share a 512-byte message. Only the interactive shell applies its 256-byte line limit and parses quoting.
- [Choose a child’s output](docs/code/abi.md#choosing-output). Plain `rt.launch` starts without output. The shell withdraws each command’s output copies before returning to the prompt. Other launchers can supply a private sink.
- [Wait for input or child exit](docs/code/abi.md#waitable-events) while other programs keep printing. Writes report how many bytes the service accepted. [Collect a child](docs/code/abi.md#structured-process-completion) to distinguish its signed exit code from a fault or a failed wait.
- [Delegate an endpoint](docs/code/abi.md#capability-lifetime-and-revocation), revoke one branch or watch for its last copy to disappear. A handle from a previous occupant of a slot cannot access its replacement.

## Save a document across boots

Run `make run-display` to create or reuse a 16 MiB Virtio data drive. In the QEMU window, try these commands.

```text
mkdir @projects/demo
cd @projects/demo
write note first
edit note
```

Press **End**, type ` second` (including the space) and press **Ctrl+S** to save and exit. If you keep typing while the save runs, the editor stays open. Press **Ctrl+S** again after it finishes to save the later edits. Wait for the durable confirmation, type `reboot` and wait for the new prompt. `read @projects/demo/note` should show `first second`. Use **Ctrl+Shift+S** or **Ctrl+K** to [save a new copy](docs/guides/storage.md#work-in-the-shell), **Ctrl+R** to reload or **Ctrl+Q** to quit without saving. [Editing instructions](docs/guides/storage.md#work-in-the-shell) cover conflicts and limits. The [graphical checks](tools/test_grid.py#L1523) also exercise full and missing volumes and interrupted saves. Use `shutdown` to finish.

For the separate serial storage setup, run these commands on the host. Provision once. The default is a new 16 MiB virtio data image in `.zosimos-data/`. For three separate drives, use `make storage-init DRIVES="hdd ssd nvme-ssd"` for the initial provisioning.

```sh
make storage-init
make storage-run
```

At the Zosimos prompt, try the following.

```text
storage
write @documents/note "My first persistent Zosimos document"
mkdir @projects/Zosimos
cd @projects/Zosimos
copy @documents/note README.md
workspace .
read @project/README.md
exit
```

Wait for the durable save and the prompt. Stop QEMU with Ctrl+C, run `make storage-run` again and enter `read @documents/note`. Files in `@temporary` disappear on reboot. `make clean` leaves the data directory intact. These are experimental QEMU images. Keep original copies of valuable files.

The [storage guide](docs/guides/storage.md) covers navigation, editing, project import and export, drive policy and offline migration. See [the namespace decision](docs/design/decisions.md#021--resolve-names-from-granted-collections) and [storage tests](docs/manual/16-testing.md#164-storage-scenarios) for limits and failure scenarios.

## Build a local application

Run `make local-app` to build [greet](examples/greet/main.odin) independently of the boot bundle. The host packager uses Python 3.11 or later. [Transfer `build/greet.pkg` to the guest](docs/guides/local-applications.md) as an ordinary document. Run `open @downloads/greet.pkg with appcheck` to check its contents and compare the fingerprint with the build. In the main shell, [`stage @downloads/greet.pkg`](docs/guides/local-applications.md#stage-a-private-copy) verifies and seals a private copy. Use [`install @downloads/greet.pkg` and `apps`](docs/guides/local-applications.md#install-and-check-a-build) to register the package and check the active build after a cold restart. Separate staging is optional. When replacing a build, review the commands, SHA-256 fingerprints and access before typing `yes` and pressing Enter. `apps --prune` removes unused private builds. Type [`greet`](docs/guides/local-applications.md#run-an-installed-command) in either main terminal, including after restarting with the same volume. Use [`apps --remove greet`](docs/guides/local-applications.md#uninstall-a-personal-app) to uninstall while keeping the imported package and your documents.

## Test and explore

- `make bench` times verified shell and file commands on two disposable Q35 guests. `make profile` runs the same work with an optional QEMU plugin. The [benchmark harness](tools/bench.py) defines the workloads and checks their results.
- `make test-store-v2` runs the [v2 object record tests](docs/code/storage-v2.md) without booting QEMU or touching a volume. Running systems still use v1.
- `make test-local-app` runs 53 Q35 scenarios covering [external builds and transfer](docs/guides/local-applications.md#bring-a-package-to-the-graphical-terminal), [guest validation](docs/guides/local-applications.md#check-a-package-in-the-guest), [private seals and interrupted publication](docs/guides/local-applications.md#stage-a-private-copy), [registration, update approval, recovery and cleanup](docs/guides/local-applications.md#install-and-check-a-build), [execution from storage](docs/guides/local-applications.md#run-an-installed-command), [uninstall and open documents](docs/guides/local-applications.md#uninstall-a-personal-app) and [recovery from metadata damage](docs/manual/14-storage.md#146-saving-durability-and-recovery).
- `make test` runs 301 host tests followed by 15 QEMU scenarios. A failure exits with a nonzero status. The host saves a serial transcript per scenario in `build/*.log`. The scheduler scenario includes a [two-object access test](docs/code/abi.md#one-grant-for-one-object) that runs only in the test image.
- `make test-q35` repeats those tests on Q35 with the PIT and HPET off. `make test-storage` runs 15 additional QEMU scenarios and offline checks using disposable images. Run these targets in sequence.
- `make test-memory-objects` checks [protected CPU buffers and waitable release](docs/manual/04-memory.md#protected-cpu-objects) in a separate single-CPU Q35 image.
- `make test-frame-schedule` checks a [paced grid view](tools/test_frame_schedule.py) on one Q35 CPU. It verifies terminal content and focus. Display cadence requires a separate visible test.
- `make test-display` runs 16 [Q35 display scenarios](docs/manual/16-testing.md#165-display-and-graphical-scenarios), including a full-screen pixel comparison between Virtio-GPU and the boot framebuffer, denied device access, recovery during command entry and serial fallback. A separate test image [restores two windows after a compositor fault](tools/test_display.py#L265) and routes synthetic keys to the focused window.
- `make test-mvp-vulkan` checks the [packaged Vulkan presenter](docs/manual/16-testing.md#testing-the-interactive-vulkan-window), including keyboard focus, recovery and two reboots.
- `make test-mvp-cadence` installs [scrollbench](examples/scrollbench/main.odin) on a disposable paired kit and verifies scrolling alongside typing and durable saves. `make measure-mvp-cadence` [samples the GTK window](docs/manual/16-testing.md#installed-application-workload) on X11.
- `make test-cadence` checks the [numbered scrolling workload](docs/manual/16-testing.md#measuring-presentation) headlessly. `make measure-cadence` opens GTK and SDL QEMU windows in turn on an X11 desktop and reports guest and window timings. Add `CADENCE_FRONTENDS=gtk CADENCE_FLAGS=--compare` to compare immediate and paced switches on GTK. The headless checks default to TCG and the graphical measurements default to KVM.
- `make measure-mvp-host HOST_MODE=trace` [traces the installed workload](docs/manual/16-testing.md#tracing-the-installed-workload) through QEMU and GTK. Use `HOST_MODE=compare` on X11 to compare both observers with each disabled.
- `make measure-mvp-present` [tests an experimental X11 presenter](docs/manual/16-testing.md#testing-a-separate-host-presenter) using a private QEMU display connection on the same disposable paired kit.
- `make measure-mvp-vulkan` [tests host Vulkan timing](docs/manual/16-testing.md#testing-host-vulkan) over that connection. Both experiments leave the guest and the kit unchanged.
- `make measure-host` [traces the GTK display path](docs/manual/16-testing.md#tracing-host-delivery) in a short QEMU run. Add `HOST_MODE=compare` to measure the effect of the trace and X11 polling.
- `make test-pointer` checks [keyboard and pointer isolation](docs/manual/16-testing.md#virtual-pointer), absolute and relative motion, visible aim at click and recovery in nine headless Q35 boots.
- `make test-virtio-grid` checks [paired presentation](tools/virtio_grid.py) through scrolling while typing, delayed staging and commit, renderer stalls, focus changes, service recovery, lost switches and device detach.
- `make test-system` runs the [whole-system baseline](docs/manual/16-testing.md#whole-system-testing). It keeps the same installation through a blocked application, a cancelled and retried Save As, reboot and a round trip between Virtio and NVMe.
- `make test-grid` runs 73 Q35 scenarios with COM1 removed. The [grid tests](docs/manual/16-testing.md#165-display-and-graphical-scenarios) use QMP key events and pixel comparisons to check editing, focus, command control, window recovery, input isolation, interrupted saves, reboot and power-off across two terminals. `make test-contention` uses `nm` to locate the scheduler trace and checks [input under load, stalled requests and layout worker recovery during a save](tools/test_contention.py).
- `make test-lifecycle` runs 24 [Q35 recovery scenarios](tools/test_lifecycle.py). They inject stalled requests, application and service faults, failed allocations and exhausted restart budgets while checking unrelated work and saved data.
- `make debug` pauses QEMU before firmware startup and exposes a local GDB socket. Follow [the lab guide](docs/guides/lab.md) to stop at the first line of kernel code.
- `make clean` removes the generated `build/` directory. The bootable disk is `build/zosimos.img`.

Start with [one command's journey](docs/guides/architecture.md), then follow [boot and memory](docs/guides/boot-and-memory.md) and [the native interface](docs/code/abi.md). The [decision records](docs/design/decisions.md) explain what we chose and why. See [the glossary](docs/guides/glossary.md) for unfamiliar terms.

Use the [function index](docs/code/README.md) to look up a procedure or trace a boot, a shell command or a timer tick. The walkthroughs link directly to the source lines they explain.

The [hardware profiles](docs/design/hardware-profiles.md) describe the assumptions behind the QEMU configuration and the requirements for physical machines.
