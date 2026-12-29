# Zosimos documentation

Zosimos runs the desktop, shell, file services and most device control in separate processes. The [system overview](manual/01-introduction.md#13-design-in-one-page) shows what the kernel does for them. [How a command runs](guides/architecture.md) follows the requests between them, from keyboard input to the next prompt.

## Running Zosimos

- [Graphical startup](guides/getting-started.md) covers the [published v0.1.0 kit](https://github.com/blankglyph/Zosimos/releases/tag/v0.1.0) and building the current source. Keep their workspaces separate.
- [Boot profiles](manual/02-build-and-run.md#25-images-and-how-to-run-them) identify the display, input and storage available in each configuration. The [serial shell](../README.md#serial-shell) needs no graphical window.
- [Using the floating desktop](guides/desktop.md) covers the current paired Q35 build. Learn how to move and resize a terminal, retrieve a hidden window and return to a draft after a failure.
- [Keyboard controls](guides/getting-started.md#keyboard-reference), [shell commands](manual/13-shell-and-commands.md), [files and recovery](guides/storage.md) and [local applications](guides/local-applications.md) cover everyday use.

## How the system works

The [manual](manual/README.md) describes the current source. The [topic directory](design/topics/README.md) explains the operating system concepts behind each subsystem and distinguishes running code, diagnostics and future designs. The [glossary](manual/glossary.md) defines the terminology.

| Subsystem | How it fits together | Implementation |
|---|---|---|
| Boot and memory | [From firmware to init](guides/boot-and-memory.md) | [Loader](manual/03-boot.md) · [Address spaces](manual/04-memory.md) |
| Processes | [Scheduling and interrupts](manual/05-tasks-scheduling-interrupts.md) | [Task lifecycle](code/tasks.md) · [Supervision](manual/09-init-and-supervision.md) |
| Isolation | [Capabilities](guides/capabilities.md) · [Trust boundaries](manual/15-security-model.md) | [Messages and grants](manual/06-capabilities-and-ipc.md) |
| Devices | [Driver selection and access](manual/10-devices-and-drivers.md) | [Device grants](manual/10-devices-and-drivers.md#102-device-grants) · [DMA](design/topics/b-hardware/11-dma-and-iommu.md) |
| Desktop | [Terminals and input](manual/12-terminal-and-input.md) | [Composition and display](manual/11-graphics-and-display.md) · [Floating desktop source walkthrough](code/desktop.md) · [Host layout preview](guides/window-layout.md) |
| Storage | [Collections, volumes and durability](manual/14-storage.md) | [Save and recovery](code/storage.md) · [Experimental v2 codec](code/storage-v2.md) |
| Applications | [Native runtime](manual/08-native-runtime-and-apps.md) | [System calls](manual/07-system-call-reference.md) · [ABI 22](code/abi.md) · [Migration](guides/abi-migration.md) |

## Source, design and verification

The [function index](code/README.md) connects source files to procedure descriptions and [shared layouts](code/contracts.md). The [decision index](manual/17-design-decisions.md) links to the design rules and their rationale. [Hardware profiles](design/hardware-profiles.md) and [roadmap and limits](manual/18-roadmap-and-limits.md) distinguish the tested VM from the intended platform.

See [testing](manual/16-testing.md) for what each suite checks, [debugging](guides/lab.md) for serial logs and GDB, and [contributing](../CONTRIBUTING.md) for the decision lookup and review process.
