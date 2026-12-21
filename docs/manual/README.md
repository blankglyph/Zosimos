# The Zosimos manual

This manual describes how the Zosimos operating system is designed and how the current prototype works, from firmware to the shell prompt. It is written for three readers:

- **Contributors** who need to change the kernel, init or a service and must know which invariants to preserve.
- **Application developers** who want to write a native program and need to know what the runtime, the launcher and the services do for them.
- **Reviewers** who want to understand what is implemented, what is only tested in a diagnostic image and what is still a design.

The manual describes **native ABI 22** and the [v0.1.0](https://github.com/blankglyph/Zosimos/releases/tag/v0.1.0) release. The [graphical walkthrough](../guides/getting-started.md) covers both the published kit and a source build. Where this manual and the code disagree, the code is right. Where this manual and the [decision records](../design/decisions.md) disagree about a design rule, the decision records are right. Please report or fix the discrepancy.

## How to read it

| If you want to… | Start with |
|---|---|
| Understand what Zosimos is and what runs today | [1 · Introduction](01-introduction.md) |
| Build and boot it | [2 · Building and running](02-build-and-run.md) |
| Follow the machine from power-on to the first process | [3 · Boot](03-boot.md), then [4 · Memory](04-memory.md) and [5 · Tasks](05-tasks-scheduling-interrupts.md) |
| Learn what a capability is and use one | [Hands-on guide](../guides/capabilities.md), then [6 · Capabilities and IPC](06-capabilities-and-ipc.md) |
| Look up a kernel operation and its required authority | [7 · System calls](07-system-call-reference.md) |
| Write a program | [8 · Native runtime and applications](08-native-runtime-and-apps.md) |
| Understand the system services | [9 · Init](09-init-and-supervision.md), [10 · Devices](10-devices-and-drivers.md), [11 · Graphics](11-graphics-and-display.md), [12 · Terminal](12-terminal-and-input.md), [14 · Storage](14-storage.md) |
| Use the shell | [13 · Shell and commands](13-shell-and-commands.md) |
| Assess isolation | [15 · Security model](15-security-model.md) |
| Run or extend the tests | [16 · Testing](16-testing.md) |
| See every decision and the roadmap | [17 · Design decisions](17-design-decisions.md) and [18 · Roadmap and limits](18-roadmap-and-limits.md) |
| Look up a number, method or label | [Appendix A · Reference tables](appendix-a-reference-tables.md) and the [Glossary](glossary.md) |

## Chapters

1. [Introduction](01-introduction.md) — goals, principles, current status and a map of the system and the repository.
2. [Building and running](02-build-and-run.md) — toolchain, build pipeline, boot images, QEMU profiles and debugging.
3. [Boot](03-boot.md) — the UEFI loader, the boot handoff, CPU setup, timers and the first user task.
4. [Memory](04-memory.md) — physical frames, the kernel map, per-task address spaces, the private buffer page and teardown.
5. [Tasks, scheduling and interrupts](05-tasks-scheduling-interrupts.md) — task records, states, construction, the scheduler, traps, faults and completion.
6. [Capabilities and IPC](06-capabilities-and-ipc.md) — handles, endpoints, synchronous calls, delegation, revocation, readiness and startup grants.
7. [System call reference](07-system-call-reference.md) — the 42 standard calls, their authority checks and error codes.
8. [Native runtime and applications](08-native-runtime-and-apps.md) — program anatomy, the `os:native` library, launching, I/O, services and the developer workflow.
9. [Init and supervision](09-init-and-supervision.md) — boot roles, the launch protocol, the application index, shell supervision and recovery.
10. [Devices and drivers](10-devices-and-drivers.md) — device grants, PCI checks, DMA, interrupts and every user-space driver.
11. [Graphics and display](11-graphics-and-display.md) — the display protocol and service, console mirroring, the compositor and the graphics direction.
12. [Terminal and input](12-terminal-and-input.md) — terminal sessions and views, the text model, the terminal protocol, snapshots, the keyboard path and recovery.
13. [Shell and commands](13-shell-and-commands.md) — line editing, quoting, commands, paths, workspaces and the file utility.
14. [Storage](14-storage.md) — the namespace, providers, the storage protocol, the v1 disk format, durability, placement and the v2 design.
15. [Security model](15-security-model.md) — trusted base, authority flow, enforced boundaries and known gaps.
16. [Testing](16-testing.md) — host tests, QEMU scenarios, test-only builds and how to add tests.
17. [Design decisions](17-design-decisions.md) — every accepted decision with its implementation status.
18. [Roadmap and limits](18-roadmap-and-limits.md) — the v0.1.0 scope, the acceptance test, known issues and fixed limits.

Appendices: [A · Reference tables](appendix-a-reference-tables.md) · [Glossary](glossary.md)

## Conventions

**Status labels.** Each feature description carries one of these labels when its status is not obvious.

| Label | Meaning |
|---|---|
| **Implemented** | Runs in the indicated release or development configuration and has regression coverage. See the [image table](02-build-and-run.md#25-images-and-how-to-run-them). |
| **Diagnostic** | Runs only in a separate test or diagnostic image. It is evidence for a design, not a supported feature. |
| **Accepted design** | Selected in a decision record. Not implemented, or only partly. |
| **Open** | Not decided. |

**Names.** `rt` is the conventional import name of the native runtime package `os:native`. `fs` is `os:storage`. `abi` is `os:abi`. A *method* is the 64-bit operation number stored in an endpoint. Syscall names are written in capitals without the `SYS_` prefix, for example CALL or WAIT_ANY. Hexadecimal addresses use underscores in code and none in prose.

**Numbers.** A KiB is 1,024 bytes and a MiB is 1,048,576 bytes. Return codes are signed machine words. Zero or a positive value means success, a negative value is an error code from [Appendix A](appendix-a-reference-tables.md#status-codes).

**Links.** Source links open the relevant file or highlight a specific declaration or example. The existing [function walkthroughs](../code/README.md) and [ABI reference](../code/abi.md) go deeper into individual procedures.

## Relationship to the other documents

| Document set | Role |
|---|---|
| This manual | One coherent description of the whole system, organized by subsystem. |
| [design/decisions.md](../design/decisions.md) and [design/hardware-profiles.md](../design/hardware-profiles.md) | The authoritative record of accepted design rules and their rationale. |
| [code/](../code/README.md) | Procedure-level walkthroughs and the ABI 22 reference. |
| [guides/](../guides/architecture.md) | Shorter tutorials: one command's journey, boot and memory, storage use, the lab. |
