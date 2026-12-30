# 3 · Boot

This chapter follows the machine from the firmware to the first instruction of `init`. Two components run before any user program: the UEFI loader, which still has firmware services, and the kernel, which owns the machine after `ExitBootServices`.

```mermaid
sequenceDiagram
    participant FW as OVMF firmware
    participant L as Loader (BOOTX64.EFI)
    participant K as Kernel
    participant I as init (ring 3)
    FW->>L: efi_main(image handle, system table)
    L->>FW: open boot volume, allocate memory
    L->>FW: read KERNEL.ELF, BOOT.TAR, BOOT.CRC
    L->>L: validate kernel and init ELF, check CRC32
    L->>L: place kernel in physical runs, linked at virtual 64 MiB
    L->>FW: query GOP mode, final memory map
    L->>L: read ACPI tables (MCFG, FADT, MADT)
    L->>FW: ExitBootServices(map key)
    L->>K: jump to kernel entry, RDI = Boot record
    K->>K: CPU tables, memory, PCI walk, timers, init address space
    K->>I: iretq into user_main
```

## 3.1 Responsibilities

| Stage | Parses | Trusts | Hands over |
|---|---|---|---|
| Firmware | The FAT volume | Itself | The loader image, boot services, configuration tables |
| [Loader](../../loader/main.odin) | ELF headers of the kernel and `init`, the ustar index, ACPI tables, the GOP mode | Firmware and boot media | A versioned [`Boot`](../../shared/abi/abi.odin) record with page recipes, never firmware pointers |
| [Kernel](../../kernel/main.odin) | Only the `Boot` record and the UEFI memory map | The loader | A running `init` task with read-only access to the bundle |
| [Init](../../user/init/main.odin) | The `apps` index and bundled executables | Validated boot set | Services and applications with explicit grants |

