# Zosimos design by topic

This section documents the design of Zosimos by what an operating system does, from the kernel up to the user. Each topic has its own page explaining how the area works in general, how it works in Zosimos, the decisions behind it and what is still missing. Many topics are incomplete or not started because Zosimos is still an experimental prototype.

The [decision records](../decisions.md) and [hardware profiles](../hardware-profiles.md) are authoritative. These pages explain and link to them. If a page disagrees with a record, the record is right. For the same decisions listed by number, see the [decision index](../../manual/17-design-decisions.md).

Implementation notes describe the current source, which uses native ABI 22. The [published v0.1.0 kit](https://github.com/blankglyph/Zosimos/releases/tag/v0.1.0) predates some of the [device selection](b-hardware/10-device-discovery-and-drivers.md) and [storage checks](c-data/13-storage-stack.md). The [roadmap](../../manual/18-roadmap-and-limits.md) distinguishes release behavior, work in progress and design goals.

## How the pages are organized

Topics fall into seven lettered groups. Each group is a folder with its own index page. Topic numbers run from 1 to 41 across all groups and stay fixed, so "topic 14" always means file systems. A new topic takes the next free number, so numbers within a group can skip.

```text
topics/
├── README.md                 this index
├── a-kernel-core/            topics 1–9
├── b-hardware/               topics 10–12 and 39–41
├── c-data/                   topics 13–15
├── d-security/               topics 16–21
├── e-programs/               topics 22–25
├── f-user-facing/            topics 26–31
├── g-lifecycle/              topics 32–38
└── cross-cutting.md          qualities that apply to every topic
```

### How the groups fit together

Each group builds on the ones below it. Lifecycle and the cross-cutting qualities reach every layer.

```mermaid
flowchart BT
    B["B · Hardware<br/>devices, DMA, power"]
    A["A · Kernel core<br/>boot, tasks, memory, IPC, time"]
    C["C · Data<br/>storage, file systems, networking"]
    D["D · Security and isolation<br/>who may do what"]
    E["E · Running programs<br/>loading, ABI, app platform, limits"]
    F["F · User-facing<br/>terminal, graphics, input, audio"]
    G["G · Lifecycle and operations<br/>supervision, install, debug, recovery"]
    B --> A
    A --> C
    A --> D
    A --> E
    C --> E
    D --> E
    E --> F
    G -.-> A
    G -.-> C
    G -.-> E
    G -.-> F
```

## Status labels

| Label | Meaning |
|---|---|
| **Implemented** | Runs in the normal QEMU image and has regression tests. Prototype limits still apply. |
| **Partial** | Work in progress. Some accepted rules run and others are still open. |
| **Diagnostic** | Runs only in a separate test image or host tool. |
| **Accepted design** | A decision record selects the rule, but nothing implements it yet. |
| **Tentative** | A working direction is under consideration. Nothing implements it yet. |
| **Not started** | No decision record and no implementation. Other records may already set boundaries for it. |

The guest runs on the diagnostic x86-64 QEMU machines with one active CPU ([ADR 002](../decisions.md#002--one-reproducible-machine-shape)). No topic is qualified on physical hardware.

## Where things stand

Most topics are partly built. Topic 30 counts as Partial here because its text design is partly in place even though accessibility has not started.

```mermaid
%%{init: {"themeVariables": {"pie1": "#ffca28", "pie2": "#eeeeee", "pie3": "#66bb6a", "pie4": "#64b5f6", "pie5": "#ceaff5", "pieSectionTextColor": "#000000", "pieStrokeColor": "#555555"}}}%%
pie showData
    title Topics by status
    "Implemented" : 5
    "Partial" : 27
    "Accepted design" : 1
    "Not started" : 7
    "Tentative" : 1
```

The map below colors every topic by status. Each box also names its status, so the map reads the same without color.

```mermaid
flowchart TB
    subgraph GG["G · Lifecycle"]
        direction TB
        t32["32 · Service management<br/>Partial"]:::part ~~~ t33["33 · Configuration<br/>Not started"]:::none ~~~ t34["34 · Installation and updates<br/>Partial"]:::part ~~~ t35["35 · Logging and debugging<br/>Partial"]:::part ~~~ t36["36 · Reliability<br/>Partial"]:::part ~~~ t37["37 · Virtualization<br/>Not started"]:::none ~~~ t38["38 · Portability<br/>Partial"]:::part
    end
    subgraph GF["F · User-facing"]
        direction TB
        t26["26 · Terminal and shell<br/>Implemented"]:::impl ~~~ t27["27 · Graphics<br/>Partial"]:::part ~~~ t28["28 · Input<br/>Partial"]:::part ~~~ t29["29 · Audio<br/>Tentative"]:::tent ~~~ t30["30 · Accessibility and i18n<br/>Not started · Partial"]:::part ~~~ t31["31 · Sessions<br/>Not started"]:::none
    end
    subgraph GE["E · Running programs"]
        direction TB
        t22["22 · Program loading<br/>Implemented"]:::impl ~~~ t23["23 · Libraries and ABI<br/>Partial"]:::part ~~~ t24["24 · App platform<br/>Partial"]:::part ~~~ t25["25 · Resource limits<br/>Partial"]:::part
    end
    subgraph GD["D · Security"]
        direction TB
        t16["16 · Identity<br/>Not started"]:::none ~~~ t17["17 · Access control<br/>Implemented"]:::impl ~~~ t18["18 · Sandboxing<br/>Partial"]:::part ~~~ t19["19 · Exploit mitigations<br/>Partial"]:::part ~~~ t20["20 · Trusted boot<br/>Not started"]:::none ~~~ t21["21 · Auditing<br/>Not started"]:::none
    end
    subgraph GC["C · Data"]
        direction TB
        t13["13 · Storage stack<br/>Partial"]:::part ~~~ t14["14 · File systems<br/>Partial"]:::part ~~~ t15["15 · Networking<br/>Not started"]:::none
    end
    subgraph GB["B · Hardware"]
        direction TB
        t10["10 · Devices and drivers<br/>Partial"]:::part ~~~ t11["11 · DMA and IOMMU<br/>Accepted design"]:::acc ~~~ t12["12 · Power and thermal<br/>Partial"]:::part ~~~ t39["39 · Firmware and tables<br/>Partial"]:::part ~~~ t40["40 · Processor features<br/>Partial"]:::part ~~~ t41["41 · Hardware errors<br/>Partial"]:::part
    end
    subgraph GA["A · Kernel core"]
        direction TB
        t1["1 · Kernel architecture<br/>Implemented"]:::impl ~~~ t2["2 · Boot and startup<br/>Partial"]:::part ~~~ t3["3 · Interrupts and system calls<br/>Partial"]:::part ~~~ t4["4 · Processes and threads<br/>Partial"]:::part ~~~ t5["5 · CPU scheduling<br/>Partial"]:::part ~~~ t6["6 · Memory management<br/>Partial"]:::part ~~~ t7["7 · IPC<br/>Implemented"]:::impl ~~~ t8["8 · Synchronization<br/>Partial"]:::part ~~~ t9["9 · Time<br/>Partial"]:::part
    end
    classDef impl fill:#66bb6a,color:#000000,stroke:#2e7d32
    classDef part fill:#ffca28,color:#000000,stroke:#c79100
    classDef acc fill:#64b5f6,color:#000000,stroke:#1565c0
    classDef tent fill:#ceaff5,color:#000000,stroke:#69439a
    classDef none fill:#eeeeee,color:#000000,stroke:#757575,stroke-dasharray:4 3
```

## Topics

| # | Topic | Status | In brief |
|---|---|---|---|
| | **[A · Kernel core](a-kernel-core/README.md)** | | |
| 1 | [Kernel architecture](a-kernel-core/01-kernel-architecture.md) | Implemented | Capability microkernel. Only privileged mechanisms in the kernel. |
| 2 | [Boot and startup](a-kernel-core/02-boot-and-startup.md) | Partial | UEFI loader, init and guest power controls work on Q35. |
| 3 | [Interrupts, exceptions and system calls](a-kernel-core/03-interrupts-exceptions-and-system-calls.md) | Partial | `int 0x80` system calls on one CPU. No SYSCALL path, x2APIC or interrupt remapping. |
| 4 | [Processes and threads](a-kernel-core/04-processes-and-threads.md) | Partial | 32 single-threaded tasks. No multithreading or background jobs. |
| 5 | [CPU scheduling](a-kernel-core/05-cpu-scheduling.md) | Partial | Equal-priority round robin with careful accounting. No priorities or multicore. |
| 6 | [Memory management](a-kernel-core/06-memory-management.md) | Partial | Eager private address spaces with W^X. Private growth and an optional Odin heap. No disk paging. |
| 7 | [Inter-process communication](a-kernel-core/07-inter-process-communication.md) | Implemented | Synchronous calls, readiness and revocable delegation. Async submission limited. |
| 8 | [Synchronization and concurrency](a-kernel-core/08-synchronization-and-concurrency.md) | Partial | Single CPU masks interrupts. Multicore locking rules accepted, not built. |
| 9 | [Time](a-kernel-core/09-time.md) | Partial | Monotonic clock and absolute deadlines. No wall-clock time. |
| | **[B · Hardware](b-hardware/README.md)** | | |
| 10 | [Device discovery and drivers](b-hardware/10-device-discovery-and-drivers.md) | Partial | PCI inventory, trusted boot claim, diagnostic driver matching, staged device activation and local Virtio recovery checks. |
| 11 | [DMA and IOMMU](b-hardware/11-dma-and-iommu.md) | Accepted design | IOMMU isolation required by the target. Drivers fully trusted today. |
| 12 | [Power and thermal](b-hardware/12-power-and-thermal.md) | Partial | Q35 guest power-off, reset and idle halt. No sleep, battery or thermal handling. |
| 39 | [Firmware and platform tables](b-hardware/39-firmware-and-platform-tables.md) | Partial | Static ACPI tables read at boot. No ACPI bytecode, microcode or device firmware. |
| 40 | [Processor features and topology](b-hardware/40-processor-features-and-topology.md) | Partial | Required features accepted. Only NX is checked and one CPU runs. |
| 41 | [Hardware errors and device health](b-hardware/41-hardware-errors-and-device-health.md) | Partial | Direct returns for spurious vectors 39 and 255. Wider attribution and recovery remain open. |
| | **[C · Data](c-data/README.md)** | | |
| 13 | [Storage stack](c-data/13-storage-stack.md) | Partial | Bounded Virtio, AHCI and NVMe requests with placement policy. Separate boot and data images, no GPT. |
| 14 | [File systems](c-data/14-file-systems.md) | Partial | Crash-safe v1 in user-space providers. v2 is design and host codec only. |
| 15 | [Networking](c-data/15-networking.md) | Not started | Nothing yet. |
| | **[D · Security and isolation](d-security/README.md)** | | |
| 16 | [Identity and authentication](d-security/16-identity-and-authentication.md) | Not started | One local user, no login. |
| 17 | [Access control](d-security/17-access-control.md) | Implemented | Capabilities only. Names and paths confer nothing. |
| 18 | [Sandboxing and app isolation](d-security/18-sandboxing-and-app-isolation.md) | Partial | Every process confined to its grants. Per-app profiles are design only. |
| 19 | [Exploit mitigations](d-security/19-exploit-mitigations.md) | Partial | NX, WP, W^X and guard pages. No SMEP, SMAP or randomization. |
| 20 | [Trusted boot and integrity](d-security/20-trusted-boot-and-integrity.md) | Not started | No authenticated boot or publisher signing. |
| 21 | [Auditing](d-security/21-auditing.md) | Not started | Nothing yet. |
| | **[E · Running programs](e-programs/README.md)** | | |
| 22 | [Program loading](e-programs/22-program-loading.md) | Implemented | Validated static ELF. No dynamic linking. |
| 23 | [System libraries and ABI](e-programs/23-system-libraries-and-abi.md) | Partial | Odin runtime on ABI 22. Unstable by policy, optional application heap. |
| 24 | [Application platform](e-programs/24-application-platform.md) | Partial | Terminal document actions and an experimental window API. Notepad uses optional immediate-mode controls. |
| 25 | [Resource limits and accounting](e-programs/25-resource-limits-and-accounting.md) | Partial | Recovery and foreground reservations. No general quotas. |
| | **[F · User-facing](f-user-facing/README.md)** | | |
| 26 | [Console, terminal and shell](f-user-facing/26-console-terminal-and-shell.md) | Implemented | Two supervised terminals with scrollback and session-controlled resizing on the paired desktop. |
| 27 | [Graphics stack](f-user-facing/27-graphics-stack.md) | Partial | Two floating terminals and one installed application window with a task strip, confirmed focus and layout recovery on paired Q35. Fixed fallback. No guest GPU acceleration. |
| 28 | [Input](f-user-facing/28-input.md) | Partial | Paired Q35 terminals support US typing, click to focus, wheel scrolling and a draggable scroll bar. |
| 29 | [Audio](f-user-facing/29-audio.md) | Tentative | [Topic guide](f-user-facing/29-audio.md#topic-guide) covers playback, capture, hardware, MIDI, production and latency. Nothing runs yet. |
| 30 | [Accessibility and internationalization](f-user-facing/30-accessibility-and-internationalization.md) | Not started · Partial | No accessibility. Unicode text designed, ASCII in use. |
| 31 | [Sessions and multi-user](f-user-facing/31-sessions-and-multi-user.md) | Not started | One user, one graphical session. |
| | **[G · Lifecycle and operations](g-lifecycle/README.md)** | | |
| 32 | [Service management](g-lifecycle/32-service-management.md) | Partial | Init and desktop supervision with retry budgets. Selected stalls have deadlines. General hang detection remains open. |
| 33 | [Configuration and settings](g-lifecycle/33-configuration-and-settings.md) | Not started | No settings service. App profile rules are design only. |
| 34 | [Software installation and updates](g-lifecycle/34-software-installation-and-updates.md) | Partial | Personal file installs, approved replacement and removal work. Repositories and voluntary OS updates are design only. |
| 35 | [Logging, tracing and debugging](g-lifecycle/35-logging-tracing-and-debugging.md) | Partial | Serial diagnostics, fault records, host GDB. No system log. |
| 36 | [Reliability and recovery](g-lifecycle/36-reliability-and-recovery.md) | Partial | Bounded graphical recovery under resource pressure. General hang detection and system repair remain open. |
| 37 | [Virtualization and compatibility](g-lifecycle/37-virtualization-and-compatibility.md) | Not started | Optional isolated environments required. Mechanism undecided. |
| 38 | [Portability](g-lifecycle/38-portability.md) | Partial | Multi-architecture design. x86-64 only. |
| | **[Cross-cutting qualities](cross-cutting.md)** | | User experience, guarantees, performance, resource use and developer experience. |

## Writing a topic page

Follow the [decision lookup and maintenance procedure](../../../CONTRIBUTING.md). Add the new topic to the directory and [map existing decisions and source paths](../coverage.md). Run `make index-decisions` to generate the final section. Keep explanatory links in the body. The generated list also includes rules from other areas that affect this one.

Every topic page uses the same outline so readers know where to look and pages can grow without losing shape.

| Section | What belongs there |
|---|---|
| Title and breadcrumb | `# N · Topic`, then links to this index, the group index and the previous and next topics. |
| Status | One label from the table above and one sentence on what works and what does not. |
| **Overview** | What this area means in any operating system, for a reader new to it, and how Zosimos approaches it differently. |
| **How it works** | How the Zosimos mechanism works today: components, data flow, walkthroughs and worked examples. For a topic that has not started, say "Nothing runs yet" and list the open questions under *What a design must decide*. |
| **Design decisions** | One row per decision record or hardware choice, with the rule in brief. Rationale stays in the record. |
| **Missing and open** | What is not built, not decided or not yet verified. |
| **Related topics** | Links to topics that share mechanisms or constraints. |
| **Where to look** | Source files, tests and manual sections. |

**Diagrams.** Use Mermaid code blocks, which render on GitHub and in Obsidian and diff like text. Pick the diagram type that fits what you are teaching:

| To show | Use |
|---|---|
| A request crossing processes | `sequenceDiagram` |
| A lifecycle | `stateDiagram-v2` |
| Structure, layers or a decision | `flowchart` |
| Timing, such as CPU turns or key repeat | `gantt` with `dateFormat x` and millisecond values |
| Proportions | `pie` |

Diagram conventions:

- **Name states in text.** A box that shows a status also names it, so the diagram reads the same without color.
- **Shared palette.** Implemented `#66bb6a`, Partial `#ffca28`, Accepted design `#64b5f6`, Tentative `#ceaff5` and Not started `#eeeeee` with a dashed border. Use black text on all of them so they read in light and dark themes.
- **Say what arrows mean** when it is not obvious: who calls whom, or which way data flows.
- **Label background.** Mark general background diagrams as such, so nobody mistakes them for a Zosimos design.
- **Order side by side.** In a top-to-bottom flowchart, unconnected subgraphs render right to left in declaration order. Declare the right-hand one first.
- **Stay compatible.** Avoid syntax newer than Mermaid 10.

**As pages grow:**

- **Subsections.** Add `###` subsections under *How it works* first.
- **Subfolders.** When a topic outgrows one page, turn it into a folder named after the file, such as `c-data/14-file-systems/`. Put a `README.md` inside as the topic's front page and keep the same number.
- **Open questions.** List them as questions. Record a selection only after it is made, in a decision record, and then add it to the topic's decision table.

**Keeping pages current.** When a decision record is added or changes status, update the matching topic in the same change. Add the record to the topic's decision table, move items between *How it works* and *Missing and open* as needed, and update the status here and in the group index.

Keep these pages self-contained. Link to the manual, guides, design records, source files and test harnesses, not to local planning or research notes.
