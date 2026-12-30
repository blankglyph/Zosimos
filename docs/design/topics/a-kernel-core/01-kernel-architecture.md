# 1 · Kernel architecture

[Design by topic](../README.md) › [A · Kernel core](README.md) · Next: [2 · Boot and startup](02-boot-and-startup.md)

**Status: Implemented.** Zosimos is a capability-based microkernel. The kernel keeps only what needs privilege. Drivers, filesystems, the compositor and the shell are ordinary user processes.

## Overview

The kernel is the only code that runs with full hardware privilege. A *monolithic* kernel such as Linux puts drivers, filesystems and networking inside that privileged code. A *microkernel* keeps only the minimum there and runs everything else as separate processes that communicate through messages. Private address spaces contain ordinary driver faults. Without an IOMMU, Zosimos must still [trust DMA-capable drivers](../b-hardware/11-dma-and-iommu.md).

```mermaid
flowchart TB
    subgraph MICRO["Microkernel, as in Zosimos"]
        direction TB
        subgraph US["User mode: separate processes"]
            za["Applications"]
            zfs["File system providers"]
            zdrv["Drivers"]
            zui["Compositor and input"]
        end
        zk["Kernel mode: tasks, memory,<br/>IPC, interrupts"]
        za <-->|"messages"| zfs
        za <-->|"messages"| zui
        zfs <-->|"messages"| zdrv
        US -->|"system calls"| zk
    end
    subgraph MONO["Monolithic kernel"]
        direction TB
        ma["Applications"]
        subgraph MK["Kernel mode: one privileged program"]
            mfs["File systems"]
            mdrv["Drivers"]
            mnet["Networking"]
            mcore["Scheduler and memory"]
        end
        ma -->|"system calls"| MK
    end
```

Zosimos is also *capability-based*. A program's authority is the set of unforgeable handles it holds, not a user ID or a path it can name. The kernel checks those handles on every operation.

## How it works

