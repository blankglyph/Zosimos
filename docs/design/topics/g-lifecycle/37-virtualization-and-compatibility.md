# 37 · Virtualization and compatibility

[Design by topic](../README.md) › [G · Lifecycle and operations](README.md) · Previous: [36 · Reliability and recovery](36-reliability-and-recovery.md) · Next: [38 · Portability](38-portability.md)

**Status: Not started.** Zosimos runs as a QEMU guest. It hosts no virtual machines, containers or compatibility layers.

## Overview

These are three related ways to run software that was not written for the host system:

- **A hypervisor** runs whole operating systems as virtual machines, each with its own kernel.
- **Containers** isolate a group of processes on a shared kernel.
- **A compatibility layer** runs another OS's programs by translating their system calls and libraries. Examples are Wine for Windows programs and WSL1 for Linux.

For a new OS, compatibility decides whether existing software can run at all. It also risks pulling foreign assumptions into native design.

This general comparison shows what each approach stacks on the hardware:

```mermaid
flowchart TB
    subgraph COMPAT["Compatibility layer"]
        direction TB
        ca["Foreign app"] --> cl["Translation layer<br/>maps foreign calls<br/>to native ones"] --> ck["Host kernel"]
    end
    subgraph CONT["Container"]
        direction TB
        ta["Apps in the container"] --> tk["Shared host kernel,<br/>isolating the group"]
    end
    subgraph VM["Virtual machine"]
        direction TB
        va["Guest apps"] --> vk["Guest kernel"] --> hv["Hypervisor"] --> hw[("Hardware")]
    end
```

## How it works

Nothing runs yet. Zosimos itself runs as a guest under QEMU with OVMF firmware ([2 · Boot and startup](../a-kernel-core/02-boot-and-startup.md)).

### What a design must decide

These questions are open. The [project policy](../../decisions.md#project-policy) states that the mechanism is undecided.

- **Mechanism.** System-call translation, a hosted VM, or something else for each foreign OS.
- **Authority.** How a foreign environment receives only the grants a native program would, and how its filesystem and display views map onto Zosimos collections and surfaces.
- **Isolation.** How a fault or compromise inside the environment stays contained.
- **Hosting.** Whether Zosimos should host virtual machines itself.

## Design decisions

No compatibility decision exists. These records already set boundaries:

| Record | Boundary already set |
|---|---|
| [Project policy](../../decisions.md#project-policy) | Keep any future Linux, POSIX and Windows support in optional, isolated environments. Native boot, applications, storage and desktop stay independent of foreign semantics. |
| [ADR 019](../../decisions.md#019--define-native-tools-by-their-actions) | Zosimos defines its own call numbers, startup record, handles and completion records. |
| [HW-13](../../hardware-profiles.md#gpu-hardware-sequence) | Evaluate Venus for virtualized Vulkan when Zosimos itself runs as a guest. |

## Missing and open

- **Everything.** A hypervisor, containers and any foreign-application environment. Optional Linux, POSIX or Windows compatibility is outside v0.1.0 ([manual 18.6](../../../manual/18-roadmap-and-limits.md#186-outside-the-release-scope)).

## Related topics

[18 · Sandboxing and app isolation](../d-security/18-sandboxing-and-app-isolation.md) · [23 · System libraries and ABI](../e-programs/23-system-libraries-and-abi.md) · [38 · Portability](38-portability.md)