The boot volume contains files. The kernel needs memory mappings. The loader bridges that gap by turning the executable file (ELF) for `init` into a list of segments with addresses, sizes and permissions. Init parses subsequent bundled programs. For an installed application a [private loader process](../code/storage.md#installed-command-selection) reads the selected build and sends the plan and page data to init. The kernel maps pages without parsing ELF or tar.

## 3.2 The UEFI loader

[`efi_main`](../../loader/main.odin) runs with firmware boot services available. Before firmware exit, a failure prints `loader: REASON` on COM1 and returns an error to the firmware.

1. **Print `Zosimos loader`** by writing bytes directly to port `0x3f8`.
2. **Require NX.** CPUID leaf `0x80000001` must report the execute-disable bit. Otherwise: `NX required`.
3. **Open the boot volume.** The Loaded Image protocol identifies the device the loader came from. Its Simple File System protocol opens the root directory. Otherwise: `cannot open boot volume`.
4. **Reserve memory.**
   - Use `AllocateMaxAddress` for loader data below 256 MiB. Reserve 4 MiB each for kernel input and archive, a page for the boot record, 128 KiB for the map and up to 160 pages for transition tables. Paired Q35 uses 64 pages when the initial low memory map fits the small profile through 96 MiB. The version 3 handoff carries the size. Every allocation and mapping must fit the final checked layout.
   - Reserve kernel backing separately after parsing the file. The 8 MiB kernel window limits virtual addresses. The pages at physical 64 MiB can be occupied.
5. **Read and validate the kernel.** `KERNEL.ELF` must fit in 4 MiB. [`read_file`](../../loader/uefi.odin) reads up to the capacity and then tries one more byte to prove it reached the end of the file. The ELF must pass the [acceptance rules](#33-elf-acceptance-rules) with every segment between 64 MiB and 72 MiB. Otherwise: `missing or unreadable kernel` or `invalid kernel ELF`.
6. **Read and check the bundle.** `BOOT.TAR` (at most 4 MiB) and the 4-byte `BOOT.CRC`. The firmware's CRC32 service must reproduce the stored value. On the paired kit also check the [offline set](#offline-driver-availability) and retry once with the complete recovery copy on failure. Other images report `damaged boot bundle` on a failed check.
7. **Validate init.** The [tar reader](#34-boot-bundle-reader) finds the member named `init`. It must pass the ELF rules within the user image window (`0x40000000` up to `0x401ed000`). The resulting segment list is stored in the `Boot` record. Otherwise: `invalid init ELF`.
8. **Install the kernel.** [Placement](../../loader/placement.odin) first requests a whole page-rounded segment. On shortage halve the request and repeat for the remainder, up to 32 runs in total. Copy each part and zero through the last page. Report `kernel placement unavailable` if the image cannot fit.
9. **Capture the display.** Look up the first Graphics Output Protocol instance and copy its current mode (see [3.6](#36-display-discovery)). The loader never changes the mode.
10. **Exit the firmware**, up to three attempts. Each attempt fetches the memory map into the reserved buffer, [validates](../../shared/abi/placement.odin) allocation coverage, disjointness, version, segment permissions and exact run order, rebuilds temporary tables, reads the ACPI metadata again (see [3.7](#37-platform-discovery)) and calls `ExitBootServices` with the map key. A stale key (EFI_INVALID_PARAMETER) triggers another attempt. Any other failure, or three stale keys, prints `firmware handoff failed`.
11. **Check the paired CPU.** After firmware exit, the [paired loader](../../loader/entry.asm) requires CPUID leaf 1 to report x87, TSC, MSR, local APIC, FXSR, SSE and SSE2. It rejects CR4.LA57, FSGSBASE, PCIDE, OSXSAVE, SMAP, PKE, CET and PKS. These can change paging or access rules or expose state the scheduler cannot switch. On failure the loader reports BC and halts. Firmware services are gone. The check assumes a working x64 UEFI environment capable of running the loader itself.
12. **Enter the kernel.** [Assembly](../../loader/entry.asm) masks interrupts, clears the direction flag, enables NX and supervisor write protection, clears global translations and switches CR3. One identity-mapped jump page reaches the linked entry. The paired loader can choose between two fixed sites in the same image. It refuses if both overlap linked kernel pages. RDI carries the supervisor address of the boot record.

All loader page allocations are EfiLoaderData. On success the kernel treats them as reserved for the whole boot, so the kernel image, the bundle, the memory map and the handoff stay valid. If the loader rejects an image, it closes the boot directory and frees its pages before returning. This lets a boot manager try another image without inheriting those allocations. A failed `ExitBootServices` attempt can leave firmware partially shut down. The [retry test](../../tools/test_uefi.py) covers rejection before that boundary.

### Booting through a menu

Zosimos has its own x64 UEFI loader. The [firmware boot manager](https://uefi.org/specs/UEFI/2.11/03_Boot_Manager.html) can launch it directly. A UEFI build of [GRUB](https://www.gnu.org/software/grub/manual/grub/grub.pdf#page=85) can also start that same EFI application with `chainloader`. In either case Zosimos opens the filesystem identified by the loaded image and loads the kernel itself.

The [diagnostic image](../../tools/bundle.py) is a FAT volume with the x64 fallback path `\EFI\BOOT\BOOTX64.EFI`. The loader reads `KERNEL.ELF`, `BOOT.TAR` and `BOOT.CRC` from the volume root even if the EFI application moves. **Do not copy this layout over an existing EFI system partition or write the image to a system disk.** It can replace another loader or destroy the disk layout. The VM uses read-only boot media and [trusted devices](15-security-model.md#152-trusted-base). Physical installation, authenticated boot and shared-disk protection remain open.

## 3.3 ELF acceptance rules

The loader and init share one [ELF reader](../../shared/image/image.odin). It accepts only what Zosimos produces:

- 64-bit, little-endian, ELF version 1, type `ET_EXEC`, machine x86-64.
- Header and program header sizes match the 64-bit layouts. The program header table is 8-byte aligned and lies inside the file.
- No `PT_DYNAMIC` or `PT_INTERP` segment. There is no dynamic linking.
- At most **eight** nonempty `PT_LOAD` segments. Empty ones are ignored.
- Each loaded segment's file range lies inside the file, its memory size is at least its file size, it starts on a 4 KiB page boundary inside the permitted window, and its permissions are exactly **R**, **RW** or **RX**. Writable-and-executable is rejected.
- Segments do not overlap. Because every segment starts on a fresh page, no page is shared by two segments with different permissions.
- The entry point lies inside the file-backed bytes of an executable segment.

The result is an `abi.Image`: the entry point and up to eight `{address, source, file_size, memory_size, flags}` recipes.

## 3.4 Boot bundle reader

[`image.find`](../../shared/image/image.odin) reads only the flat archives built by [`bundle.py`](../../tools/bundle.py):

- A key is 1–99 bytes with no NUL and no `/`. The stored name must be NUL-terminated right after the key.
- Every member must be a regular file (type `0`) with no ustar name prefix and an 11-digit octal size that fits in the archive.
- Reading stops at the first zero header block.
- A key that matches **two** members is ambiguous and returns nothing.

### Offline driver availability

[ADR 149](../design/decisions.md#149--stage-essential-boot-drivers-before-firmware-exit) requires all essential routes for the supported profile to be in memory before firmware exit. A moved installation may need a different storage controller or keyboard. The OS selects drivers against current devices and must retain enough boot content to restart essential services even if storage disappears.

The [paired builder](../../tools/bundle.py) requires a closed, acyclic list of services and apps. It packages both supported block routes in one driver, the GPU, keyboard, selection rules and defaults, supervision, mount policy, providers and desktop in one flat archive. No external device firmware files are needed. The build puts SHA-256 digests of the exact kernel and archive in the EFI application. The trust boundary includes the builder, EFI application, firmware and launcher. The CRC alone cannot authorize a change. This profile has no authenticated firmware chain.

Before exiting firmware the [loader](../../loader/main.odin) verifies both digests and the archive CRC and parses the essential service images. On failure it retries the whole set from `SAFE.ELF`, `SAFE.TAR` and `SAFE.CRC`, using the same pages. C1 reports use of that mirror. C2 stops before the kernel if neither set verifies. Both copies share a medium, EFI application and generation. This covers an interrupted component copy. Losing the medium or updating the EFI application requires separate recovery.

The [kernel](../../kernel/memory.odin) retains the full 4 MiB archive reservation through reboot. [Init](../../user/init/main.odin) can replace the coordinator and filesystem provider from this read-only source even when a mount is unavailable. DMA drivers remain subject to quarantine. See [the offline test](../../tools/test_offline.py).

## 3.5 The boot handoff

The loader fills one page with an [`abi.Boot`](../../shared/abi/abi.odin) record. The kernel checks `magic` and `version` before reading anything else.

| Field | Meaning |
|---|---|
| `magic` | `0x4f44494e4f533031`. Read as ASCII from the high byte, the hex digits spell `ODINOS01`, a remnant of the project's former name. |
| `version` | [`abi.BOOT_VERSION`](../../shared/abi/origin.odin) combines loader layout 3 in the upper 32 bits and native ABI 22 in the lower 32 bits. Both must match. |
| `memory_map`, `map_size`, `stride` | Physical address, byte length and descriptor stride of the final UEFI memory map. |
| `info`, `raw`, `raw_size`, `tables` | Physical handoff, kernel input and transition table locations, with the file length in bytes. |
| `table_pages` | Number of pages reserved for transition tables. The [placement checks](../../shared/abi/placement.odin) use this count to validate the allocation. |
| `map_version`, `run_count`, `runs` | Descriptor version 1 and a bounded list of linked addresses, physical bases and byte counts. |
| `bundle`, `bundle_size` | Physical address and length of `BOOT.TAR` in memory. |
| `kernel`, `init` | Two `Image` records: entry point, segment count and up to eight segment recipes each. `source` addresses point into loader memory. |
| `local_apic` | The local APIC address from the MADT, or zero. |
| `ecam` | The PCIe ECAM base from the first MCFG allocation if that covers segment 0 from bus 0, or zero. Zero means that the loader found no usable base. It does not identify the machine. |
| `pm_timer` | The ACPI PM timer I/O port from the FADT, or zero. |
| `cpus` | Number of enabled processor-local APIC entries in the MADT. Recorded but not yet used by the kernel. |
| `display` | An [`abi.Framebuffer`](../../shared/abi/framebuffer.odin): base, byte size, width, height, stride in pixels and format (RGBX = 1, BGRX = 2). All zero when there is no usable linear display. |
| `origin` | [Boot origin evidence](#boot-origin-evidence) from the volume opened by the loader. |

### Boot origin evidence

The [loader](../../loader/origin.odin) uses the device handle on which it opened the root directory. That device can differ from the one carrying a boot manager. It snapshots the UEFI device path and Block I/O geometry before reading the kernel and bundle and checks them again after the reads. A changed observation invalidates the record. Firmware handles and pointers stay in the loader.

The [private record](../../shared/abi/origin.odin) holds a single complete path of up to 256 bytes including its end node. On a partition, the loader asks firmware for the whole disk at the preceding path, checks the returned path exactly and records its length and geometry. The partition node carries the starting block and length. Each block count uses the corresponding logical block size. Media IDs only help detect a change during the reads.

Only init receives this record through the [bootstrap PCI view](../../shared/abi/pci.odin). A missing, malformed, oversized, unsupported or conflicting observation cannot establish an automatic binding. Independent diagnostic boots can still run. A captured observation alone grants no access.

In [the UEFI tests](../../tools/test_uefi.py), init passes a copy and three PCI observations to a [separate process](../../user/origin/main.odin) without hardware capabilities. It accepts a direct device under one ACPI PCI root, a supported Virtio block controller in slot 5, 6 or 7 and either the whole medium or one GPT partition node. It returns a candidate lifetime. On paired Q35 the [selector](../../shared/drivers/paired.odin) requires the direct path to the observed transitional Virtio boot function and a 64 MiB whole device with 512-byte sectors. A missing or ambiguous match withholds data storage. Installation identity still depends on the [trusted image pair](14-storage.md#148-placement-and-host-tools). See [ADR 147](../design/decisions.md#147--preserve-the-origin-of-the-opened-boot-volume) for the required live checks.

## 3.6 Display discovery

[`boot_display`](../../loader/graphics.odin) inspects the current GOP mode without switching it. It accepts only 32-bit linear modes with pixel format 0 (red first, reported as RGBX) or 1 (blue first, BGRX). Bit-mask formats and blit-only modes produce an empty descriptor. The shared [`valid_framebuffer`](../../shared/abi/framebuffer.odin) check requires a nonzero 4-byte-aligned base, no address overflow, nonzero width and height, a stride at least the width, and enough bytes for every pitched row. It avoids multiplying untrusted dimensions.

The kernel rejects a handoff whose descriptor is nonempty but invalid. A valid descriptor is only metadata: the kernel never maps those pixels for anyone until init requests the diagnostic display grant for a specific PCI device (see [Devices](10-devices-and-drivers.md#103-the-boot-display-grant)).

## 3.7 Platform discovery

[`platform`](../../loader/acpi.odin) reads ACPI tables while the firmware mappings are still valid. Every table must lie inside a memory-map region of type ACPI reclaim, ACPI NVS or boot services data, be at most 64 KiB and have a correct checksum.

1. Find the ACPI 2.0 configuration table. Check the `RSD PTR ` signature, both RSDP checksums and the 36-byte length.
2. Walk the XSDT's 64-bit entries.
3. **MCFG.** Record the ECAM base for segment 0 starting at bus 0. The paired build requires a single aligned allocation through bus 255. The [kernel](../../kernel/paired_pci.odin) checks it against the enabled Q35 PCIEXBAR before granting a device.
4. **FACP**: record the PM timer port if it lies between 1 and 65535.
5. **APIC (MADT)**: record the local APIC address and count enabled processor-local APIC entries. A malformed entry list clears `local_apic` and adds none of its processors to the count.

Each handoff attempt calls `platform` with the same `Boot` record and the newest memory map. It first clears `ecam`, `local_apic`, `pm_timer` and `cpus`, then reads the tables again. Nothing found in an earlier attempt is kept. With at most one table of each kind, a missing or rejected MCFG, FADT or MADT leaves only its own fields at zero. Without a valid RSDP and XSDT all four stay zero.

**Duplicate tables.** There is no rule for these yet. Processor counts add up across every MADT, while each MADT that passes the table checks replaces the address. A malformed second MADT can therefore leave a zero address next to the first one's count. Do not rely on either value when a machine has more than one.

The Q35 timer needs `ecam`, `local_apic` and `pm_timer`. [Section 3.10](#310-interrupt-controllers-and-timers) covers what happens without them and what its serial message shows.

**Two different retries.** The loader repeats these steps itself when firmware rejects a map key. The GRUB case in [`make test-uefi`](16-testing.md#161-suites) never gets that far. Its first loader returns an error because the kernel file is missing, and GRUB then starts another copy with a new record. The [host tests](../../loader/acpi_test.odin) call `platform` repeatedly on one record with synthetic tables. No test makes firmware reject a map key.

## 3.8 Kernel entry

The kernel is linked at virtual address 64 MiB. [`_start`](../../arch/x86_64/cpu.asm) disables interrupts, loads a 64 KiB static stack and calls [`kernel_main`](../../kernel/main.odin):

1. Log `Zosimos kernel: firmware exited`.
2. `setup_cpu` (see [3.9](#39-cpu-setup)).
3. Validate the handoff: magic, version, and either an empty or a valid display descriptor. Otherwise `PANIC: bad handoff`. On paired Q35 require a complete segment-zero aperture (C5 if absent) and live root agreement (C6 on mismatch).
4. [`memory_init`](../../kernel/physical.odin) rechecks the physical map, handoff and recipes before building permanent tables and the frame stack. C7 indicates an unusable handoff or memory layout. See [Memory](04-memory.md).
5. Record and log the display descriptor.
6. [`discover_pci`](../../kernel/pci.odin): walk PCI configuration space once and record each function. Nothing is activated.
7. [`init_timer`](../../kernel/task.odin): program the legacy interrupt controllers and the PIT.
8. [`local_timer`](../../kernel/clock.odin): on Q35, try to replace the PIT with a calibrated local APIC timer. Log `Zosimos kernel: Q35 local timer` on success. The paired kernel also [checks interrupt delivery](#310-interrupt-controllers-and-timers) and halts if either step fails.
9. [`bootstrap`](../../kernel/task.odin): build `init` (see [3.11](#311-the-first-task)).
10. Log `Zosimos kernel: starting init` and enter the scheduler with `dispatch`, which does not return.

**What the PCI step prints.** Normally nothing. If the walk fails, the kernel logs `Zosimos kernel: PCI inventory full, grants disabled` or `Zosimos kernel: invalid PCI topology, grants disabled` and continues without device grants. Only the diagnostic kernels built for [`make test-pci`](16-testing.md#161-suites) list every function.

## 3.9 CPU setup

`setup_cpu` prepares a single processor for ring 3 programs.

**Segments.** A static GDT holds:

| Selector | Descriptor |
|---|---|
| `0x08` | 64-bit kernel code |
| `0x10` | Kernel data |
| `0x18` (used as `0x1b`) | User data, privilege 3 |
| `0x20` (used as `0x23`) | 64-bit user code, privilege 3 |
| `0x28` | 64-bit task state segment |

**Task state segment.** RSP0 points at the top of the 64 KiB kernel stack, so every entry from ring 3 lands there. IST1 points at a separate 16 KiB emergency stack. The I/O permission bitmap offset lies beyond the segment limit, so user code has no direct port access.

**Interrupt table.** All 256 interrupt gates mask interrupts on entry. Only vector 128 (`int 0x80`) is callable from ring 3. The double fault (vector 8) switches to IST1. The [two spurious vectors](05-tasks-scheduling-interrupts.md#56-traps-and-interrupts) return directly. Every other stub pushes a zero error code when the CPU does not supply one, pushes the vector number and jumps to the common [`trap_entry`](05-tasks-scheduling-interrupts.md#56-traps-and-interrupts).

**Control registers.** EFER.NXE enables no-execute pages. CR0.WP makes the kernel honour read-only pages. CR0.MP is set and CR0.EM and CR0.TS are cleared. CR4.OSFXSR and CR4.OSXMMEXCPT enable `fxsave`/`fxrstor` and SSE exceptions. `fninit` resets the x87 unit.

These are the only control bits that `setup_cpu` changes. It keeps every other bit of EFER, CR0 and CR4 as the firmware left it. Only the paired loader checks the inherited CR4 settings listed in [3.2](#32-the-uefi-loader).

**Not enabled yet.** `setup_cpu` does not turn on SMEP, SMAP, PCID or XSAVE. The [hardware profiles](../design/hardware-profiles.md#processor-and-platform-requirements) set targets for later qualification. The serial test guests run with all four off:

- SMEP, SMAP and XSAVE are required for both standard development and production.
- PCID and INVPCID are required for production and optional for standard development.

## 3.10 Interrupt controllers and timers

The kernel sets up its clock before building init. PC uses 10 ms turns. Q35 with its local timer uses 375 µs turns and a separate 1 ms limit for a synchronous chain. The legacy tick remains 10 ms.

**PC (PIT).** `init_timer` remaps the two 8259 PICs to vectors 32–39 and 40–47, masks every line except IRQ0, and programs PIT channel 0 with divisor 11,932 (about 100 Hz). Each tick arrives as vector 32.

**Q35 (local APIC).** `local_timer` takes over only when the handoff reports an ECAM base, a PM timer port and the local APIC at `0xfee00000`, and the APIC base MSR shows an enabled xAPIC at that address. It then:

1. Maps the APIC registers uncached at `0x30000000` (supervisor only).
2. Enables the APIC with spurious vector `0xff`, sets LINT0 to ExtINT so the PIC can still deliver COM1, and selects divide-by-16.
3. Measures changes in local timer counts and timestamp counter cycles across at least 35,795 PM timer ticks (about 10 ms). Each pair of counter reads sits between two PM readings. The kernel uses the midpoint and retries an individual sample if the gap exceeds 50 µs. A host pause can stretch the interval between two otherwise valid samples beyond 100 ms. In that case the kernel discards both and tries one fresh pair within the original polling budget. A second interval over 100 ms ends calibration.
4. Masks all PIC lines, including IRQ0, and configures the APIC timer in one-shot mode on vector 32. The paired kernel tests delivery before the scheduler takes over.
5. Logs `Zosimos kernel: Q35 local timer`.

**Paired Q35 admission.** The paired kernel requires calibration and [an interrupt from a real one-shot alarm](../../kernel/clock.odin) before starting init. It arms a 1 ms alarm, opens short interrupt windows with the PIC masked and checks for vector 32, a drained count and a later counter value. Spurious vectors 39 and 255 preserve the zero result and leave the original alarm and timeout in place. A 100 ms reference check and a finite loop prevent a dead timer from hanging the probe. A long host pause can cause refusal. A successful test establishes one wakeup, with no guarantee against subsequent hardware failure.

**Without COM1.** The [paired launcher](../../tools/mvp_vm.py) receives fixed guest stage bytes through QEMU's diagnostic port at 0xe9. Two bytes, D8 and D9, are [requests about a protected disk](07-system-call-reference.md#private-build-extensions) and carry operands. D3 and D4 say that Zosimos itself is ending the VM. Clock calibration and wakeup failures stop before init or storage. A [display or keyboard refusal](11-graphics-and-display.md#paired-scanout) leaves storage under supervision. A [memory shortage](09-init-and-supervision.md#paired-startup-capacity) has its own code (CE) and normally refuses before the display is attached. Init requests BA with both driver controls before launching the input service or sessions. The kernel reports admission only if both grants are still active. The launcher continues watching until the [first focused prompt](../design/decisions.md#104--ship-one-paired-kit-with-two-host-windows) is confirmed with BD or a failure is reported. The watch remains active after BD. A kernel panic (D6), fatal kernel exception (D7) or essential service exit (BB) stops the session. Only the host draws that warning. A guest acknowledgement cannot establish delivery to the host monitor. See [the user instructions](../guides/getting-started.md#if-the-desktop-never-appears) for explicit refusals and a separate warning about silence.

**Serial diagnostic.** The unpaired kernel keeps the PIT path if calibration fails. A Q35 started with `pit=off` then has no tick even if a shell answers over serial. The COM1 line `Zosimos kernel: Q35 local timer` confirms calibration only. [The serial suite](16-testing.md#163-the-guest-test-harness) checks that line, a blocking deadline and worker overlap.

The scheduler arms the timer for the earliest required wakeup or remaining quantum. It can reuse a suitable alarm. During indefinite idle it disarms the local timer while the timestamp counter keeps advancing. The PIT on PC keeps ticking.

| Vector | Source |
|---|---|
| 0–31 | CPU exceptions |
| 32 | Scheduler tick: PIT IRQ0 or local APIC timer |
| 35 | Paired host window notifications (IRQ3) when the [private link](10-devices-and-drivers.md#105-interrupts) is present |
| 36 | COM1 (IRQ4) through the PIC, unmasked once the console first calls REARM_SERIAL |
| 39 | Primary PIC spurious interrupt. Keep IRQ7 and the IRQ2 cascade masked. |
| 48–55 | MSI or MSI-X for Q35 [device roles](appendix-a-reference-tables.md#interrupt-vectors), including the standby keyboard and pointer |
| 128 | System call (`int 0x80`) |
| 255 | Local APIC spurious interrupt on Q35 |

## 3.11 The first task

[`bootstrap`](../../kernel/task.odin) builds task slot 0:

1. Create an address space with the extra page tables that map the bundle read-only at `0x50000000`.
2. Map each `init` segment from the loader's recipes into fresh zeroed frames, copying file bytes.
3. Install three bootstrap capabilities: `FACTORY` (slot 2) to create tasks, `PORT` (slot 3) to delegate COM1 access and its interrupt, and `FRAME_STATS` (slot 4) to read the free-frame count. Slot 1 is every task's own receive capability.
4. Prepare a startup record with the bundle size and the label `init`. A nonzero `bundle_size` is how the runtime recognizes init, which has no launch message.
5. Mark init **essential**: if it exits or faults, the kernel prints `essential service failed: init` and halts.

The scheduler then resumes init in ring 3 with interrupts enabled. Init's view of the world is described in [Init and supervision](09-init-and-supervision.md).

## 3.12 Boot failures at a glance

| Symptom on COM1 | Cause |
|---|---|
| `loader: NX required` | CPU without execute-disable. The PC profile adds `+nx` to `qemu64`. |
| `loader: missing or unreadable kernel` | `KERNEL.ELF` absent, unreadable or larger than 4 MiB. |
| `loader: damaged boot bundle` | `BOOT.TAR` missing, larger than 4 MiB, or CRC mismatch. |
| `loader: invalid init ELF` | No `init` member, or it violates the ELF rules. |
| `loader: firmware handoff failed` | The memory map changed three times or `ExitBootServices` failed. |
| `PANIC: bad handoff` | Check the magic, loader layout version, native ABI and display descriptor. Rebuild the loader and kernel together for the selected image. |
| `PANIC: invalid memory map or bundle size` | Malformed memory map or bundle over 4 MiB. |
| `PANIC: insufficient boot memory` | Too few reachable frames to build the tables or prepare initial tasks. Early metadata needs RAM below 256 MiB. |
| `essential service failed: init` | Init exited, for example because the `apps` index is missing or invalid. |
