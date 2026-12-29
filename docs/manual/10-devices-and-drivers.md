# 10 · Devices and drivers

A driver turns an operation such as “read block 12” into commands for a particular device. Zosimos runs the storage, keyboard and display drivers in user space. The kernel controls access to device registers, memory and interrupts. Some platform operations, including timer setup and interrupt routing, remain in the kernel.

A device can move data directly to or from RAM using **direct memory access** (DMA). The CPU’s page tables limit what a program can reach with CPU instructions. Limiting a device’s own memory accesses requires separate hardware support. The current QEMU profiles trust the devices and their drivers.

Source: [`kernel/pci.odin`](../../kernel/pci.odin), [`kernel/device.odin`](../../kernel/device.odin), [`kernel/display.odin`](../../kernel/display.odin), [`kernel/virtio_gpu.odin`](../../kernel/virtio_gpu.odin), [`user/console`](../../user/console/main.odin), [`user/keyboard`](../../user/keyboard/main.odin), [`user/block`](../../user/block/), [`user/display`](../../user/display/), [`shared/virtio/pci.odin`](../../shared/virtio/pci.odin).

## 10.1 The device model

- **One trusted boot owner.** The [kernel](../../kernel/pci_claim.odin) pins the eligible functions to critical init. Only init can ATTACH to a building child. Each function has at most one direct driver. The fixture uses a separate task for each role. See [shared hardware ownership](../design/topics/b-hardware/10-device-discovery-and-drivers.md#shared-hardware-ownership).
- **Boot discovery.** The [boot walk](../design/topics/b-hardware/10-device-discovery-and-drivers.md#diagnostic-boot-walk) reads conventional PCI configuration on a single PC or Q35 root, including configured bridges. It supports at most 32 buses and 128 functions. Invalid or incomplete topology disables PCI grants. Run `make test-pci` to compare guest inventories with QEMU.
- **Driver availability.** [ADR 149](../design/decisions.md#149--stage-essential-boot-drivers-before-firmware-exit) requires all essential driver dependencies in the [offline set](03-boot.md#offline-driver-availability). The paired image verifies the complete set before leaving firmware. A staged build still needs an authorized match and a fresh grant.
- **Driver matching.** The [paired coordinator](../../user/hwcoord/main.odin) checks the observed functions against [compiled rules](../../shared/drivers/paired.odin). The sealed catalogue includes two keyboard executables. The coordinator prefers the 64-entry queue and can select 32 when the default is withdrawn. The keyboard verifies its mode against the read-only grant before negotiating the ring. Drivers check the grant again before programming hardware. The [pointer diagnostic](../../tools/test_pci.py) exercises a separate optional role.
- **Role grants.** [Paired Q35](../../kernel/paired_pci.odin) checks the firmware segment against the live Q35 root. It requires a unique GPU and primary keyboard. The [paired input ports](../../kernel/paired_input.odin) distinguish dormant devices from primaries. The keyboard may be behind one supported root port. Up to three data candidates can be checked for [one recorded drive](14-storage.md#how-a-disk-becomes-available). The read-only boot device never receives a driver grant.
- **The kernel owns interrupt and bus-master configuration.** Drivers program their device through its registers. The kernel writes the PCI command register and MSI or MSI-X configuration.
- **Trusted DMA.** There is no IOMMU enforcement yet. A driver that programs its device to DMA can reach any physical memory. The release kit and diagnostic VMs both trust these drivers and their devices. The [hardware profiles](../design/hardware-profiles.md#processor-and-platform-requirements) require enforced DMA and interrupt remapping for development and production qualification.

### Driver supervision

[Desktop startup](../../user/init/desktop.odin) requires both the keyboard protocol reply and an active grant for that driver and device lifetime. On the paired grid the [kernel](../../kernel/boot_status.odin) also checks the display control and active grant in that same admission operation. If a driver answers while its grant is only prepared, the grid stays offline. The Bochs display can still mirror a serial shell. [On input service exit](../../user/init/reports.odin), init rechecks the keyboard grant without allocating a temporary endpoint. If the check fails, stop graphical input recovery. The check adds no work to individual key events.

In the [paired kit](../../user/init/hardware.odin), init starts temporary storage before requesting a selection. It sends only role observations, opened-volume evidence, grant states and a fresh session to the coordinator. A private probe services launches and provider exits while waiting. Init checks the reply, role, session, build and lifetime and polls for coordinator exit before requesting each direct grant. At commitment the kernel rechecks the coordinator’s full Control generation, reserved role and live state alongside the claim, build, eligible mode and device lifetime. A clean pre-issue loss lets init abort the inert child and rematch only that role. A possible hardware effect ends this retry path. The block issuer must answer and have an active grant before init starts the disk provider.

Critical init keeps the Q35 claim. A coordinator exit invalidates the selection. A replacement receives a new session and current grant states. It cannot reassign devices. Three starts share reserved capacity. After exhaustion, active drivers continue and the launcher warns that new attachments are disabled. Losing init stops the system. Neither a coordinator timeout nor an abandoned grant permits DMA reuse.

In the [diagnostic supervision boot](../../tools/test_pci.py), critical init retains its driver controls and the only group claim. A separate [coordinator](../../user/hwcoord/main.odin) receives a snapshot with a session and request number. It has no archive, driver controls or device grants. [Init’s probe](../../user/init/driver_probe.odin) reserves restart capacity before starting the pointer and limits the coordinator to three starts.

Init holds the first coordinator’s reply and terminates it before applying the result. The original tablet and keyboard must deliver input before a replacement starts. Init rejects the old reply and checks both healthy drivers. During a second outage init terminates the pointer driver and collects its one-use exit. It acknowledges the exit only after verifying quarantine and accepts a fresh assessment of the keyboard. The keyboard must deliver another key pair.

[Reconciliation](../../shared/drivers/supervision.odin) compares each reply with the current binding, [kernel grant](07-system-call-reference.md#private-build-extensions), readiness and retained exit. An active grant alone cannot establish a working service. A quarantined grant still prevents reuse. The probe waits at test barriers. The paired kit uses the same executable source with a separate startup protocol. [Independent ownership](../design/decisions.md#148--separate-driver-ownership-from-coordination) still needs hardware isolation and supervised owner replacement.

## 10.2 Device grants

`ATTACH(control, slot, driver, lifetime)` requires a nonzero [lifetime](../design/topics/b-hardware/10-device-discovery-and-drivers.md#live-device-references) from init’s read-only boot view. The slot selects a permitted role. The lifetime names the observed function for this boot. The [kernel](../../kernel/device.odin) checks both before probing a BAR or granting access. A copied number cannot authorize a caller. An observed device outside the trusted set cannot be attached. A second direct role on the same child is refused. Paired direct attachment also needs a [private selection record](07-system-call-reference.md#private-build-extensions).

The paired build uses logical roles independent of physical addresses. Roles 5–7 index storage candidates, 8 the GPU, 9 the primary keyboard and 11 the optional pointer. The [private inventory](../../shared/abi/pci.odin) assigns roles 2 and 3 to the standby keyboard and pointer respectively. Modern Virtio block, QEMU NVMe and a [separate SATA controller](../design/decisions.md#sata-data-disks) qualify as paired data controllers. The paired kernel ignores the SATA controller built into Q35, any behind a bridge and any that shares its device with other functions. The Bochs row and the mapping from slot number to `00:SS.0` apply to the fixed-slot diagnostics.

| Role slot | `driver` | Device accepted | Result |
|---|---|---|---|
| 4 | 0 | QEMU Bochs display (`1234:1111`, class display) | [Boot display grant](#103-the-boot-display-grant) |
| 5, 6, 7 | 0 | Modern virtio-blk (`1af4:1042`, BAR4), Intel ICH9 AHCI (`8086:2922`, BAR5) or QEMU NVMe (`1b36:0010`, BAR0) | Storage driver grant |
| 5, 6, 7 | control of that slot's driver | — | Exchange page only, for the filesystem provider of that volume |
| 8 | 0 | Modern Virtio-GPU (`1af4:1050`, class display) | [Virtio-GPU grant](#104-the-virtio-gpu-grant) |
| 9 or paired standby 2 | 0 | Modern virtio-input (`1af4:1052`, class `0900`, 16 KiB BAR4) | Keyboard driver grant, no exchange page |
| 11 or paired standby 3 | 0 | Modern virtio-input (`1af4:1052`, class `0902` or `0980`, 16 KiB BAR4) | Pointer driver grant, no exchange page |

**Admission.** The [kernel](../../kernel/device.odin) checks the unreserved frame budget and launch headroom before sizing a BAR. Input requires ten frames for the grant, including eight DMA pages. Storage also needs an exchange page. The GPU adds its backing and page tables. MSI-X adds one supervisor page table. A reserved interrupt handle cannot be taken by a later grant. On the single active CPU the budget check and allocation run without an intervening allocator. [Paired display admission](../../kernel/paired_budget.odin) holds 11 frames for a pending keyboard and 11 for **each** pending disk candidate in polling mode. An additional available frame permits a disk’s interrupt mode. The hold expires after ten seconds, survives a coordinator replacement without renewal and confers no authority. Consumption, refusal or final admission releases the corresponding hold. It covers hardware frames only. Init [holds the launch frames separately](09-init-and-supervision.md#paired-startup-capacity) before the display attaches.

**Register checks.** [Paired Q35](../../kernel/paired_pci.odin) uses read-only profiles for fixed devices. Check complete aligned BARs, root and bridge windows, other functions including unclaimed devices, scanout, firmware, RAM and live grants. Unknown nonzero memory BARs exclude their maximum naturally aligned extent. Recheck stable headers in parent order at issue and activation. Only the separate fixed-slot fixtures retain reversible sizing probes. Virtio maps 16 KiB, AHCI maps 4 KiB and NVMe exposes the first 8 KiB of a 16 KiB region. Keep the full MSI-X table and pending bits outside user mappings. An issued DMA slot stays quarantined on exit or abort.

**Driver mapping** at `0x48000000` (see [Memory](04-memory.md#47-special-windows)):

| Address | Contents |
|---|---|
| `0x48000000` | The register BAR, uncached. For NVMe only the first 8 KiB, which excludes the MSI-X table. |
| `0x48010000` | Eight zeroed, pinned DMA frames. The info page lists device addresses. |
| `0x48020000` | `abi.Device_Info`, read-only: the first 256 bytes of PCI configuration space, the eight DMA addresses, the BAR index and the mapped size. |
| `0x48021000` | A 4 KiB exchange page (storage devices only). One page follows for each further volume the driver serves, three in total. |

**Address use.** Access a queue through `abi.DEVICE_DMA + index * abi.PAGE`. Program the device with `info.dma[index]` after [checking the complete range](../../shared/abi/dma.odin). Only the kernel translates a physical RAM frame to a supervisor pointer. Register addresses come from a separately validated BAR and map uncached. The trusted paths currently use identity DMA below 256 MiB. CPU pages and tables can reside above 4 GiB. No driver derives DMA addresses by casting CPU pointers.

**Activation.** ATTACH enables memory decoding and leaves bus mastering and legacy INTx disabled. The final 24 bytes of the read-only page hold the [private offer](../../shared/abi/pci.odin), giving its version, total DMA pages including GPU backing and reserved vector count. The driver checks the offer against its [compiled resource modes](../../shared/drivers/resources.odin) and calls [PCI_ACTIVATE](07-system-call-reference.md#private-build-extensions). The kernel rechecks the live function, register and interrupt configuration and exact mode before enabling bus mastering. No ordinary I/O requests go through this check. These are trusted drivers with writable registers and no DMA remapping.

**Provider mapping.** `ATTACH(provider, slot, driver_control, lifetime)` verifies the current storage driver and the same lifetime as the storage grant, then maps **only** one exchange page into the provider. Bits 8 and up of `slot` choose the page. The provider always sees it at `0x48021000`. The kernel allocates the second and third page on first use and keeps them with the device. A provider can exchange one block at a time with its driver but cannot touch registers, DMA pages or another volume’s page.

## 10.3 The boot display grant

[`attach_display`](../../kernel/display.odin) maps the firmware framebuffer for one display service. It requires all of the following:

- A valid display descriptor in the boot handoff.
- The Bochs display at `00:04.0` with memory decoding enabled and a 32-bit prefetchable BAR0 of exactly 64 MiB.
- The framebuffer base equal to BAR0, aligned to its size, at or above 2 GiB and below `0xfec00000`, with the pitched image inside the BAR.
- No other display owner and no Virtio-GPU grant.

The kernel maps the pitched scanout (stride × height × 4 bytes, rounded up to pages) at `0x60000000`, writable, non-executable and uncached. BAR2 (device registers) is never mapped, bus mastering is not enabled, and no interrupt is routed. At START the kernel puts the width, height, stride and pixel format into this task's startup record. Every other task sees zeros there.

## 10.4 The Virtio-GPU grant

The common [attachment path](../../kernel/device.odin) uses [`gpu_backing`](../../kernel/virtio_gpu.odin) for two trusted Q35 images. The grant has a version specific to each build.

- Requires a modern Virtio-GPU with a 64-bit, 16 KiB BAR4 and no boot display owner. The serial diagnostic uses `00:08.0`. The paired build checks the selected GPU against its [register profile](../../kernel/paired_pci.odin).
- Reserves **8 MiB** for the serial image or **16 MiB** for the paired grid, zeroes those frames and maps them at `0x60000000` as the scanout backing store.
- Describes those frames as at most 128 contiguous physical ranges in an `abi.GPU_Info` record (version 1 or 2 respectively) on the info page. If the backing needs more ranges, the kernel returns the temporary frames before publishing the grant.
- Maps BAR4 and eight DMA frames as for storage drivers.
- Logs `Zosimos kernel: trusted virtio GPU attached` and, at exit, `… detached`.

Only the [timing experiment](16-testing.md#testing-display-timing-feedback) also checks for a plain shared-memory device at `00:0a.0`. The kernel checks the identity, revision, class, memory decoding, alignment, size and disjoint placement of BAR2. Version 3 adds the 8 KiB mapping to the display grant, with a read-only host page at `0x48022000` and a writable guest page at `0x48023000`. The driver checks the protocol marker before writing. There is no separate attachment right, interrupt or DMA grant. Without this device the same image uses version 2.

The backing and DMA pages are never returned to the allocator, and init never restarts this service.

## 10.5 Interrupts

**Host window notices.** The paired launcher can connect a separate [notice link](../../kernel/host_notice.odin) at `0x2f8` on IRQ3 (vector 35). It lets the input service acknowledge host focus loss even when ordinary device queues are busy. The keyboard driver can take over during recovery. See [private grants and routing](07-system-call-reference.md#private-build-extensions).

**COM1.** The console receives an Interrupt capability (`os.com1_irq`). The kernel sets a pending flag when IRQ4 arrives. The console observes it with WAIT_ANY and clears it with REARM_SERIAL, which also unmasks IRQ4 at the PIC. Closing the capability masks IRQ4 again.

**MSI and MSI-X (Q35 only).** Input and paired graphics require an interrupt. Storage has an approved polling mode when no route is available, including on PC. A malformed or unsafe interrupt layout fails attachment even for polling.

1. At attachment, the kernel checks the PCI capability list and reserves a handle slot and any MSI-X mapping cost. A route requires the calibrated local APIC timer.
2. At activation, the kernel installs the reserved supervisor-only MSI-X mapping and programs entry 0 for vector `48 + device index`. AHCI can use MSI. The calling driver receives the waitable Device_IRQ handle.
3. Closing the handle disables the route. Only the active driver can call `DEVICE_IRQ(0)` to reopen it. A polling grant cannot add a route this way.

The kernel ignores late vectors for disabled routes or detached drivers. The driver waits on that handle with WAIT_ANY and calls `DEVICE_IRQ(handle)` to clear the pending flag. The paired GPU requires MSI-X on vector 52. The serial GPU diagnostic uses bounded polling.

The [Virtio block driver](../../user/block/virtio.odin) checks the used ring to decide whether its request completed. The interrupt flag does not identify a request. It can still be set from an earlier completion. The driver's [relative wait](../../user/block/main.odin) of 10 ms can also expire at the very next [global tick boundary](05-tasks-scheduling-interrupts.md#58-readiness-and-timeouts), even if only a fraction of a millisecond has elapsed. After either result the driver polls the ring. If polling runs long it sleeps until the next tick boundary. A block interrupt can set the pending flag during that sleep. The driver resumes when the scheduler checks the elapsed sleep deadline.

## 10.6 When a driver exits

When a driver exits or faults, or init aborts its launch after attachment, the kernel detaches that driver. Interrupt setup and teardown recheck the same boot record used for the grant. On a match the kernel disables the interrupt, memory decoding and bus mastering during teardown. On a detected mismatch it skips writes to the changed function. Either way it clears the direct driver assignment. Init retains the boot claim. A matching record cannot prove continuity after an unnoticed replacement. Hotplug is unsupported. The register mapping disappears with the address space. **DMA frames, the info page and the exchange page are quarantined until reboot**, because the device might still complete a transfer into them. For the same reason a DMA role cannot be attached again during this boot. The [Bochs display](#103-the-boot-display-grant) uses a pixel-only mapping and can be reassigned after teardown.

### Local recovery before exit

The [block driver](../../user/block/main.odin) allows one retry per Virtio read. A matching error completion costs no reset. Each unresolved transfer, including a retry, must finish a checked local reset before the driver can reuse its buffers. A failed reset or a third unresolved transfer stops the driver. The [paired GPU driver](../../user/display/scanout_pair.odin) may recover once and rebuild the image. Before resetting and again after acknowledgement, both ask the kernel to check the original grant. The [reset wait](../../shared/virtio/pci.odin) is bounded by elapsed time and poll count. The limits are two seconds for Virtio block and one second for the display. Failure leaves the old queue unavailable for reuse. Neither path can request a [shared PCI reset](../design/topics/b-hardware/10-device-discovery-and-drivers.md#reset-authority).

## 10.7 Serial console

The [console](../../user/console/main.odin) drives the 16550 UART at `0x3f8`. It is essential on serial boots.

**When COM1 is absent.** The [paired launcher](../../tools/mvp_vm.py) disconnects the serial console. On a paired startup refusal the [kernel](../../kernel/boot_status.odin) checks that the UART scratch register retains two different values and restores its original byte. If the check fails, [init](../../user/init/main.odin) keeps supervising storage without starting a console or shell. Check the [launcher report](../guides/getting-started.md#if-the-desktop-never-appears) for the cause. The private window link cannot accept shell commands.

With a working UART, a line ending lets the shell report the error and accept the next command. The [serial test](../../tools/test.py) checks that neither part of a line containing raw `0xff` bytes executes and that the next line works.

**Grants.** `os.serial` (Port), `os.com1_irq` (Interrupt), optionally `os.boot_display` (PRESENT on the display service), a `diagnostics` grant and, briefly, `os.console_setup` (CONSOLE_READY on init).

**Setup.** 115,200 baud, 8 data bits, no parity, one stop bit, FIFOs enabled. It sends CONSOLE_READY without offers and closes setup. It watches INIT_LOG when its output queue can accept a complete diagnostic.

**Loop.**

1. Disable UART interrupts and rearm IRQ4.
2. Move received bytes into the 512-byte input queue while there is room, and transmit from the 512-byte output queue while the transmitter is empty.
3. Enable the UART's receive interrupt if the input queue has room and its transmit interrupt if output is pending.
4. Publish readiness: READ when input is queued, WRITE when output has room.
5. Wait for its receive capability or the interrupt. Serve one call: READ, WRITE or DISPLAY_READY.

**Protocol** (on any endpoint holding the method):

| Method | Request | Reply |
|---|---|---|
| READ (1) | One byte encoding capacity − 1 (so 1–256) | 0 and 1–256 bytes, or WOULD_BLOCK |
| READ (1) | `01 01` to start a fresh input interval | Clear the console’s input queue. Return 0 with no data. Bytes still in the UART can arrive later. |
| WRITE (2) | 0–256 bytes | The number of bytes queued (possibly a prefix), or WOULD_BLOCK if none fit |
| DISPLAY_READY (6) | Empty, one PRESENT offer | 0. Used only by a replacement display service. |

If the input queue fills, the console stops draining the UART until a client reads. Sustained input can then overrun the hardware FIFO. Accepted WRITE bytes are also drawn on the display if one is connected (see [Graphics](11-graphics-and-display.md#113-console-mirroring-and-display-recovery)).

## 10.8 Common virtio setup

[`shared/virtio/pci.odin`](../../shared/virtio/pci.odin) prepares modern virtio PCI devices for the keyboard and Virtio-GPU drivers:

1. Parse the vendor capabilities in the configuration copy to find the common, notify and device-specific register windows inside the mapped BAR, with bounds checks.
2. Reset the device and wait for the reset to complete, then set ACKNOWLEDGE and DRIVER.
3. Require `VIRTIO_F_VERSION_1`, accept only that feature, and set FEATURES_OK.
4. Configure queue 0: size, descriptor table, available ring and used ring in DMA pages 0, 1 and 2, and either MSI-X vector 0 or the "no interrupt" flag.
5. After the driver fills its descriptors, set DRIVER_OK.

The block driver has its own equivalent in [`user/block/virtio.odin`](../../user/block/virtio.odin) that additionally negotiates FLUSH.

## 10.9 Keyboard driver

The [keyboard driver](../../user/keyboard/main.odin) owns one Q35 `virtio-keyboard-pci` device. The default primary sits at `00:09.0`.

- **Setup.** Requires its MSI-X interrupt, queue 0 with 64 descriptors (32 for the approved short keyboard build), and an input device whose EV_KEY bitmap includes Enter, A and Space. Each descriptor points at one 8-byte event buffer in DMA page 3.
- **Events.** It reads completed events in order, reposts their buffers and keeps the first key event (type EV_KEY with value 0 release, 1 press or 2 repeat). Further events stay in the device ring until the consumer reads.
- **Protocol.** Init checks KEY_READY (21) and the [active keyboard grant](#driver-supervision) at startup. An empty KEY_EVENT (20) request returns a packed 12-byte report containing the generation and Linux key code and value, or WOULD_BLOCK. The [expiry request](../code/abi.md#messages-and-services) sends byte `0x01` for one snapshot of the prefetched key plus completed events, at most 65 keys under one generation (33 on the short build). KEY_RESET (22) discards the prefetched event and completed ring entries visible at the boundary, then returns the next generation.

On the paired desktop, Vulkan and Zosimos GTK provide a [primary tablet and a spare](../../tools/mvp_vm.py). QEMU GTK omits both. Init attempts to start the primary tablet after essential admission. The dormant tablet and keyboard are on separate marked root ports. The [keyboard hold](07-system-call-reference.md) then protects eight new low DMA pages, a grant page and two page tables if all eleven pages fit. The existing reservation protects the launch slot, control and image across exit. No standby driver starts at boot. On confirmed loss, init asks the live coordinator about just that role. Interrupts 54 and 55 belong to the standby keyboard and pointer respectively. Grants, DMA buffers and interrupt routes from a retired device stay out of use. See [input recovery](12-terminal-and-input.md#128-recovery).

On the desktop only the input service holds KEY_EVENT and KEY_RESET. No window receives the device or a raw keyboard grant.

On the normal pointing path the [tablet driver](../../user/pointer/main.odin) sends complete reports to the [input service](../../user/compositor/device_input.odin). The scene checks hits against the displayed windows. The [pointer diagnostic](16-testing.md#virtual-pointer) instead uses an observer and a tablet or mouse at `00:0b.0`. Both drivers use the [same queue implementation](../../shared/virtio/input.odin). Each owns a distinct device mapping, DMA buffers and interrupt notification. The keyboard uses vector 51, the paired GPU retains 52 and the pointer uses 53. The pointer checks the advertised axes and primary button, then offers complete reports to an observer with separate read grants for each device.

## 10.10 Block drivers

Each [`block`](../../user/block/main.odin) process drives one controller and serves every recorded volume behind it, up to three. Init checks all candidates and keeps only the drivers it needs. The paired guest supports Virtio, NVMe and [separate SATA controllers](../design/decisions.md#sata-data-disks). Its launcher attaches a Virtio disk, or a SATA one on request.

| Controller | Details | Transport code |
|---|---|---|
| virtio-blk | Requires VERSION_1 and FLUSH, rejects read-only devices. One 8-entry queue. Each request is a three-descriptor chain: header, 4 KiB data page, status byte. Two resets per driver lifetime. A read may be retried once. Never repeat writes or flushes. | 1 |
| AHCI (SATA) | Checks every implemented port. A recorded disk can move between ports. Uses command slot 0 and one PRDT entry per port. IDENTIFY must report 48-bit LBA and FLUSH CACHE EXT. Logical sectors of 512 bytes (eight per block) or 4,096 bytes. Uses READ/WRITE DMA EXT and FLUSH CACHE EXT. The nominal rotation rate selects the media class. | 2 unknown, 3 HDD, 4 SSD |
| NVMe | One admin and one I/O queue pair of eight entries. Serves several namespaces through one queue pair. Uses namespace 1 for a VM-assigned serial or the recorded namespace for an NVMe identity. Requires 512-byte or 4 KiB logical blocks without metadata. Uses Read, Write and Flush. | 5 |

### Block command authority

A filesystem requests block numbers relative to its volume. The **issuer** is the driver that turns those requests into commands addressed to the actual disk. [Init](../../user/init/storage.odin) gives it a [private grant](../../shared/storage/block.odin) with the device lifetime and, for each recorded volume, the expected drive, capacity, disk layout, starting block, length and rights. A provider restart cannot change those bounds.

1. **Controller.** Before activation the driver compares the lifetime with the kernel’s read-only device page. Reusing a PCI address does not establish that a device observation is current.
2. **Drive.** Virtio uses a device ID request. [SATA and NVMe](../../user/block/drives.odin) use Identify commands. A blank serial cannot match. The VM launcher can supply a serial that follows the host file across controller types. A transport-specific record can also require a model and, on NVMe, a namespace number and identifier.
3. **Capacity and layout.** The reported capacity must match in native sectors. The range must fit and hold 45 to 16,384 blocks of 4 KiB for the [v1 volume format](14-storage.md#145-the-v1-disk-format). Ordinary workspaces use a raw image. For a GPT grant, the [layout checker](../../user/block/layout.odin) reads the primary and backup tables, checks their identifiers and checksums and verifies the selected partition’s start and available length. The [diagnostic](../../tools/test_drives.py) keeps the boot disk separate.

The [issuer](../../user/block/range.odin) checks the operation, rights, relative index and request ID before releasing the caller. It translates each accepted request once into the final sector address and count. Virtio uses 512-byte sectors. SATA and NVMe use one or eight logical sectors per block. A changed capacity after Virtio reset stops the driver. The provider never owns the queues or command descriptors.

**Several volumes.** The driver answers init with one bit per volume: held, refused, or reported by more than one of its own drives. Init connects a volume only if exactly one controller holds it and none refused or repeated it. A candidate that never answers could hold any of them, so init then connects none. Volume *i* has its own method, `BLOCK`+*i*, and its own exchange page, and the kernel gives each provider only its own. The driver runs one command at a time and keeps separate results. Two volumes on one drive need two GPT partitions that do not overlap, or neither is used.

Normal images continue to grant the whole of each separately provisioned data device. The boot medium stays read-only. This mechanism depends on the [trusted issuer](../design/decisions.md#146--protect-boot-storage-at-command-submission) and trusted boot configuration. It cannot yet identify the actual boot source or protect a combined system disk.

**Block protocol** (method `BLOCK` = `0x424c4b` plus the volume’s index, value replies, 24-byte request of three 64-bit words `op`, `index`, `id`):

| `op` | Meaning |
|---|---|
| 0, 1, 2 | Submit a read or write relative to the granted range, or flush with index zero. Writes and flushes require write authority. `id` must be greater than every earlier request ID. For a write, the data is taken from the exchange page at submission. The driver replies 0 **before** touching the device, then performs the transfer. |
| 3 | Reconnect with index zero after a provider restart. Replies with the granted block count and rewrites the request to `{rights, transport, last id}`. The provider reports a read-only volume for rights 1 and permits normal service for rights 3 if the data is healthy. Any uncollected completion is discarded. |
| 4 | Collect the completion for `id` with index zero. Replies 0 or the storage I/O error. For a read, the data is now in the exchange page. |

Any AHCI or NVMe error, or a virtio failure after two resets, takes that drive’s volumes out of service until reboot. The driver withdraws their methods and continues with its other drives if the failed one has provably let go of the data page. Otherwise, or if nothing is left to serve, it exits.

The driver publishes readiness for `BLOCK` when a submitted request completes. On Q35 the [provider](../../user/filesystem/disk.odin) uses [one seven-second deadline](../design/decisions.md#025--publish-complete-saves-and-preserve-volume-bindings) for submission, readiness and collection together. It collects a matching reply if the reply won the race with cancellation. The mount handshake has the same limit and the entire mount has a fifteen-second ceiling.

There is one outstanding request per volume. If ownership is unresolved at timeout, the provider takes the volume offline and stops using its exchange page. An accepted command can still complete. The [driver](../../user/block/main.odin) holds the result and refuses new submissions with BUSY until collection or reconnect. An offline provider cannot grant the [shutdown barrier](../design/decisions.md#078--require-a-live-storage-barrier-before-guest-power-changes).

## 10.11 Display service

The [display service](../../user/display/main.odin) owns the pixel mapping and accepts PRESENT requests ([Graphics](11-graphics-and-display.md#111-the-display-protocol)). The build selects the backend and presentation mode.

- **Boot framebuffer** (Bochs development image). Writes pixels directly to the uncached mapping, converting RGB to the scanout's channel order and never touching pitch padding.
- **Virtio-GPU 2D** (serial diagnostic, `VIRTIO_GPU`). At start it sends fenced control-queue commands: GET_DISPLAY_INFO, RESOURCE_CREATE_2D (B8G8R8X8), RESOURCE_ATTACH_BACKING with the physical ranges from the grant, and SET_SCANOUT. Output 0 must be enabled, at least 640 × 480, and fit in the 8 MiB backing (1920 × 1080 fits, 3440 × 1440 does not). After writing each rectangle to the backing store it sends TRANSFER_TO_HOST_2D and RESOURCE_FLUSH for that rectangle. One command is outstanding at a time. A failed or unconfirmed command makes the service exit rather than reuse queue memory.
- **Paired Virtio-GPU 2D** (release kit, `GPU_GRID`). [Two separately backed resources](11-graphics-and-display.md#paired-scanout) share a control queue and one MSI-X wakeup handle. Each uses a fixed 1920 × 1080 layout even if the host window changes the preferred size. The device must confirm reset before the driver can clear an old queue and rebuild it.
