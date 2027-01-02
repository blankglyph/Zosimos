# 6 · Memory management

[Design by topic](../README.md) › [A · Kernel core](README.md) · Previous: [5 · CPU scheduling](05-cpu-scheduling.md) · Next: [7 · Inter-process communication](07-inter-process-communication.md)

**Status: Partial.** Private address spaces with eager allocation and strong page permissions. The normal image has no demand paging, swap or general shared memory. The paired grid uses [protected CPU objects](../../../manual/04-memory.md#protected-cpu-objects) for synchronous view updates and [asynchronous output staging](../../../manual/11-graphics-and-display.md#scheduling).

## Overview

Memory management gives each program its own view of memory. Programs use *virtual* addresses, and the CPU translates them to physical RAM through *page tables* that the kernel controls. Each page carries permissions such as read, write and execute. A full OS also decides what to do when RAM runs short. It may load pages only when touched (*demand paging*), write unused pages to disk (*swap*), or let processes share pages (*shared memory*, *copy-on-write*).

## How it works

**Physical frames.** At boot, [`memory_init`](../../../../kernel/physical.odin) takes eligible conventional RAM from 1 MiB across disjoint ranges from the UEFI memory map. It puts every free 4 KiB frame on a preallocated 64-bit stack. Allocation pops a frame and zeroes it, so no task ever sees another's old data. Running out returns NO_SPACE to the operation that asked ([manual 4.1](../../../manual/04-memory.md#41-physical-memory)).

**The kernel's view.** The kernel maps admitted RAM at a checked offset across holes. These mappings are supervisor-only and non-executable, and page zero is left unmapped so null pointers fault. Every address space shares this kernel portion. When a user page is read-only, the kernel's alias of the same frame is made read-only too. With CR0.WP set, the kernel cannot be tricked into writing it ([manual 4.2](../../../manual/04-memory.md#42-the-kernels-view)).

**A task's address space.** Fixed user mappings live in the second gigabyte ([manual 4.3](../../../manual/04-memory.md#43-a-tasks-address-space)). Low addresses are at the top of this map:

```mermaid
flowchart TB
    n0["0x00000000 · null page<br/>unmapped, so null pointers fault"]:::off
    k["0x00001000 – 0x3fffffff · kernel mappings<br/>shared by every task, supervisor only"]:::kern
    img["0x40000000 · program image, up to 2,019,328 bytes<br/>read-only, read-execute or read-write"]:::user
    g["0x401ed000 · stack guard page<br/>never mapped"]:::off
    st["0x401ee000 · 64 KiB stack<br/>read-write, no execute"]:::user
    buf["0x401fe000 · private buffer page<br/>IPC messages and result records"]:::user
    su["0x401ff000 · startup page<br/>read-only arguments and grant names"]:::user
    pr["0x40400000 · private launch memory<br/>authorized roles only"]:::opt
    obj["0x41000000 · protected CPU objects<br/>authorized owners and readers"]:::opt
    dev["0x48000000 · device window<br/>drivers and filesystem providers only"]:::opt
    bun["0x50000000 · boot bundle<br/>init only, read-only"]:::opt
    dis["0x60000000 · display window<br/>display service only"]:::opt
    n0 ~~~ k ~~~ img ~~~ g ~~~ st ~~~ buf ~~~ su ~~~ pr ~~~ obj ~~~ dev ~~~ bun ~~~ dis
    classDef off fill:#eeeeee,color:#000000,stroke:#757575,stroke-dasharray:4 3
    classDef kern fill:#b39ddb,color:#000000,stroke:#5e35b1
    classDef user fill:#90caf9,color:#000000,stroke:#1565c0
    classDef opt fill:#ffe082,color:#000000,stroke:#c79100
```

Gray regions are never mapped, purple is kernel-only, blue exists in every task and yellow exists only for the roles named.

**Same addresses, different memory.** Every program runs at the same virtual addresses, each in its own address space. The page tables send the same virtual address to different physical frames, while the kernel portion is shared:

```mermaid
flowchart LR
    subgraph SH["Shell's address space"]
        s1["0x40000000<br/>shell code"]
        sk["kernel map"]
    end
    subgraph EC["echo's address space"]
        e1["0x40000000<br/>echo code"]
        ek["kernel map"]
    end
    subgraph RAM["Physical RAM"]
        f1["frame A"]
        f2["frame B"]
        kf["kernel frames"]
    end
    s1 --> f1
    e1 --> f2
    sk --> kf
    ek --> kf
```

**Building it.** Init maps each image page through the kernel with validated permissions: read-only, read-execute or read-write, never writable and executable. All memory is allocated when the task is built. Nothing is loaded later on a fault. An address space needs four page-table frames, plus more for private memory or device mappings. On exit or abort every frame is released.

```mermaid
stateDiagram-v2
    [*] --> Free: boot adds eligible conventional RAM
    Free --> InUse: alloc pops a frame and zeroes it
    InUse --> Free: task exits or construction aborts
    InUse --> Quarantined: DMA frame of an exited driver
    Quarantined --> [*]: held until reboot
```

**Moving data between tasks.** Ordinary programs share no memory. Data moves only through messages the kernel copies between private buffer pages. The one exception is the fixed 4 KiB exchange page between a storage driver and its filesystem provider.

## Intended memory policy

The kernel controls physical backing, page tables, access and memory charges. User-space policy assigns capacity. A program's runtime can manage its own heap and grow within existing rules without consulting a policy service. The [accounting rules](../e-programs/25-resource-limits-and-accounting.md#memory-pressure) cover work that services do for the program.

[ADR 166](../../decisions.md#166--bound-v020-to-one-desktop-and-an-installed-editor) requires backed growth, resize, refusal and return after launch through the ordinary Odin runtime for v0.2.0. Also check an eligible interior page between live neighbors at zero spare capacity, failed and successful recommit and exact retirement. The [integrated memory exercise](../../../manual/18-roadmap-and-limits.md#runtime-memory-exercise) is open. Existing launch and protected object checks do not establish runtime growth.

Under the [accepted placement design](../../decisions.md#placement-of-private-reservations), the kernel chooses independent virtual ranges by size and alignment. The first x86-64 growth window starts at 4 GiB. Programs use the returned address. Existing launch, display and device windows stay separate. Check sparse directory costs and cleanup before relying on these ranges.

The [resize design](../../decisions.md#growing-and-shrinking-private-allocations) gives the runtime fixed reservations. The movable allocator can replace a block when it runs out of room. Stable allocation refuses that move. Both must preserve the old allocation on failure and shrink eligible blocks in place. The kernel accounts for any overlap and protects recovery capacity.

For [settled private growth](../../decisions.md#tracking-committed-private-pages), the kernel uses eager hardware mappings to identify backed pages. Keep unfinished work separate. Check the remaining edges of a cleared range before retiring empty leaf and directory pages. Delayed work still needs independent protection against reuse.

[ADR 175](../../decisions.md#175--back-committed-memory-and-reclaim-idle-caches-by-agreement) distinguishes backing from [readiness for a given access](../../decisions.md#preparing-memory-and-handling-faults). Reserving a range keeps addresses available. Committing memory secures backing for the contents. Approved residency keeps specified memory in RAM for the agreed period. Applications can grow and return memory after launch. Private growth starts with eager preparation. Later the kernel may prepare committed pages on first access. An application controls asynchronous loads that can fail.

An application may release an idle cache entry for discard. The OS can then reclaim it even if the application stalls. Checking that an entry survived and protecting it for use must happen together. If discard won the race, the caller gets a miss. A device still reading a buffer prevents reclamation. See [pressure and refusal](../e-programs/25-resource-limits-and-accounting.md#memory-pressure).

## Design decisions

| Record | Choice |
|---|---|
| [ADR 002](../../decisions.md#002--one-reproducible-machine-shape) | Shared supervisor mappings with page zero unmapped and independently placed kernel backing. |
| [ADR 004](../../decisions.md#004--allocate-at-launch-and-take-turns) | Eager zeroed 4 KiB frames. W^X page permissions, enforced on aliases. A guarded 64 KiB stack. |
| [ADR 039](../../decisions.md#039--allocate-private-memory-separately-at-launch) | An authorized process can receive a bounded private region at launch, separate from its image. |
| [ADR 175](../../decisions.md#175--back-committed-memory-and-reclaim-idle-caches-by-agreement) | Back commitments, allow approved residency and reclaim idle caches by agreement. Use [private regions and independent objects](../../decisions.md#private-regions-and-independent-memory-objects) with checked lifetimes and interior return. |
| [HW-07, HW-08](../../hardware-profiles.md#capacity-targets) | Support unified, discrete and hybrid memory. Use checked 64-bit physical addresses and discontiguous memory. Target an 8 GiB desktop without mandatory swap. |
| [Shared buffers](../../hardware-profiles.md#implications-for-implementation) | Grant CPU and device mappings independently, charge physical bytes once and require completion before reuse. |

## Missing and open

- **Paging.** No demand paging, swap or copy-on-write process memory.
- **Sharing.** No memory-mapped files or general shared memory between processes.
- **Growth.** The [explicit operations](../../../../kernel/region.odin) check [the captured revision](../../decisions.md#freshness-within-a-private-reservation) before updating private backing. Applications can select the supplied Odin heap ([manual 8.12](../../../manual/08-native-runtime-and-apps.md#812-what-the-platform-does-for-you-and-what-it-does-not-yet)). Residency and cache operations remain unimplemented.
- **Capacity.** The direct map spans one 512 GiB slot. Table and stack backing need low frames. No NUMA awareness.

## Related topics

[4 · Processes and threads](04-processes-and-threads.md) · [11 · DMA and IOMMU](../b-hardware/11-dma-and-iommu.md) · [19 · Exploit mitigations](../d-security/19-exploit-mitigations.md) · [25 · Resource limits and accounting](../e-programs/25-resource-limits-and-accounting.md)

## Where to look

- **Source.** [`kernel/memory.odin`](../../../../kernel/memory.odin), address constants in [`shared/abi/abi.odin`](../../../../shared/abi/abi.odin).
- **Tests.** [`kernel/private_test.odin`](../../../../kernel/private_test.odin).
- **Manual.** [Memory](../../../manual/04-memory.md), [Boot and memory guide](../../../guides/boot-and-memory.md).

<!-- decision-index -->
## Decision coverage

[Code, checks and obligations](../../coverage.md) · Run `python3 tools/decisions.py lookup topic:6` for the full list.

**Live**

- [002 · One reproducible machine shape](../../decisions.md#002--one-reproducible-machine-shape)
- [039 · Allocate private memory separately at launch](../../decisions.md#039--allocate-private-memory-separately-at-launch)
- [051 · Return wait results in the private buffer page](../../decisions.md#051--return-wait-results-in-the-private-buffer-page)
- [056 · Reserve recovery capacity for each supervised role](../../decisions.md#056--reserve-recovery-capacity-for-each-supervised-role)
- [088 · Transfer window damage in bulk](../../decisions.md#088--transfer-window-damage-in-bulk)

**Partial**

- [004 · Allocate at launch and take turns](../../decisions.md#004--allocate-at-launch-and-take-turns)
- [084 · Use protected memory objects and bounded copies](../../decisions.md#084--use-protected-memory-objects-and-bounded-copies)
- [085 · Release each buffer after its last use](../../decisions.md#085--release-each-buffer-after-its-last-use)
- [106 · Present final pixels from the isolated renderer](../../decisions.md#106--present-final-pixels-from-the-isolated-renderer)
- [107 · Budget protected window buffers on demand](../../decisions.md#107--budget-protected-window-buffers-on-demand)
- [109 · Bound protected allocation and recovery work](../../decisions.md#109--bound-protected-allocation-and-recovery-work)
- [110 · Grant the renderer independent read access to surfaces](../../decisions.md#110--grant-the-renderer-independent-read-access-to-surfaces)
- [112 · Share desktop capacity and protect essential operations](../../decisions.md#112--share-desktop-capacity-and-protect-essential-operations)
- [130 · Secure capacity through resource owners](../../decisions.md#130--secure-capacity-through-resource-owners)
- [142 · Reserve device resources before activation](../../decisions.md#142--reserve-device-resources-before-activation)
- [149 · Stage essential boot drivers before firmware exit](../../decisions.md#149--stage-essential-boot-drivers-before-firmware-exit)
- [150 · Separate kernel virtual addresses from boot placement](../../decisions.md#150--separate-kernel-virtual-addresses-from-boot-placement)
- [151 · Check physical ranges and live claims together](../../decisions.md#151--check-physical-ranges-and-live-claims-together)
- [152 · Size frame stacks by admitted memory](../../decisions.md#152--size-frame-stacks-by-admitted-memory)
- [153 · Map managed RAM through a sparse supervisor region](../../decisions.md#153--map-managed-ram-through-a-sparse-supervisor-region)
- [154 · Limit device addresses to verified paths](../../decisions.md#154--limit-device-addresses-to-verified-paths)
- [166 · Bound v0.2.0 to one desktop and an installed editor](../../decisions.md#166--bound-v020-to-one-desktop-and-an-installed-editor)
- [168 · Share window records across terminal and application owners](../../decisions.md#168--share-window-records-across-terminal-and-application-owners)
- [170 · Protect complete RGB24 application images and recovery capacity](../../decisions.md#170--protect-complete-rgb24-application-images-and-recovery-capacity)
- [171 · Account for work in hierarchical resource groups](../../decisions.md#171--account-for-work-in-hierarchical-resource-groups)
- [175 · Back committed memory and reclaim idle caches by agreement](../../decisions.md#175--back-committed-memory-and-reclaim-idle-caches-by-agreement)
- [186 · Protect interactive progress during slow operations](../../decisions.md#186--protect-interactive-progress-during-slow-operations)
- [HW-04 · Processor system features](../../hardware-profiles.md#accepted-choices)
- [HW-08 · Minimum memory](../../hardware-profiles.md#accepted-choices)
- [HW-10 · Graphics, resolution, memory](../../hardware-profiles.md#accepted-choices)
- [HW-11 · Graphics API, Vulkan version, surface transport](../../hardware-profiles.md#accepted-choices)

**Design**

- [172 · Guarantee approved minimums and share spare capacity](../../decisions.md#172--guarantee-approved-minimums-and-share-spare-capacity)
- [174 · Balance work automatically with soft CPU affinity](../../decisions.md#174--balance-work-automatically-with-soft-cpu-affinity)
- [176 · Share accelerators fairly and bound interactive preference](../../decisions.md#176--share-accelerators-fairly-and-bound-interactive-preference)
- [177 · Share storage I/O fairly and advance urgent dependencies](../../decisions.md#177--share-storage-io-fairly-and-advance-urgent-dependencies)
- [178 · Reserve timed service and verify end-to-end bounds separately](../../decisions.md#178--reserve-timed-service-and-verify-end-to-end-bounds-separately)
- [179 · Negotiate complete resource configurations for each job](../../decisions.md#179--negotiate-complete-resource-configurations-for-each-job)
- [187 · Recover recording segments independently of the selected edit](../../decisions.md#187--recover-recording-segments-independently-of-the-selected-edit)
- [188 · Pursue atomic incremental file revisions](../../decisions.md#188--pursue-atomic-incremental-file-revisions)
- [191 · Admit terminals and applications by available resources](../../decisions.md#191--admit-terminals-and-applications-by-available-resources)
- [HW-07 · Unified memory · Design objective](../../hardware-profiles.md#accepted-choices)

**Tentative**

- [144 · Use one audio buffer lifecycle across transports](../../decisions.md#144--use-one-audio-buffer-lifecycle-across-transports)

<!-- /decision-index -->
