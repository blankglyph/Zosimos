# 1 · Introduction

Zosimos is an experimental operating system for 64-bit x86 machines. Its first release runs a keyboard-driven desktop in QEMU. The current paired Q35 build adds [floating windows and pointer input](../guides/desktop.md). The system starts with its own UEFI loader and is written in [Odin](https://odin-lang.org/) with assembly for low-level operations. Its symbol is ☿ (Mercury). The shell prompt is `zosimos>`.

A **microkernel** keeps a small set of operations in the privileged part of the system. In Zosimos these include changing memory mappings, scheduling tasks and checking permissions. The launcher, filesystems, terminal and device drivers run as separate programs in user space. They communicate by sending messages through the kernel.

That division matters when something stops. If a terminal window fails, another view can redraw the text held by the surviving session. If the session itself fails, its private draft can be lost. And if the first process, `init`, fails, the kernel halts. [Supervision](09-init-and-supervision.md) describes who can restart each process and which state survives. On the paired desktop the host launcher [warns about a fatal stop](03-boot.md#310-interrupt-controllers-and-timers) because the stopped guest cannot.

[Running the graphical system](../guides/getting-started.md) · [Supported profiles](02-build-and-run.md#25-images-and-how-to-run-them) · [Roadmap and limits](18-roadmap-and-limits.md)

## 1.1 What you can do today

| Activity | Where it works | Status |
|---|---|---|
| Boot from the custom UEFI loader to a shell | QEMU PC and Q35 | Implemented |
| Type commands, edit the line, run `echo` as a separate process | Serial terminal (PC) and graphical grid terminal (Q35) | Implemented |
| Recover from a crashing shell (three automatic replacements per terminal, manual retry on the grid) | Both | Implemented |
| [Close, reopen or replace a view](12-terminal-and-input.md#keymap-and-shortcuts) without losing the unfinished command | Q35 grid | Implemented |
| Navigate collections, create directories, read, write, copy, move and edit documents | Serial and graphical shells, with RAM or disk storage | Implemented |
| Save documents durably and [check uncertain saves](14-storage.md#147-lost-replies-and-commit-tokens) | Q35 grid on Virtio block storage, serial storage on Virtio, SATA or NVMe | Implemented |
| Open a workspace shell limited to selected directories | Both | Implemented |
| [Two supervised grid shells](12-terminal-and-input.md#122-wiring-on-the-normal-graphical-boot) with Ctrl+Enter and Ctrl+] | Q35 grid | Implemented |
| Move, resize, overlap and switch between two terminals. Retrieve minimized windows from the task strip. | Paired Q35 with [floating windows](../guides/desktop.md) | Implemented |
| Open [one installed window application](../guides/local-applications.md#open-field-beside-two-terminals) beside two terminals and give it one selected file | Persistent paired Q35 with enough memory | Implemented with an example application |
| Click to focus and scroll through earlier output with the live prompt still visible | Paired Q35 with the Vulkan or Zosimos GTK presenter | Implemented |
| Two terminal sessions (grid and flowing text), view detachment, UTF-8 output | Q35 terminal diagnostic image | Diagnostic |
| [Recover both terminals after compositor or input failure](12-terminal-and-input.md#128-recovery) | Q35 grid with faults injected in a test image | Implemented |
| [Paired Virtio-GPU 2D display](11-graphics-and-display.md#paired-scanout) | Q35 release guest with Vulkan or GTK on the host | Implemented |
| HarfBuzz text shaping in the terminal view | Optional shaped-terminal image | Diagnostic |
| [Exclusive keyboard delivery](../../tools/test_grid.py#L3031) with two line editors | Q35 routing diagnostic | Diagnostic |
| [Personal installation, execution and uninstall](../guides/local-applications.md#uninstall-a-personal-app) | Persistent Q35 grid | Implemented |
| [Shutdown and reboot](../design/decisions.md#078--require-a-live-storage-barrier-before-guest-power-changes) | Main graphical shells on Q35. The [Start menu](../guides/desktop.md) can also shut down the floating desktop. | Implemented |

## 1.2 Goals

The [project policy](../design/decisions.md#project-policy) sets the direction:

- **Design for the intended operating system from the outset.** Each decision is compared against the long-term system, a multicore desktop on modern hardware, not just the current prototype.
- **Limit implementation to the current milestone.** A prototype limit, such as 32 tasks or one CPU, is recorded as a limit, not mistaken for a permanent rule.
- **Put the end user first** while preserving correctness, isolation, security and data integrity. Consider responsiveness and resource use from the outset. Apply the [design priorities](../design/decisions.md#design-priorities) to all [nine stakeholder groups](../design/decisions.md#stakeholders) in every subsystem.
- **Kernel mechanisms only where privilege is required.** The kernel enforces memory protection, scheduling, authority and device ownership. Everything else is policy in user space.
- **Small dependencies.** A convention earns its place through compiler support, interoperability or a concrete use case. Native resources are defined by operations and explicit grants. A file interface or a networked display model is never a prerequisite for an unrelated service.
- **Foreign compatibility stays optional and isolated.** Any future Linux, POSIX or Windows support must run in a separate environment and must not shape native boot, storage or desktop design.

### Application developer experience

Every design decision is also reviewed from the perspective of an independent [native application developer](../design/decisions.md#application-developer-experience):

1. Can a developer build, run, test, debug and update the application without changing OS source or rebuilding the boot image?
2. What must application code know about IPC, buffer lifetimes, grant delivery and service restarts? Work that every application would repeat belongs in a shared library, the runtime or a service, while keeping authority explicit.
3. Can the application stay responsive, explain denied access and preserve the user's work when a service stalls or disappears?

Today a developer can [build, install, run, update and remove a personal application](../guides/local-applications.md) without changing the boot image. The persistent grid launches a [verified private copy](../code/storage.md#installed-command-selection) from the home volume. Installed commands receive output access only. An [installed window application](08-native-runtime-and-apps.md#installed-window-applications) receives one window connection and can use a file the user selects for it.

## 1.3 Design in one page

A **mechanism** is an operation the system provides. **Policy** decides when to use it. For example, the kernel can create an empty task and enforce its memory permissions. Init decides which executable belongs in that task and which services it can reach. The prototype also fixes some policies in the kernel, including the number of task slots and the response to an essential task’s exit.

| The kernel provides | User space decides |
|---|---|
| Page tables, allocation at launch and separate write and execute permissions | Which program images to load, at what addresses, with which grants |
| Saved register state and round-robin preemptive scheduling | Which child to wait for and what to do when it ends |
| Task-local capability tables, endpoint checks and message copies | What each method number means and how a service answers |
| Device grants, port access, DMA pages and interrupt routing | How to drive each device |
| Task lifetime, fault capture and completion records | Restart and recovery policy |
| A minimal diagnostic serial writer for boot and fatal errors | All ordinary terminal traffic |

Key properties of the design:

- **No ambient authority.** A [capability](../guides/capabilities.md) gives a program permission to use a particular resource in specific ways. For example, `echo` can print without being able to read keys. Each task has a 32-slot capability table. Its launcher names startup grants on a read-only page. A file path alone grants no access.
- **Bounded IPC.** A client can CALL an endpoint and wait for the reply or SUBMIT a [waitable request](06-capabilities-and-ipc.md#614-waitable-operations) and continue other work. The kernel delivers a message with up to 512 payload bytes. The endpoint determines whether a successful reply returns a value or a handle.
- **Readiness.** When the serial input queue is empty, the console returns WOULD_BLOCK. The reader can wait with WAIT_ANY while the console serves writers. A client making a synchronous call can still stall if its server never replies.
- **Delegation with ancestry.** Every copied endpoint remembers its source. A grantor can revoke one branch or watch for the last copy to disappear.
- **Generations on handles.** A handle includes a generation, so a recycled slot never gives an old handle new authority.
- **Recovery is observable.** A fault in an ordinary command ends that task. Its waiter can collect the fault details. Pending calls to a lost peer return CLOSED. Init can replace a failed shell within its [restart budget](09-init-and-supervision.md#99-shell-supervision).
- **Init is the root of process creation.** Only init can create tasks. It resolves boot commands through a validated index and uses a [private loader](../code/storage.md#installed-command-selection) for installed programs. It distributes grants and supervises essential services.

## 1.4 The running system

The diagram shows the main processes and grants on two boot paths. The graphical path shows one of the two terminal sessions. Arrows point from clients to services. The [paired source build](02-build-and-run.md#25-images-and-how-to-run-them) uses a persistent disk and a separate provider for temporary files.

```mermaid
flowchart TB
    subgraph K["Kernel (ring 0)"]
        direction LR
        KM["memory and tasks"]
        KC["capabilities and IPC"]
        KD["devices and interrupts"]
    end
    subgraph Serial["Serial boot (QEMU PC, make run)"]
        I1["init<br/>launcher and supervisor"]
        C1["console<br/>COM1 driver"]
        S1["shell"]
        F1["filesystem ×2<br/>RAM providers"]
        E1["echo, files, workspace<br/>one process per command"]
        S1 -- "READ / WRITE" --> C1
        S1 -- "LAUNCH, RESOLVE" --> I1
        S1 -- "collection sessions" --> F1
        E1 -- "WRITE (delegated)" --> C1
    end
    subgraph Grid["Graphical boot (QEMU Q35, make run-mvp)"]
        I2["init"]
        D2["display<br/>paired Virtio-GPU 2D"]
        KB["keyboard<br/>virtio-input driver"]
        PT["optional tablet driver"]
        RW["floating desktop renderer"]
        DS["desktop supervisor"]
        CO["compositor (scene)"]
        TS["terminal session"]
        TV["terminal view (reader)"]
        S2["shell"]
        F2["home and temporary providers"]
        F2 -- "BLOCK (home only)" --> B2["block driver"]
        INPUT["input service"] -- "KEY_EVENT, KEY_RESET" --> KB
        INPUT -- "POINTER_READ" --> PT
        DS -- "window actions" --> CO
        CO -- "INPUT_FOCUS" --> INPUT
        DS -- "INPUT_ACTION" --> INPUT
        TS -- "INPUT_READ, INPUT_STATUS" --> INPUT
        TV -- "PAINT" --> CO
        CO -- "COMPOSE" --> RW
        RW -- "STAGE_PIXELS" --> D2
        CO -- "PRESENT" --> D2
        TV -- "SCREEN_READ" --> TS
        S2 -- "READ / WRITE / LINE_EDIT" --> TS
        S2 -- "command tickets, launch, collection lookup" --> I2
        S2 --> F2
    end
```

On a **serial boot** the console service owns COM1, and the shell talks to it. On the **graphical boot** COM1 is not used by user space. A terminal session holds the shell's text, a view renders snapshots of it into a window, the compositor publishes the window to the display service, and the session reads translated keys from the input service. The compositor selects the target and the desktop receives named actions. On the [floating path](../code/desktop.md), a separate renderer combines retained images. Only the compositor can switch the display to the staged image. If the larger buffers cannot be reserved, the paired guest can start with fixed-size terminals. The paired VM has no serial fallback. If the screen stays blank, check the [host launcher’s startup report](../guides/getting-started.md#if-the-desktop-never-appears). See [Init and supervision](09-init-and-supervision.md#94-boot-sequence).

## 1.5 Repository map

| Path | Contents |
|---|---|
| [`loader/`](../../loader/) | UEFI application: reads the kernel and boot bundle, validates ELF images, collects ACPI and display metadata, exits boot services. |
| [`kernel/`](../../kernel/) | The microkernel: [memory](../../kernel/memory.odin), [tasks and traps](../../kernel/task.odin), [syscalls](../../kernel/syscall.odin), [capabilities](../../kernel/capability.odin), [readiness](../../kernel/events.odin), [timers](../../kernel/clock.odin), [devices](../../kernel/device.odin), [display](../../kernel/display.odin) and [Virtio-GPU](../../kernel/virtio_gpu.odin) grants. Host tests sit beside the sources. |
| [`arch/x86_64/`](../../arch/x86_64/) | NASM: kernel entry, GDT/IDT/TSS setup, trap entry and resume, port and PCI access, the user syscall stub, and the kernel and user linker scripts. |
| [`shared/abi/`](../../shared/abi/) | The binary contract between loader, kernel and programs: addresses, records, syscall numbers, status codes. |
| [`shared/image/`](../../shared/image/) | The restricted ELF and ustar readers used by the loader and init. |
| [`shared/native/`](../../shared/native/) | The native runtime library (`rt`) used by every program. |
| [`shared/protocol/`](../../shared/protocol/) | User-space protocols: grant labels, method numbers, the launch encoding, terminal, display and keyboard messages. |
| [`shared/application/`](../../shared/application/) | Package format, requested grants and checks on a selected document. |
| [`shared/drivers/`](../../shared/drivers/) | Driver matching, resource requirements and coordinator state. |
| [`shared/render/`](../../shared/render/), [`shared/tiling/`](../../shared/tiling/), [`shared/gesture/`](../../shared/gesture/) | Rendering, window layout and input policies, including diagnostics for the planned desktop. |
| [`shared/catalog/`](../../shared/catalog/) | The boot application index. |
| [`shared/storage/`](../../shared/storage/), [`shared/store/`](../../shared/store/), [`shared/store_v2/`](../../shared/store_v2/) | Storage wire protocol and client helpers, the v1 volume engine, and the v2 record codec. |
| [`shared/terminal/`](../../shared/terminal/) | Terminal text model, session logic, snapshot transfer, CPU renderer and flowing layout. |
| [`shared/shape/`](../../shared/shape/), [`shared/virtio/`](../../shared/virtio/) | The replaceable text-shaping interface, and common modern virtio PCI setup. |
| [`user/`](../../user/) | Programs: `init`, `console`, `display`, `keyboard`, `hwcoord`, `block`, `filesystem`, `shell` (also built as `workspace`), `echo`, `files`, the application workers `appcheck`, `appstage` and `appload`, the `compositor` package (built as `grid` and `grid-view`), and test programs. |
| [`examples/`](../../examples/) | [Installable commands](../guides/local-applications.md), the [Field window application](../guides/local-applications.md#open-field-beside-two-terminals) and a [host preview of window layouts](../guides/window-layout.md). |
| [`tests/`](../../tests/README.md) | Test commands and guidance on where to add a check. |
| [`tools/`](../../tools/) | Host tools: the image builder, storage provisioning and volume tools, test harnesses, font and shaping helpers. |
| [`docs/`](../README.md) | This manual, design decisions, code walkthroughs and guides. |

## 1.6 Language and conventions in the code

Guest Odin code is compiled freestanding: there is no hosted runtime, a nil default allocator with an [optional application heap](../guides/local-applications.md#using-the-odin-heap), no thread-local storage and no reflection. Application entry uses the C calling convention. Initialize the context before calling ordinary Odin procedures. Bounds checks stay enabled. State lives in fixed arrays, explicit frames or static variables. The loader targets the Win64 freestanding ABI that UEFI requires, while the kernel and programs target System V. See [Building and running](02-build-and-run.md#22-compiler-and-linker-configuration) for the exact flags.

The source favours short procedures that validate a whole request before changing anything. A recurring pattern in services is: copy the incoming message, check every field, stage the change, then commit it in one step and reply.