**What stays in the kernel.** The kernel keeps only what a program must not be able to do for itself ([ADR 003](../../decisions.md#003--separate-mechanism-from-policy)):

| Kernel mechanism | Why it needs privilege | Who decides policy |
|---|---|---|
| Page tables and free frames | Stop a task from mapping another task's memory | Init chooses images, layout and grants |
| Saved execution state and scheduling | Interrupt a program even in an infinite loop | The shell chooses which foreground child to wait for |
| Deadline waits | Check readiness and time as a task parks or wakes | Callers choose deadlines |
| Endpoint checks and message copies | Stop a caller from impersonating a peer or forging a handle | Services define message meanings |
| Interrupts, exceptions and device grants | Establish [PCI ownership facts](../../decisions.md#131--keep-pci-ownership-checks-in-the-kernel) and enforce port access, register mappings and interrupt ownership | Services choose drivers and drivers operate their assigned devices |
| Task lifetime and exit status | Reclaim memory and invalidate references even after a fault | Init starts services and the shell reports errors |
| Diagnostic serial writer | Report boot and fatal errors when nothing else can | Ordinary output goes through user-space services |

**What runs in user space.** Init is the root process and the only one that can create tasks. It starts drivers ([block](../../../../user/block/), [keyboard](../../../../user/keyboard/main.odin), [display](../../../../user/display/main.odin)), [filesystem providers](../../../../user/filesystem/main.odin), the [input service, compositor, terminal sessions and desktop supervisor](../../../../user/compositor/) and the [shell](../../../../user/shell/main.odin). Each gets only the grants init chooses.

**One command, end to end.** Typing `echo hello` shows the split:

1. The shell parses the line and asks init's launcher endpoint to start `echo`, offering a fresh copy of its terminal output grant.
2. Init validates the request, creates the task with its Factory capability, maps the image page by page and starts it.
3. `echo` calls WRITE on the delegated endpoint. The kernel checks the handle and method, then copies the message to the terminal session.
4. The session stores the text. The view and compositor redraw it. The shell collects `echo`'s exit and withdraws the output grant.

```mermaid
sequenceDiagram
    autonumber
    participant Sh as Shell
    participant I as Init
    participant K as Kernel
    participant E as echo
    participant T as Terminal session
    Sh->>I: LAUNCH "echo hello" with a copy of the output grant
    I->>K: CREATE, MAP pages, GRANT output, START
    I-->>Sh: reply with a one-use wait handle
    E->>K: CALL WRITE "hello"
    K->>T: check the endpoint, copy the message
    T-->>E: bytes accepted
    E->>K: EXIT 0
    Sh->>K: WAIT
    K-->>Sh: exit record, code 0
    Sh->>Sh: withdraw the output grant, print a prompt
```

The kernel took part only in steps 2 and 3, and only to check authority, build an address space and copy bytes. The [architecture guide](../../../guides/architecture.md) follows this path in detail.

**Language and code.** The loader, kernel, runtime and applications are freestanding Odin with bounds checks enabled and no hosted heap. Privileged instructions sit in standalone NASM files ([ADR 001](../../decisions.md#001--own-the-kernel-and-boot-path)). The kernel never parses ELF or tar files. The loader and init turn executables into validated page descriptions first.

## Design decisions

| Record | Choice |
|---|---|
| [Project policy](../../decisions.md#project-policy) | Add kernel mechanisms only where correctness or protection requires privilege. Never simplify away an isolation check. Version internal contracts and make no backward compatibility commitment during experimentation. |
| [ADR 001](../../decisions.md#001--own-the-kernel-and-boot-path) | Build our own UEFI loader, kernel, runtime and native applications in freestanding Odin. Keep privileged instructions in standalone NASM files. |
| [ADR 003](../../decisions.md#003--separate-mechanism-from-policy) | The kernel owns page tables, scheduling, deadline waits, endpoint checks, message copies, interrupts, device grants, task lifetime and a diagnostic serial writer. |
| [ADR 007](../../decisions.md#007--keep-service-methods-in-user-space) | The kernel compares opaque 64-bit methods and reply contracts. Services decide what a method means. |
| [ADR 020](../../decisions.md#020--use-independent-filesystem-services) | Filesystem semantics stay out of the kernel. |

## Missing and open

- **Fixed kernel policy.** The number of task slots, the stack size and the response to a critical exit are still fixed in the kernel ([ADR 003](../../decisions.md#003--separate-mechanism-from-policy)).
- **Trusted base.** Several user-space components are trusted more than the long-term design intends, because drivers can reach any memory without an IOMMU ([trusted base](../../../manual/15-security-model.md#152-trusted-base)).

## Related topics

[7 · Inter-process communication](07-inter-process-communication.md) · [17 · Access control](../d-security/17-access-control.md) · [32 · Service management](../g-lifecycle/32-service-management.md)

## Where to look

- **Source.** [`kernel/`](../../../../kernel/), [`arch/x86_64/`](../../../../arch/x86_64/), native ABI 22 in [`shared/abi/abi.odin`](../../../../shared/abi/abi.odin).
- **Manual.** [Design in one page](../../../manual/01-introduction.md#13-design-in-one-page), [Security model](../../../manual/15-security-model.md).

<!-- decision-index -->
## Decision coverage

[Code, checks and obligations](../../coverage.md) · Run `python3 tools/decisions.py lookup topic:1` for the full list.

**Live**

- [001 · Own the kernel and boot path](../../decisions.md#001--own-the-kernel-and-boot-path)
- [003 · Separate mechanism from policy](../../decisions.md#003--separate-mechanism-from-policy)
- [007 · Keep service methods in user space](../../decisions.md#007--keep-service-methods-in-user-space)

**Partial**

- [020 · Use independent filesystem services](../../decisions.md#020--use-independent-filesystem-services)
- [131 · Keep PCI ownership checks in the kernel](../../decisions.md#131--keep-pci-ownership-checks-in-the-kernel)
- [150 · Separate kernel virtual addresses from boot placement](../../decisions.md#150--separate-kernel-virtual-addresses-from-boot-placement)
- [151 · Check physical ranges and live claims together](../../decisions.md#151--check-physical-ranges-and-live-claims-together)
- [153 · Map managed RAM through a sparse supervisor region](../../decisions.md#153--map-managed-ram-through-a-sparse-supervisor-region)
- [166 · Bound v0.2.0 to one desktop and an installed editor](../../decisions.md#166--bound-v020-to-one-desktop-and-an-installed-editor)
- [HW-01 · Modern hardware](../../hardware-profiles.md#accepted-choices)
- [HW-03 · Architecture](../../hardware-profiles.md#accepted-choices)

<!-- /decision-index -->
