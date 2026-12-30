# 4 · Memory

Two instances of `echo` can start at the same address and still have separate stacks and arguments. A program uses **virtual addresses**. The CPU looks up each page in the current task’s page tables to find the physical memory behind it and check what the program may do there. Changing tasks can change what the same address means.

Zosimos allocates the program image, stack and requested private memory when the task starts. This makes the cost visible at launch, even for pages the program never uses. There is no demand paging or swap. Ordinary requests use [copied messages](06-capabilities-and-ipc.md). Sharing memory for a device or a [window image](#protected-cpu-objects) needs an explicit grant.

Source: [`kernel/memory.odin`](../../kernel/memory.odin), [`shared/abi/abi.odin`](../../shared/abi/abi.odin).

## 4.1 Physical memory

[`memory_init`](../../kernel/physical.odin) checks the final UEFI map again before using any candidate frame.

- [Classification](../../shared/abi/placement.odin) accepts up to 1,024 aligned, nonempty, disjoint descriptors. It checks lengths and ends before sorting. Only non-runtime **EfiConventionalMemory** (7) with write-back capability contributes frames. Firmware descriptors covering PCI registers must allow uncached MMIO.
- Start at 1 MiB. Reject unsupported spans and conflicting platform windows. Skip holes and all pages spent on page tables and metadata. Boot tables and the return stack need sufficient conventional RAM below 256 MiB.
- Any page that overlaps the boot framebuffer is excluded, even partially.
- Loader allocations (EfiLoaderData) are never freed: the kernel image, bundle, memory map and handoff stay reserved for the whole boot.

Free 4 KiB frames sit on a stack of 64-bit byte addresses (`free_list`). Boot allows one entry per candidate frame. Device pins permanently remove a checked, increasing low prefix. General allocation uses the opposite end. `alloc` pops a frame and **zeroes it** before returning it. `release` pushes a frame back without clearing it, because the next `alloc` clears it. A retired [protected object](#protected-cpu-objects) can return a whole leaf table and its pages in one entry. Running out of frames makes the requesting operation fail with NO_SPACE. Only init can read the free-frame count, through its `FRAME_STATS` capability.

> **Terminology.** A *frame* is physical RAM. A *page* is a virtual range seen by a program. Page tables connect them. In `kernel/task.odin` the type `Frame` instead means the saved CPU registers.

## 4.2 The kernel's view

[Boot](../../kernel/physical.odin) replaces the loader’s transition map with permanent four-level tables.

- Slot 256 maps admitted RAM at `0xffff800000000000 + physical`, supervisor-only and non-executable. Use `ram_address` only for a proven RAM frame or an explicitly mapped boot object. The sparse map omits page zero, scanout, firmware, MMIO, holes and kernel image frames.
- The kernel's own segments get their ELF permissions: code is read-only and executable, read-only data is read-only and non-executable, data and BSS are writable and non-executable.
- The handoff and the occupied archive pages have separate read-only, non-executable supervisor mappings. The temporary jump, raw file and firmware map disappear.

Every task shares both the low supervisor directory (`kernel_pd`) and the high supervisor slot. The low directory includes these mappings.

| Address | Mapping |
|---|---|
| From `0x04000000` | Linked kernel segments within an 8 MiB window |
| From `0x20000000` | Frame stack backed by charged low pages, up to the start of the APIC window |
| `0x30000000` | Local APIC registers, uncached (Q35 only) |
| `0x30200000 + 2 MiB × n` | One MSI-X table page per device slot `n`, uncached, created when a driver requests its interrupt |

**Read-only aliases.** CR0.WP applies to supervisor writes. [`protect_alias`](../../kernel/memory.odin) checks the physical leaf, changes the direct alias and invalidates its local translation. Restore write access before zeroing and reassigning an ordinary frame. Detached leaves preserve protection until allocation. This relies on one active CPU.

## 4.3 A task's address space

Every task has its own top-level table (CR3). The fixed user windows live in the second gigabyte. Private growth has its own high window.

| Virtual range | Contents | Access |
|---|---|---|
| `0x00000000–0x00000fff` | Unmapped null page | none |
| `0x00001000–0x3fffffff` | Shared kernel mappings and gaps | supervisor only |
| `0x40000000–0x401ecfff` | **Image window**: the program's ELF segments (`USER_BASE` up to `IMAGE_LIMIT`, 2,019,328 bytes) | R, RX or RW |
| `0x401ed000–0x401edfff` | Stack guard page (never mapped) | none |
| `0x401ee000–0x401fdfff` | 16 stack pages (64 KiB), growing down from `0x401fe000` | RW, NX |
| `0x401fe000–0x401fefff` | **Private buffer page** (`abi.BUFFER`): IPC message, handle list, request, wait and completion records | RW, NX |
| `0x401ff000–0x401fffff` | **Startup page** (`abi.STARTUP`): launch data and grant names | R, NX |
| `0x40400000–0x407fffff` | Private launch memory, only the approved prefix | RW, NX |
| `0x41000000–0x46ffffff` | Up to twelve 8 MiB [CPU object slots](#protected-cpu-objects) on the paired grid and in the object test | R or RW, NX |
| `0x48000000–0x48021fff` | Device window, only for a driver or filesystem with an [attached device](10-devices-and-drivers.md#102-device-grants) | see below |
| `0x48022000–0x48023fff` | Optional [display timing pages](10-devices-and-drivers.md#104-the-virtio-gpu-grant) in the timing experiment | R then RW, NX |
| `0x50000000–0x503fffff` | The boot bundle, **init only** | R, NX |
| `0x60000000–0x63ffffff` | Display window, only for the display service | RW, NX. Only the Bochs mapping is uncached. |
| `0x100000000–0x8ffffffff` | Private growth reservations, committed pages only | RW, NX |
| From `0xffff800000000000` | Sparse RAM slot, 512 GiB address span | supervisor only, NX |

The image, stack and startup window `0x40000000–0x401fffff` is 2 MiB and is mapped by one leaf page table per task. Programs therefore share virtual addresses: `echo` and `shell` both run at `0x40000000`, in different address spaces.

```mermaid
flowchart TB
    PML4["PML4 (root)"] -->|"entry 0"| PDPT["PDPT (directory)"]
    PML4 -->|"entry 256"| RAM["Sparse supervisor RAM"]
    PDPT -->|"entry 0: 0–1 GiB"| KPD["kernel_pd<br/>shared, supervisor"]
    PDPT -->|"entries 4–35"| GROW["Private growth directories as needed"]
    PDPT -->|"entry 1: 1–2 GiB"| UPD["user_pd<br/>private"]
    UPD -->|"entry 0: 0x40000000"| LEAF["leaves<br/>image, guard, stack,<br/>buffer, startup"]
    UPD -.->|"entries 2–3: 0x40400000"| PRIV["private launch memory<br/>(authorized roles only)"]
    UPD -.->|"entries 8–55: 0x41000000"| OBJ["CPU objects<br/>(owners and readers)"]
    UPD -.->|"entry 64: 0x48000000"| DEV["device table<br/>(drivers or storage providers)"]
    UPD -.->|"entries 128–129: 0x50000000"| BUN["bundle tables<br/>(init only)"]
    UPD -.->|"entries 256–287: 0x60000000"| DISP["display tables<br/>(display only)"]
```

`new_space` needs four frames: the root, the directory, the private page directory and the leaf table. Private launch memory, device grants and display grants add their own page tables.

## 4.4 Page permissions

| ELF flags | Page table bits |
|---|---|
| R | present, user, NX |
| RW | present, user, writable, NX |
| RX | present, user, executable |

No page is ever writable and executable at the same time (W^X). The ELF reader rejects other permission combinations before any page is mapped, and `map_page` rejects them again.

## 4.5 The private buffer page

The page at `abi.BUFFER` (`0x401fe000`) is private to each task. The kernel reads and writes it on the task's behalf. Its regions are fixed:

| Bytes | Contents | Used by |
|---|---|---|
| 0–527 | `abi.Message`: 64-bit `op`, 64-bit `length`, 512 payload bytes | CALL, RECEIVE and REPLY copy this record between tasks. |
| 528–3751 | Staging space | MAP and START may reuse this space. |
| 3752–3767 | `abi.Request_Result` at `REQUEST_RESULT_OFFSET` | COLLECT writes the disposition and signed result. |
| 3768–3791 | `abi.Wait_Result` at `WAIT_RESULT_OFFSET` | WAIT_ANY writes ready slots, closed slots and flags. |
| 3792–4047 | `abi.Handle_List`: 32 full 64-bit handles (`HANDLES_OFFSET`) | CALL reads its offered handles and WAIT_ANY reads its watch list from here. |
| 4048–4095 | `abi.Completion`: six 64-bit words (`COMPLETION_OFFSET`) | WAIT writes a child's exit or fault record here. |

Rules that follow from this layout:

- **Every IPC overwrites the message.** Copy anything you need to keep before the next call. For example `request := rt.receive()^` copies the value instead of keeping the pointer.
- **The kernel copies the whole 528-byte record**, regardless of `length`. Receivers must ignore bytes past `length`.
- **MAP reads a full 4 KiB page** from the buffer and **START reads a startup record** from it. Init therefore saves an incoming launch request on its own stack before loading the child.
- **WAIT_ANY writes the [wait result](../code/abi.md#waitable-events)** without changing the IPC message, handle list or child completion. The runtime copies it before the page is reused.
- **WAIT writes the completion record** and leaves the message intact. The runtime copies the record immediately because another WAIT or a staged MAP would overwrite it.

## 4.6 The startup page

START copies an [`abi.Startup`](../../shared/abi/abi.odin) record (1,624 bytes) into a fresh read-only page at `abi.STARTUP`. Fields:

| Field | Meaning |
|---|---|
| `version` | Must equal `abi.VERSION` or START fails. |
| `bundle_size` | Nonzero only for init. |
| `label_len`, `label` | A 1–32 byte diagnostic label. The kernel keeps a copy for fault messages. |
| `data_len`, `data` | Up to 512 opaque bytes. Init receives a [PCI boot view](../../shared/abi/pci.odin). For launched programs this is the counted selector and argument vector (see [9.5](09-init-and-supervision.md#95-the-launch-protocol)). |
| `grants` | 32 names, one per handle slot, each a length byte and up to 31 bytes. The launcher writes them. The kernel never interprets them. |
| `display` | Width, height, stride and format of the boot display. The kernel fills it **only** for the task that owns the display grant and clears it for every other task. |
| `private_pages` | Kernel-supplied 64-bit count of 4 KiB pages at `abi.PRIVATE_BASE`, zero for ordinary launches. |

Because the page is read-only and survives every IPC, the runtime can hand out string slices of the selector and arguments without copying (see [Native runtime](08-native-runtime-and-apps.md#83-startup-data)). A write to it faults, which the test suite uses as a deliberate fault probe.

## 4.7 Special windows

**Bundle (init only).** Two leaf tables covering 4 MiB at `0x50000000` map the bundle's frames read-only and non-executable. `bootstrap` installs them only in init's space. Init reads `apps`, `mounts` and ELF images directly from there.

**Device window (`abi.DEVICE_BASE = 0x48000000`).** For a driver, one page table maps:

| Address | Contents |
|---|---|
| `0x48000000` | Up to 64 KiB of the device's register BAR, uncached |
| `0x48010000` | Eight pinned DMA frames (`abi.DEVICE_DMA`), device addresses listed in the info page |
| `0x48020000` | Read-only device information (`abi.DEVICE_INFO`) with PCI configuration, DMA frame addresses, BAR index and mapped size. The [GPU record](../../shared/abi/virtio_gpu.odin) also lists the backing ranges. |
| `0x48021000` | Shared 4 KiB exchange page (`abi.EXCHANGE`), storage devices only |

A filesystem provider attached to a storage driver receives **only** the exchange page at `0x48021000`, mapped to the same frame as the driver's. That single page is the bulk data path between them.

**Display window (`abi.DISPLAY_BASE = 0x60000000`).** The display service gets either the pitched scanout of the boot framebuffer or, with the Virtio-GPU grant, one or two 8 MiB pinned backings. Up to 64 MiB (`abi.DISPLAY_LIMIT`) can be mapped.

### Protected CPU objects

[ADR 084](../design/decisions.md#084--use-protected-memory-objects-and-bounded-copies) adds a separate [Q35 test image](../../tools/test_memory_objects.py). Only its factory can arrange CPU grants. The [kernel](../../kernel/memory_object.odin) reserves 12 virtual slots at 0x41000000, spaced 8 MiB apart. An object occupies one slot and charges only the requested zeroed pages and their leaf tables to its owner. Mapping a second reader reuses the same tables. The released paired grid uses the same store and slot limits.

[Construction](../design/decisions.md#109--bound-protected-allocation-and-recovery-work) reserves an object slot, identity, data pages and tables up front. A paired sender also reserves its writer grant. Init receives a ticket and returns through normal scheduling between preparation steps. A step handles at most 64 data pages and checks elapsed time every eight pages against a provisional 50 µs target. A partial object cannot be mapped and a child with a pending object cannot start. Abort returns both allocated and unused capacity.

The kernel keeps the identity alias read-only. Per-recipient directory entries enforce read-only or exclusive writable access and prohibit execution. Withdrawal removes those entries before permitting conflicting access. For the running recipient it invalidates one page or reloads the current CR3 for a larger grant. Other address spaces reload CR3 on the next switch. This relies on one active CPU without PCIDs. Recipient teardown removes its grants. In the object test, owner teardown removes every mapping before returning the object's frames and reservation. The test grants no device access and adds no system call to the normal image.

After withdrawal the allocator can reuse a detached leaf table as the list of its own data frames. The low bits of the stack entry count the remaining pages. Each pop restores one supervisor alias to writable and clears that page before use. The table itself becomes available last. This shifts work from teardown to subsequent allocations.

The [paired grid](11-graphics-and-display.md#bulk-composition) has a private [call extension](../../kernel/bulk.odin). Init provisions one CPU object while constructing each authorized sender. Only the accepted recipient of an explicit offer can borrow it. For CALL_BUFFER the kernel removes the parked caller’s writer mapping before granting read access. For BUFFER_SUBMIT it removes the mapping before submission, allowing the owner to run independently. A nested service can offer only its own object. No device pages take part.

A reply or reader exit withdraws read access and restores the original writer. Remote termination of the owner returns BUSY during a loan. Cancelling before mapping restores the writer immediately. Cancelling an active read detaches the reply but preserves protection through the reader’s eventual reply or exit. BUFFER_SELF reports BUSY while the mapping is suspended.

For an asynchronous read from a reserved owner the kernel holds enough free capacity for a replacement allocation, including its leaf tables. The kernel transfers the reader’s replacement credit to the loan once. A reader without this credit needs spare capacity. If the owner exits, the kernel [transfers the existing hold](../../kernel/bulk.odin) to the owner’s restart reservation before private cleanup can yield. The global held total stays unchanged. No other allocator can spend these frames between cleanup steps. The rest of the restart credit returns as the address space retires. When the read ends, its released pages replenish any credit the reader contributed. The old pages remain allocated until the reader finishes. The [loan tests](../../kernel/bulk_test.odin) exercise cancellation, insufficient capacity, reader loss and owner loss.

The [pressure test](../../tools/test_pressure.py) follows two routes on the paired desktop. On the 96 MiB guest the display reads the scene directly and contributes 334 frames for 333 pages and one leaf. On the 256 MiB flat and 512 MiB split guests the renderer reads the scene and contributes 1,647 frames for 1,643 pages and four leaves. The display also reads the renderer’s existing final image synchronously (1,519 pages and three leaves). That call suspends the renderer’s write access without spending the display’s 334 frames. Adding the final image to the replacement charge would count its storage twice.

When only the hardware coordinator restarts, both flat guests must regain the same writer mapping and reader credit without interrupting keyboard focus. With a failed scene, the last reply instead retires the detached storage. The replacement has its own writer and needs deliberate refocus.

The [frame handoff exercise](../../user/init/frame_probe.odin) uses two terminal-sized objects. A writer submits a complete image. The owner removes write access and registers both readers before they run. The producer waits for release while the owner copies pixels to a separate output. After the second reader faults and its mapping disappears, the source can be reused while the output remains protected. See [ADR 085](../design/decisions.md#085--release-each-buffer-after-its-last-use).

The [renderer diagnostic](../../user/init/render_probe.odin) gives a worker independent read-only grants for three complete sources and exclusive write access to a separate output. The [job](../../shared/render/job.odin) references the grants in order. Each layer selects a source and a checked pixel span. For a cropped window the stride gives the distance in pixels between source rows. Validate the last visible row before binding any layer. Cropping leaves the worker’s read access to the underlying allocation unchanged. Several layers may use one protected snapshot. A retry receives fresh grants even for the same content. The controller verifies the exact reply and retires the worker’s reads before handling the output. See [ADR 110](../design/decisions.md#110--grant-the-renderer-independent-read-access-to-surfaces).

## 4.8 Building and tearing down an address space

**Construction** happens while the child is in the Building state ([Tasks](05-tasks-scheduling-interrupts.md#53-constructing-a-task)):

1. CREATE allocates the four table frames.
2. For each image page, init clears its staging area at `abi.BUFFER`, copies the file bytes and calls MAP with the target address and flags. MAP requires a page-aligned address in the image window and a still-unmapped slot, allocates a zeroed frame and copies the whole staging page into it. Zero-filled BSS pages are mapped the same way, so **every image page costs a frame at launch**, including large zero-initialized arrays.
3. START checks authority, bounds, overlap and the complete frame budget. It maps the 16 stack pages, buffer and startup page, then the optional private region and its leaf tables.

If any step fails, ABORT (or closing the control handle) destroys the partial space and frees every frame.

**Teardown** (`destroy_space`) runs when a task exits or faults, or when an unstarted child is aborted:

- Ordinary private frames return after invalidating their aliases. A live reader can keep a detached object charged through owner exit.
- The device and display **page tables** are released, but the frames they point to are not. Device registers are not RAM. DMA frames, device info, the exchange page and Virtio-GPU backing stay **quarantined until reboot**, because a bus-mastering device might still write to them.
- Any private launch pages and their leaf tables return to the allocator along with the four structural table frames.

The scheduler test init verifies that 20 rounds of CREATE, MAP and CLOSE return the free-frame count exactly to its baseline, and the shell stress test checks the same across 20 shell lifetimes.

## 4.9 Limits and planned changes

| Limit | Value | Source |
|---|---|---|
| Usable RAM | One 512 GiB physical address span, at most 33,554,432 candidate 4 KiB pages, subject to low metadata capacity | [Boot tables and stack](../../kernel/physical.odin) |
| Image per program | 2,019,328 bytes including code, data and BSS | `abi.IMAGE_LIMIT - abi.USER_BASE` |
| Private launch memory | Up to 1,024 pages (4 MiB), with at most two additional leaf tables | `abi.PRIVATE_MAX_PAGES` |
| Growth per running application | 48 reservations up to 1 GiB each in a shared 32 GiB address window. Up to 16,384 frames including one bookkeeping page and mapping tables | [Private growth](../../kernel/region.odin) |
| Stack per program | 64 KiB with one guard page | `abi.STACK_PAGES` |
| Boot bundle | 4 MiB | `abi.MAX_BUNDLE` |
| Load segments | 8 per image | `abi.Image` |

**[ADR 039](../design/decisions.md#039--allocate-private-memory-separately-at-launch).** Init selects the private page count by authorized role. The [Bochs grid compositor](11-graphics-and-display.md#116-memory-budget) gets 666 zeroed data pages and two tables for two windows. The released grid divides the same pixel storage among the scene and two views using [protected CPU objects](#protected-cpu-objects). MAP remains limited to image pages. Private regions remain fixed at launch. The separate [protected object diagnostic](#protected-cpu-objects) exercises CPU sharing.

### Growth and memory pressure

An [installed output command](../../tools/memory_index/main.odin) can keep 8,192 eight-byte offsets in its image or [stream 600,000 generated lines](../../tools/test_memory_baseline.py) without retaining a full index. The full array needs 4,800,000 bytes, beyond both the image window and even the maximum private launch allocation. This command actually receives zero private launch pages. The [SDK build](../../tools/application.mk) selects the nil allocator, so even a one-entry dynamic allocation fails regardless of spare RAM. The small array size is a test choice. Streaming alone cannot answer arbitrary later lookups from a stored index.

**[Private regions and independent storage](../design/decisions.md#private-regions-and-independent-memory-objects).** A runtime will normally reserve one region for many small allocations. It keeps an address for ordinary data access and an identity for changing the reservation. For example, a collector can decommit the middle 2 MiB of a 6 MiB run while leaving the first and last blocks in place. The gap stays reserved and inaccessible. If a later commitment succeeds, that same range reads as zero. If it fails, both live blocks remain usable.

**Explicit growth today.** The [installed command](../../tools/memory_index/growth.odin) can also call [private memory operations](07-system-call-reference.md#private-memory-extension) directly. It builds the full table while running, gives back its middle and verifies the live offsets. This path is independent of the SDK default allocator. The current limits above can change. A reservation does not guarantee backing.

A commitment checks every page and secures all required data and table frames before preparation. The kernel runs bounded steps on behalf of the caller and lets interrupts and other tasks run between steps. It excludes the sole user thread until completion. Changing CR3 to the kernel root invalidates the old private translations on this single processor. Cleanup follows sparse entries, including on a fault or forced stop. Once a task cannot resume, each removal can skip up to 63 more empty entries within the same leaf. The caller that requested the stop still waits for final cleanup. Other requests to init can queue during that wait. A directory or leaf shared by several reservations stays charged once until its last use.

**[Address placement](../design/decisions.md#placement-of-private-reservations).** A runtime requests a size and alignment and receives the address the kernel selected. For example, two libraries may each reserve 6 MiB with 2 MiB alignment. Each can divide its own range into three aligned arenas. Neither can assume where the other sits or that it can extend into the next page. A failed request for one contiguous range may succeed as several smaller requests if the application can use separate blocks.

The v0.2.0 x86-64 design starts the new window at 4 GiB, separate from the current image and device windows. A 256 MiB guest can use such virtual addresses. Applications must use the returned address and check refusal even if physical memory is plentiful.

**[Choosing an allocator](../design/decisions.md#choosing-an-application-allocator).** The [Odin application template](../guides/local-applications.md#using-the-odin-heap) selects the supplied heap explicitly before ordinary code runs. It obtains growth backing on demand. An application can keep the nil default, pass its own allocator or work with private regions directly. All draw on the same application account. Changing the default leaves existing allocations with their original owners.

**[Supplied heap layout](../design/decisions.md#organizing-the-supplied-heap).** The [heap](../../shared/heap/heap.odin) packs small blocks and allows larger ones room to grow. An unrelated allocation may use that space. If a new block cannot fit any contiguous gap, another reservation can provide room. The heap can reclaim idle pages and retry once. Without idle pages, a limit or backing refusal can instead trigger one attempt at a closer fit in the same reservation. This can save a mapping table at the cost of another block’s growth room.

**[Resizing](../design/decisions.md#growing-and-shrinking-private-allocations).** The default allocator can grow a block in spare space or copy it to a replacement. Use the returned pointer and rebuild views after a move. Choose stable allocation when a library retains a pointer. Growth then fails if the block cannot stay put. Either policy preserves the original block on refusal. A stable address alone gives no timing guarantee.

An array can reduce its length while retaining all its capacity. A capacity shrink can return whole unused pages without moving the retained elements or allocating a replacement. With other small allocations on the same page, the allocator may keep it until they too are free. A later increase can still fail even if the reservation retained the addresses.

Choose an independent object when the data must survive removal of a view. A private database can map different portions of one object in turn. A video editor can separately authorize a compositor to read a frozen preview. Closing the editor's view leaves the active reader protected. The existing fixed launch window and restricted desktop buffers do not yet provide these general operations.

**[Tracking private pages](../design/decisions.md#tracking-committed-private-pages).** In the v0.2.0 design the kernel can consult page tables to find completed private commitments. A program cannot use an unfinished mapping. Two independent reservations in one process can use the same page table. Returning the last page of one reservation must preserve the other's mapping. When the entire table becomes unused the kernel can also recover the table itself.

**[Preparation and faults](../design/decisions.md#preparing-memory-and-handling-faults).** The v0.2.0 design prepares writable private pages before growth succeeds. In the longer term a backed page may first need kernel work on access. A recorder that needs uninterrupted writes must request both preparation and protection for the recording interval. A viewer can load an image asynchronously and keep the previous image if decoding fails. Neither case needs an external service to answer a private page fault.

**Ordinary allocator exercise.** Run [the installed check](../../tools/test_memory_heap.py) with `make test-memory-heap`. [ADR 166](../design/decisions.md#166--bound-v020-to-one-desktop-and-an-installed-editor) requires ordinary Odin applications to acquire backed memory after launch, handle a refused resize and return backing before exit. Require page-aligned interior return even at zero spare capacity. The hole stays reserved and inaccessible until successfully recommitted. Check allocator return separately while two other allocations stay live. The [release exercise](18-roadmap-and-limits.md#runtime-memory-exercise) checks accounting and recovery with swap off. Approved residency and idle cache discard remain later work.

In the [accepted design](../design/decisions.md#175--back-committed-memory-and-reclaim-idle-caches-by-agreement), an application can reserve addresses, commit memory as it grows and return unused memory. Only commitment secures backing for the contents. The current private memory operations prepare pages eagerly with swap disabled. A separate residency request to keep specified pages in RAM under future reclamation policies remains unimplemented.

Applications will use their own allocators. The kernel will enforce the memory account assigned under user-space policy. An editor can supply a fixed preview buffer to a decoder. If the decoder needs to choose scratch sizes independently, the editor can also fund that work from its own allowance. Giving another process permission to read the result leaves the charge with the original payer.

For example, setting aside 12 MiB from 16 MiB of unassigned allowance leaves the editor 4 MiB. If the decoder releases all its scratch space while the share remains open, it can use the 12 MiB again. Closing the unused share restores the editor's 16 MiB. With a reader still active, only the unused part returns immediately. Funding by itself promises no physical supply.

An editor can respond to memory pressure by dropping old previews. It can also explicitly let the OS discard idle previews even while the editor is unresponsive. When the editor needs a preview again, it either acquires the intact data for use or learns it must rebuild it. The unsaved draft stays protected. If a game still cannot load a larger level, it can retry at a smaller size or keep the current level.

### Boot and physical memory review (H2)

[HW-08](../design/hardware-profiles.md#implications-for-implementation) targets an 8 GiB desktop without mandatory swap. [Object checks](../../tools/test_memory_objects.py) use a split guest to exercise actual data and detached tables above 4 GiB. [The normal kit](../../tools/test_layout.py) checks permissions during a held display read. Device reach is checked separately, including [GPU runs](../../kernel/virtio_gpu.odin).

The rules for [buffer admission](../design/decisions.md#107--budget-protected-window-buffers-on-demand), [bounded preparation](../design/decisions.md#109--bound-protected-allocation-and-recovery-work) and [renderer grants](../design/decisions.md#110--grant-the-renderer-independent-read-access-to-surfaces) are accepted. Their hardware-dependent implementations and limits remain provisional for the desktop. Qualification requires actual frames above 4 GiB, safe reuse after the last reader and separate checks of device reachability. Installed RAM alone cannot establish any of these.
