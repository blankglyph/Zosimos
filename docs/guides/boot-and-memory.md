# From firmware to the first process

## What the build produces

The [Makefile](../../Makefile) calls Odin in freestanding mode. That means the compiler emits code for a machine where the usual operating-system services are absent. GNU Make links the firmware application with `lld-link` and the static ELF programs with `ld.lld`. NASM assembles the small sections that depend on the CPU calling convention or privileged instructions.

[The image builder](../../tools/bundle.py) makes a 64 MiB FAT volume with mtools. It writes the removable-media boot path `EFI/BOOT/BOOTX64.EFI`, `KERNEL.ELF`, `BOOT.TAR` and `BOOT.CRC`. On the development image, the flat ustar archive contains `init`, `console`, `display`, `grid`, `grid-view`, `keyboard`, `shell`, `filesystem`, `appload`, the font notice and an `apps` index for `appcheck`, `appstage`, `echo`, `files` and `workspace`. [Persistent storage](../code/storage.md#access-and-lifetime) adds the block driver and a mount record. The paired kit also includes the [offline driver set](../manual/03-boot.md#offline-driver-availability) and hardware coordinator. The CRC32 catches accidental corruption of the archive. Anyone able to replace the archive can also replace its checksum.

```mermaid
flowchart LR
    Q["QEMU and OVMF"] --> L["UEFI loader"]
    L --> F["Read FAT files and validate ELF"]
    F --> H["Final memory map and ExitBootServices"]
    H --> K["Kernel stack and CPU setup"]
    K --> P["Private page tables"]
    P --> I["init in ring 3"]
    I -.-> D["optional display"]
    I -.-> C["serial console"]
    I -.-> G["grid session and desktop"]
    I -.-> B["Virtio keyboard"]
    B -->|"key events"| G
    G -->|"via compositor"| D
    C -.->|"pixel rectangles"| D
    I --> S["shell"]
```

Init selects the [grid path](../code/services.md#normal-grid-startup) when the display and keyboard are available on the supported Q35 configuration. The PC development image uses the serial console. The paired kit has no serial fallback. If a required device is unavailable, [startup diagnostics](../manual/03-boot.md#312-boot-failures-at-a-glance) help distinguish a desktop failure from a failure to mount data.

## Where firmware ends

Read [the loader](../../loader/main.odin) alongside [the UEFI declarations](../../loader/uefi.odin). The firmware hands `efi_main` an image handle and system table. The loaded-image protocol identifies the boot device. The filesystem protocol opens its root directory. This is why the OS can read boot files before it has a disk driver.

The kernel links at virtual 64 MiB. [The loader](../../loader/placement.odin) backs each segment with available low physical runs. It reads up to 4 MiB each for the kernel file and archive. [The shared ELF reader](../../shared/image/image.odin) accepts static little-endian x86-64 executables with up to eight nonempty load segments. It checks bounds, page-aligned virtual starts, non-overlap, permissions and the entry point. The loader copies the kernel's initialized bytes and zeros the remainder of each segment, including the uninitialized data section called BSS.

The loader parses the first program, `init`, into a list of segments. The kernel receives those recipes and the archive location in [the versioned Boot structure](../../shared/abi/abi.odin). Init parses later boot executables. A [private loader](../code/storage.md#installed-command-selection) reads installed builds and sends page descriptions and data to init. This keeps both ELF and tar parsing outside the kernel.

The loader copies optional [linear display metadata](../manual/03-boot.md#36-display-discovery) before getting the final firmware memory map and key. It reads ACPI metadata without further firmware calls, then calls `ExitBootServices`. A stale key causes a new map request and retry, up to three attempts total. On success, the loader disables interrupts and switches to temporary page tables. A page containing the switch and jump stays executable at the same address across the change. The kernel receives the boot pointer in RDI at its ELF entry. The firmware application uses the Win64 calling convention and the kernel uses System V. [The handoff stub](../../loader/entry.asm) bridges the two.

## Boot application index

[The builder](../../tools/bundle.py) writes an `apps` entry starting with a single format byte, currently 2. The rest consists of records through the end of the file. Each record contains an action byte followed by three strings with one unsigned byte of length before each string.

| Field | Rule |
| --- | --- |
| Action | 0 for no declaration or 1 for `read-document-v1`. The builder reads `user/<binary>/actions` when present. Unknown values are rejected. |
| Public selector | 1–255 bytes, no NUL. Records are strictly increasing in byte order. The [builder](../manual/02-build-and-run.md#24-the-boot-image) and [guest](../manual/09-init-and-supervision.md#96-the-application-index) reserve service names. |
| Archive key | A flat `app.` key with a nonempty suffix. Our reader requires a NUL terminator within the 100-byte tar name field, leaving 99 bytes. |
| Diagnostic label | 1–32 bytes, no NUL. The builder defaults to the selector when it fits and `app` for longer selectors. An explicit label overrides the default. |

[Init](../../user/init/main.odin) checks the whole [index](../../shared/catalog/catalog.odin) before starting services. A missing index, malformed record, duplicate selector or attempt to map a boot service fails startup. The index remains in the read-only bundle. An ordinary launch scans it for one exact match. The archive reader rejects duplicate matching keys. An unlisted key never provides a shortcut into the archive. Boot roles use fixed keys outside the public index.

## What the kernel changes

The CPU is already in 64-bit mode. [The CPU entry code](../../arch/x86_64/cpu.asm) sets a 64 KiB kernel stack. It installs privilege descriptors, a task state segment containing the ring 0 stack pointer, and interrupt gates, including a separate emergency stack for double faults. It enables supervisor write protection, non-executable pages and x87/SSE context switching. The kernel programs the PC's interrupt controllers and timer before enabling interrupts on entry into user mode.

[Memory initialization](../../kernel/physical.odin) checks firmware-classified conventional memory from 1 MiB across holes, including above 4 GiB. It charges permanent tables and metadata to available low memory. It records free 4 KiB frames in a stack. A frame is a physical block of RAM. A page is a virtual block seen by a program. Page tables connect the two. Popping a frame zeros its contents before reuse. Loader allocations stay reserved throughout this release.

| Virtual address interval | Meaning |
|---|---|
| `0x00000000–0x00000fff` | Unmapped null page |
| From `0x04000000` | Linked supervisor kernel, with frame stack at `0x20000000` |
| From `0xffff800000000000` | Sparse, non-executable supervisor RAM map |
| `0x40000000–0x401ecfff` | Private user executable, data and unused space |
| `0x401ed000–0x401edfff` | Unmapped stack guard |
| `0x401ee000–0x401fdfff` | 16 stack pages, growing downward |
| `0x401fe000–0x401fefff` | Private IPC buffer, staging space, handle list and result records |
| `0x401ff000–0x401fffff` | Read-only startup page |
| From `0x40400000` | Up to 4 MiB of authorized private launch memory |
| From `0x41000000` | [CPU objects](../manual/04-memory.md#protected-cpu-objects) for authorized owners and readers on the paired grid or in the object test |
| From `0x48000000` | [Device mappings](../manual/10-devices-and-drivers.md#102-device-grants) for drivers and storage providers |
| From `0x50000000` | Only init can read the page-rounded boot archive, at most 4 MiB |
| From `0x60000000` | Only the display service maps the [Virtio-GPU backing pages](../manual/10-devices-and-drivers.md#104-the-virtio-gpu-grant) or the page-rounded scanout area on [Bochs](../../tools/test_display.py#L118) |

### How the private buffer is shared between operations

The [ABI declarations](../../shared/abi/abi.odin) reserve distinct regions of the 4 KiB page at `abi.BUFFER`. Offsets below are inclusive.

| Byte offsets | Contents | When they change |
|---|---|---|
| 0–527 | Two 64-bit words and 512 payload bytes | IPC copies this region on delivery and reply. |
| 528–3751 | Staging space | Init can reuse it for a page or startup record. |
| 3752–3767 | `Request_Result` | COLLECT reports a [submitted request’s disposition and value](../code/abi.md#waitable-requests). |
| 3768–3791 | `Wait_Result` | WAIT_ANY reports ready slots, closed slots and deadline expiry. |
| 3792–4047 | 32 full-width handles | The caller supplies CALL offers or WAIT_ANY inputs here. The kernel checks these against the caller's table. |
| 4048–4095 | Six 64-bit completion words | WAIT writes the result here, clearing it on a rejected wait. |

Init can overwrite the entire buffer while staging a MAP. It saves an incoming launch request first. START copies a separate [startup record](../code/abi.md#program-entry) into the child's read-only page at `abi.STARTUP`. Arguments and grant labels there remain valid across IPC. The native wait wrapper copies the completion before returning.

Each task starts with four private page-table frames and shares supervisor mappings. Device grants may add private page tables. The kernel can access a frame through its checked supervisor alias at a fixed offset. The CPU forbids user access through that mapping. Two tasks can execute at the same virtual address because switching the CR3 register selects different page tables.

Code is executable and read-only, data is writable and non-executable, and constant data is read-only and non-executable. The kernel also makes its physical alias of a read-only user page read-only, then restores write permission when releasing the frame. Local translation-cache entries are invalidated on those permission changes.

## Reading an ELF segment

The program headers in an ELF file tell the loader which bytes need memory and what the CPU may do with them. For example, `readelf -Wl build/echo.elf` on a development build shows the following layout. Sizes can change with the compiler.

| Virtual start | Permissions | Contents |
|---|---|---|
| `0x40000000` | Read and execute | Code, including the entry point |
| `0x40001000` | Read only | Constant data |

Each `LOAD` row begins on a new 4 KiB page, so constants need no execute permission. Both rows in this build have equal file and memory sizes. A program with uninitialized global data can instead have a larger `MemSiz` than `FileSiz`. [Init](../../user/init/main.odin) clears its staging page before copying the bytes present in the file. The rest starts at zero, without storing those zeros in the archive.

The firmware interface and its map-key rules are defined in the [UEFI specification](https://uefi.org/sites/default/files/resources/UEFI_Spec_Final_2.11.pdf).
