# ☿ Zosimos

Zosimos is an experimental x86-64 operating system built around a small **microkernel**. It boots through its own UEFI loader. The current [graphical desktop](docs/guides/desktop.md) has two floating terminals, a terminal text editor and installable commands. It can also open one [installed window application](docs/guides/local-applications.md#open-field-beside-two-terminals) beside them. You can move, resize and switch windows with the mouse or keyboard. The supported environment is a trusted QEMU virtual machine on Linux.

The kernel controls memory, CPU time and access to resources. Separate programs run the shell, draw windows, handle the keyboard and store files. When you enter `echo hello`, the shell starts a new process and gives it permission to write to your terminal. Reading the next keystroke requires a different permission. See [how a command runs](docs/guides/architecture.md) and [how capabilities work](docs/guides/capabilities.md).

[Documentation](docs/README.md) · [System manual](docs/manual/README.md) · [Source reference](docs/code/README.md) · [Design by topic](docs/design/topics/README.md) · [Contributing](CONTRIBUTING.md)

## Try the prototype

**Published release.** The [v0.1.0 kit](https://github.com/blankglyph/Zosimos/releases/tag/v0.1.0) runs without a compiler. Follow the [download, verification and startup instructions](docs/guides/getting-started.md#start-from-the-image-kit). The release has fixed-size terminals and keyboard controls. The editor runs inside a terminal. Opening terminals and independent Notepad windows as resources allow, multicore execution and multiple displays are [v0.2.0 goals](docs/manual/18-roadmap-and-limits.md#187-v020-windowing-desktop).

**From source.** Install the [Linux build tools](docs/manual/02-build-and-run.md#21-toolchain), QEMU and combined x64 OVMF firmware. Run one of the following commands from the repository root. The first build compiles the OS and the example application separately.

| Command | Where to type | Storage |
|---|---|---|
| `make run-mvp` | Vulkan window on X11, with KVM | Persistent |
| `make run-mvp FRONTEND=gtk` | Zosimos GTK window, with KVM | Same workspace |
| `make run-mvp ACCEL=tcg` | Zosimos GTK window, software emulation | Same workspace |
| `make run-mvp ACCEL=tcg FRONTEND=qemu-gtk` | QEMU’s own GTK window, keyboard only | Same workspace |
| `make run` | Host terminal, software emulation | RAM only |

The graphical commands use the same Q35 guest. [Window requirements](docs/guides/getting-started.md#choose-a-window) vary. Use `shutdown` in the guest and wait for QEMU to exit before switching windows. If firmware detection fails, pass `OVMF=/path/to/OVMF.fd` to Make.

**Keep the release kit and source workspaces separate.** The source launcher uses `.zosimos-mvp-paired/` by default. The release kit keeps its files beside `run.py`. Changes to the loader and [disk recognition](docs/guides/storage.md#workspace-files-and-recovery) can affect compatibility even when the banner and application ABI are unchanged. Use disposable data and keep independent backups. The current virtual devices and their drivers are trusted. [Hardware DMA isolation](docs/manual/15-security-model.md) remains open.

### Serial shell

`make run` builds and boots the PC image with one virtual CPU, 256 MiB of RAM and a read-only boot disk. After the firmware messages, the session looks like this.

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

Backspace and Delete erase the last character. Enter submits the line. Ctrl+C in the host terminal stops this VM. All documents in this profile disappear on exit. See [shell syntax and commands](docs/manual/13-shell-and-commands.md) and [persistent serial storage](docs/guides/storage.md#pick-a-boot-mode).

## See the shell on screen

Wait for the text cursor at `zosimos>` before typing in the guest window. On a [current paired desktop](docs/guides/desktop.md), click a window to focus it, drag its title bar to move it or drag an edge or corner to resize it. Scroll over the text to read earlier output without changing focus. Each shell has its own current directory, command history and foreground job. The [terminal session](docs/manual/12-terminal-and-input.md) holds the text independently of the window showing it.

| Action | Keys or command |
|---|---|
| Show commands or help for one command | `help`, `help keys`, `help edit` |
| Complete a name or recall a command | Tab, Up and Down |
| Open or reopen a terminal | Ctrl+Enter |
| Switch focus or resume input after recovery | Ctrl+] |
| Close the focused view and keep its session running | Ctrl+W |
| Stop the focused command | Ctrl+C inside the guest |
| Restart or power off | `reboot` or `shutdown` in a main shell |

Current source builds add these controls when the floating desktop is available.

| Action | Controls |
|---|---|
| Open the window menu | Ctrl+Space or F6 |
| Switch or retrieve a floating terminal | Alt+Tab, Alt+Shift+Tab to reverse, Escape to cancel |
| Minimize, maximize or restore a floating terminal | Ctrl+Space then N or X. H shows the keys. |
| Open or select the installed window application | F5 |
| Move or resize | F7 or F8, arrows, Enter to finish or Escape to cancel |
| Shut down | Click **☿** at the bottom left, then **Shut down** |

See the [keyboard reference](docs/guides/getting-started.md#keyboard-reference), [startup messages](docs/guides/getting-started.md#if-the-desktop-never-appears) and [recovery controls](docs/guides/getting-started.md#recovery). The [other VM profiles](docs/manual/02-build-and-run.md#25-images-and-how-to-run-them) include a Bochs grid, a mirrored serial console and separate display and terminal diagnostics. Their storage and shortcuts differ.

## Save a document across boots

On the persistent desktop, `ls @` lists the collections available to the shell. `edit @projects/note` opens a document or starts a new draft. Ctrl+S saves and keeps the editor open. Ctrl+K opens **Save As**. Ctrl+Q quits or offers options for an unsaved draft. Wait for a **durable** confirmation before relying on a disk copy. Files in `@temporary` live in RAM.

An interrupted save can reach disk before the editor receives a reply. [Check the save result](docs/guides/storage.md#work-in-the-shell) before repeating it. If the terminal reports **Draft kept**, use `edit` in that shell to recover the text while the session is still running.

## Build a local application

`make local-app` builds [greet](examples/greet/main.odin) as `build/greet.pkg` independently of the OS. A new `make run-mvp` workspace already contains a copy in Downloads. `install @downloads/greet.pkg` registers it, `greet` runs it and `apps` lists installed builds. [Package verification, import, updates and removal](docs/guides/local-applications.md) are separate from editing documents.

[Field](examples/field) is a small window application. Build it with `make local-app APP=examples/field` and [open it beside two terminals](docs/guides/local-applications.md#open-field-beside-two-terminals). It can read or edit only a file you select for it.

## Native interface

The prototype uses **native ABI 22**. The [runtime](docs/manual/08-native-runtime-and-apps.md) wraps [system calls](docs/manual/07-system-call-reference.md) and service messages. The [ABI reference](docs/code/abi.md) covers launch, input and output, waiting, delegation and revocation. See the [migration guide](docs/guides/abi-migration.md) when rebuilding older programs.

## Test and explore

Run targets in sequence because they share build products. The [testing manual](docs/manual/16-testing.md) covers the complete suites, fault scenarios and measurement tools.

| Command | Purpose |
|---|---|
| `make list-tests` | Find available suites and their profiles. [Test layout](tests/README.md) |
| `make test-host` | Run headless host checks without a guest |
| `make test` | Host checks and PC serial boots. [Logs and debugging](docs/guides/lab.md) |
| `make test-system` | Two terminals, an interrupted Save As, reboot and a round trip between Virtio and NVMe |
| `make test-floating`, `make test-window-controls`, `make test-tasks` | Overlap and resize, keyboard controls, switching and recovery on the paired desktop |
| `make test-start-menu`, `make test-window-scene` | Shutdown from the menu and an installed window beside two terminals |
| `make test-kernel-stop` | A fatal kernel stop during a save, the host warning and the file after restart |
| `make test-mvp` | Two passes through the [graphical acceptance test](docs/manual/18-roadmap-and-limits.md#185-acceptance-test) on disposable disks |
| `make mvp-image` | Build a new distributable kit at `build/zosimos-mvp.zip` |
| `make clean` | Remove `build/` and keep the default persistent workspaces |

## License

Zosimos is available under [MPL-2.0](LICENSE). The code that applications build in, the [examples](examples) and the samples in the manual and guides are available under [MIT](LICENSES/MIT.txt) or [Apache-2.0](LICENSES/Apache-2.0.txt), whichever you choose, so you can license your own application however you like. [Licensing](LICENSING.md) lists the terms for each file and the third-party notices to include.
