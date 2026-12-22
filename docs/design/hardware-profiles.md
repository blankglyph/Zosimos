# Hardware decisions and verification

[ADR 024](decisions.md#024--qualify-hardware-by-profile) · Recorded 2026-12-17

**Accepted** describes the target. **Verified** means a test exercised the stated behavior on a named configuration. The current [prototype](decisions.md#002--one-reproducible-machine-shape) qualifies for neither the production nor the standard development profile yet.

**v0.1.0 scope.** [ADR 031](decisions.md#031--freeze-the-v010-mvp) uses a diagnostic x86-64 QEMU configuration. The [MVP launcher](../../tools/mvp_vm.py) exposes one virtual CPU, software rendering with bounded copies and a virtual keyboard. The display regression fixtures continue to expose four CPUs with only the bootstrap processor scheduled by Zosimos. The [graphical workflow](../manual/18-roadmap-and-limits.md#185-acceptance-test) requires a disconnected COM1. The diagnostic VM relies on [trusted devices](../manual/15-security-model.md). Full development and production qualification fall outside v0.1.0.

**[MVP execution profiles · ADR 091](decisions.md#091--qualify-graphical-performance-on-kvm).** Qualify the graphical Q35 VM with KVM and the host CPU model. Keep TCG with the max CPU model as an explicit functional option. For a given image use the same devices and resource limits in both modes. Report the accelerator and CPU model with every comparison. Keep the [physical presentation requirement](#graphics-and-display) independent of the virtualization mechanism.

## Accepted choices

| ID | Area | Direction |
|---|---|---|
| HW-01 | Modern hardware | Define hardware by discoverable capabilities. Design for multicore systems. Develop on Q35, then qualify physical Intel and AMD machines. Normal development and production must work without BIOS, VGA text, fixed serial ports, PS/2, PIC, PIT or HPET. |
| HW-02 | Instruction set | x86-64-v3 for native applications. Use optional faster paths only when the processor and OS support the required state. Keep early boot safe before enabling that state. |
| HW-03 | Architecture | One source tree, shared native API and release version, architecture-specific implementations and separate 64-bit binaries. Start with x86-64. Choose the AArch64 baseline when selecting a future port. |
| HW-04 | Processor system features | Use the production and development requirements below. Keep processor protection mandatory in both. |
| HW-05 | Platform | Require hardware-enforced DMA and interrupt isolation in production and standard development. Allow explicit diagnostic fixtures for bring-up. |
| HW-06 | Mobile support | Select processor architecture, hardware platform and form factor independently. Share the kernel, services and application framework. Defer specific mobile hardware ports. |
| HW-07 | Unified memory · Design objective | Support shared, discrete and hybrid memory. Share authorized buffers when suitable, account for physical allocations once and allow device-local placement and copies when needed. |
| HW-08 | Minimum memory | Size by workload. Target an 8 GiB desktop without mandatory swap. Budget graphics dynamically and preserve memory for critical services. |
| HW-09 | Minimum storage | Size by workload. Target 32 GiB available for a desktop installation. Support one HDD, SATA SSD or NVMe SSD and configurable mixed-drive placement. |
| HW-10 | Graphics, resolution, memory | Qualify graphics by profile. Require accelerated composition on production desktops, scale per display and budget graphics memory dynamically without a dedicated VRAM minimum. |
| HW-11 | Graphics API, Vulkan version, surface transport | Use native presentation with shared buffers and bounded copies. Require Vulkan 1.3 for the first accelerated compositor and prefer 1.4. Preserve the option of an independent Zosimos rendering API. |
| HW-12 | GPU driver strategy | Use native user-space device services with selective reuse. Keep each implementation replaceable by a completely custom Zosimos driver. |
| HW-13 | GPU hardware | Stage support across virtual, integrated and discrete GPUs. Start with Virtio-GPU 2D. Test Venus, then qualify the Radeon 780M and RTX 5060 Ti as physical references. |
| HW-14 | Display server and compositor, recovery, focus, keyboard, input service placement | Use one system compositor, replaceable shells and guaranteed services. Recover from live clients and saved layout. Default to explicit focus. Offer physical keys and composed text through a [dedicated input service](decisions.md#034--run-a-dedicated-input-service-per-graphical-session). |
| HW-15 | [Hardware acceleration](#hardware-acceleration) | Support general-purpose GPU compute and qualify media acceleration. Require profiling and measured end-to-end benefit for each optimization across CPU, GPU and specialized hardware. |
| HW-16 | [Hardware changes and installation portability](#moving-an-installation) | Keep a working installation usable across repeated component changes and moves between compatible PCs. Reassess capabilities on each machine and protect the ability to move back. |

## Moving an installation

**Target.** A person can shut down, replace a component or move the drive containing Zosimos and their data to another supported PC, select it for boot and continue offline. They can edit a document, shut down and take the drive back. Keep the installation, compatible apps, preferences and committed work without reinstalling, rebuilding a boot image or preparing a hardware profile on the old machine. A failed motherboard must not make the old machine a prerequisite for recovery.

**Copies and recovery.** Follow [ADR 126](decisions.md#126--bind-storage-to-the-selected-installation) for a replacement drive, a restored installation or several attached copies. Continue on the selected drive when its origin and protected layout are clear. Keep unresolved separate storage offline without blocking unrelated work.

**Changes in either direction.** Discover the current hardware at boot and reassess affected devices on supported live changes. Recheck dependencies even when the replacement occupies the same slot. Choose usable drivers, memory budgets, display modes, input routes and application features for the current capabilities. Reuse preferences when valid. Keep windows reachable when a display disappears. A temporary downgrade must not erase preferences or the ability to use a better device when it returns.

**Limits.** Normal startup requires a compatible system build, boot path, essential drivers, resources and protection. Explain missing capabilities and offer safe recovery where available. An incompatible application should leave its data accessible through an authorized compatible alternative. Preserve [volume bindings](decisions.md#025--publish-complete-saves-and-preserve-volume-bindings). Never adopt another PC's disks or infer permission from a matching identifier. A move must respect authentication and any machine-bound protections. Reestablish live grants on the destination. Cold moves and live removal have different safety requirements.

**Current scope.** The [Q35 round trip](../../tools/test_hardware_move.py) exercises a separate read-only boot image and writable data image, a fixed data slot and two controller types. Single-drive installation, general hardware discovery, physical moves and protected credential recovery remain open.

## Processor and platform requirements

**Q35 guest power.** The [kernel](../../kernel/power.odin) checks the Q35 host bridge, ICH9 LPC and power management base against the firmware timer. Only the supported QEMU grid uses the fixture's S5 encoding and reset control. [Guest tests](../../tools/test_grid.py#L2215) cover an in-process reboot and power-off after [storage preparation](decisions.md#078--require-a-live-storage-barrier-before-guest-power-changes). Physical machines require separate platform discovery and qualification.

These mechanisms apply to the x86-64 PC. Future SoCs need equivalent protection and suitable discovery, interrupt and timing mechanisms.

| Capability | Production PC | Standard development |
|---|---|---|
| Execution and protection | v3, NX, CR0.WP, SMEP, SMAP, PAT, PGE, 2 MiB page capability, SYSCALL/SYSRET capability | Same |
| Extended state | Require XSAVE/XRSTOR. Enable OSXSAVE and required XCR0 state before v3 code. Initialize and preserve x87, SSE, AVX and every other enabled state component on every scheduling CPU. | Same |
| Interrupts and time | x2APIC, RDTSCP, validated invariant TSC and TSC-deadline timer | x2APIC and RDTSCP. A validated alternative clock and local APIC one-shot timer are allowed. |
| Address-space switching | PCID and INVPCID | Optional, with correct invalidation in both paths |
| Boot and discovery | Native 64-bit UEFI, usable memory map, ACPI XSDT, MADT, FADT, MCFG and applicable DMAR or IVRS. GOP for PC desktops. | Same platform checks. Headless tests can omit the display. |
| I/O | PCIe ECAM, MSI-X preferred or MSI for supported interrupt-driven PCI devices | Same |
| Isolation | Enforced DMA domains, interrupt remapping with source validation, fault reporting and safe revocation | Same, including virtual devices |

**[Absolute deadlines](decisions.md#045--wait-for-events-until-an-absolute-deadline).** Use the same monotonic time base for runtime readings and kernel waits. Elapsed time must advance through ordinary idle. An interrupt prompts a clock check. Report live readiness, [each closed endpoint](decisions.md#050--report-each-closed-endpoint-in-a-wait) and deadline expiry independently. [ABI 16](../code/abi.md#waitable-events) uses a calibrated timestamp counter on single-CPU Q35, including [indefinite idle](../manual/05-tasks-scheduling-interrupts.md#58-readiness-and-timeouts). PC uses the periodic PIT.

**[Timer interrupts](decisions.md#046--arm-the-timer-for-the-earliest-required-wakeup).** On diagnostic Q35, arm the local timer for the earliest required wakeup across absolute waits, the running task’s remaining quantum, tick sleepers and clock maintenance. Retain a suitable alarm and validate the clock and live waits on every firing. Preserve unused CPU time and the tick schedule across early alarms. The [local timer](../../kernel/clock.odin) rejects [slow calibration samples](../manual/03-boot.md#310-interrupt-controllers-and-timers) at boot, rounds up to hardware counts and rechecks long waits at the counter limit.

**[Deadline dispatch](decisions.md#047--allow-one-early-rotation-per-quantum).** On the first deadline that makes a waiter runnable during a task’s quantum, rotate in equal-priority order. Save the running task’s remaining CPU time and used opportunity together. Later expirations wake waiters without forcing a second early rotation in that quantum. Dispatch promptly from idle. The [scheduler](../../kernel/task.odin) scans all watches before selecting a task.

**[CPU allowance](decisions.md#048--preserve-the-cpu-allowance-across-blocking).** Preserve the remaining quantum and early-rotation flag across blocking, including a wait that takes the CPU into idle. Elapsed time advances while the task waits. Its CPU allowance stays unchanged. [Controlled tests](../../kernel/clock_test.odin) exercise the per-task balance.

**[Kernel time](decisions.md#049--charge-system-calls-to-the-calling-task).** On Q35 charge direct system call work to the caller. Stop task accounting at timer or device interrupt entry. Keep the elapsed clock advancing during handlers, dispatch and idle. The [trap path](../../kernel/task.odin) charges through syscall completion or parking. The [contention test](../../tools/test_contention.py) compares worker progress, scheduler scans and keyboard traffic.

**[Synchronous handoffs](decisions.md#053--bound-direct-handoffs-during-synchronous-calls).** Tune the task quantum and the elapsed limit for an entire call chain separately for each profile. Include an active limit in the earliest wakeup. The current Q35 kernel uses a 375 µs turn and a 1 ms chain limit. PC keeps 10 ms turns with ordinary round robin. Keep the [10 ms tick and APIC calibration interval](../../kernel/clock.odin) independent of both. Retain the PC periodic PIT baseline.

**CPU eligibility.** Validate the complete baseline on every CPU eligible to run applications. Expose optional extensions only where the OS can preserve their state across scheduling and migration. Keep the loader and early diagnostics usable before feature enablement. A required processor capability does not by itself select a syscall entry path or page size.

**PCI discovery.** Under [ADR 131](decisions.md#131--keep-pci-ownership-checks-in-the-kernel), the kernel establishes the roots, paths, resource conflicts and isolation boundaries needed for grants. Retain unsupported functions where they affect ownership. Match and manage drivers in user space. The diagnostic [boot walk](../../kernel/pci.odin) uses legacy configuration ports on one known root and checks bridge bus ranges. It cannot establish isolation groups, prove boot origin or qualify the ECAM requirement.

**[Driver selection](decisions.md#132--select-drivers-from-approved-declarations).** Make essential drivers, declarations and reviewed defaults available offline. Match approved builds against current capabilities and revalidate the selected driver before exposing its services. An approved preference survives a move only as a preference. It cannot override missing capabilities or authorize device access. Require verified retirement before trying another build after hardware effects. The [Q35 selection diagnostic](../../tools/test_pci.py) exercises one fixed pointer role.

**[Live references](decisions.md#133--identify-live-pci-functions-by-lifetime).** Bind every proposal to one observed function lifetime. Rebuild affected references when continuity is lost or uncertain. Check authorization and protection independently at the grant. Moving an installation always starts a new inventory. The [static fixture](../../kernel/pci.odin) can reject stale references after a detected change. It cannot observe every replacement or revoke live hardware access on loss.

**Device ownership.** Fail normal startup with a diagnostic when a mandatory feature is unavailable. Leave an unsafe device unavailable if the rest of the system can still be protected. Give each independently isolatable group one security owner. Start with DMA denied, map only explicitly granted buffers through the IOMMU and keep interrupt routing and source checks in the kernel. Drivers receive notification capabilities.

**[Shared hardware](decisions.md#134--keep-one-security-owner-per-isolation-group).** Allow separate user-space drivers under the same claim only when every direct driver is trusted for the whole group. Restrict each driver to its own function grants. Account for unclaimed peers and check reset effects independently of group membership. On another machine, establish the actual isolation boundaries again before restoring any driver selection. The [diagnostic claim](../../kernel/pci_claim.odin) binds eligible functions to init for a single boot and assumes a trusted fixture. It provides no evidence of hardware isolation.

**[Recovery resets](decisions.md#138--coordinate-resets-across-affected-owners).** Verify the effect of each reset method on the current machine. Require a safe stopping point from every affected healthy service and independent containment of failed participants. Recheck scope, grants and outstanding effects before execution. Prefer local recovery. Withhold a shared reset if effects cannot be controlled. Separate emergency isolation from restarting a device. Keep the trusted diagnostic limited to local protocol recovery.

**Driver exit.** Quiesce or contain the device, stop interrupt delivery, revoke DMA mappings, complete translation and interrupt-cache invalidations and account for outstanding transactions before reuse. Quarantine resources if safe reclamation cannot be established.

**Diagnostic mode** is explicitly selected. Keep x64 UEFI, ACPI and PCIe discovery on the PC target. The small serial VM and trusted devices without remapping remain useful as bring-up fixtures. Never silently enter diagnostic mode or give untrusted drivers unrestricted DMA. Advertising IOMMU capabilities in QEMU alone cannot qualify a configuration.

## Capacity targets

These are design targets for qualification. The memory column is installed RAM. The storage column is space available to Zosimos, including installation and operating headroom. A development VM running the full desktop should exercise the desktop workload and budget.

| Profile | Minimum RAM | Minimum available storage |
|---|---:|---:|
| Diagnostic VM | 256 MiB | 256 MiB |
| Development VM | 2 GiB | 8 GiB |
| Headless | 2 GiB | 8 GiB |
| Future phone | 6 GiB | 32 GiB |
| Future tablet | 8 GiB | 32 GiB |
| Laptop or desktop | 8 GiB | 32 GiB |
| Workstation | 32 GiB | 128 GiB |

For daily desktop use, target 16 GiB RAM or 24 GiB with unified memory and a 256–512 GB drive. Use 4 GiB RAM for ordinary development VM runs. Measure actual usable RAM after hardware reservations. Keep swap and hibernation optional. Budget for working installations, rollback, update staging and recovery. Prefer NVMe then SATA SSD for active work and HDD for archives, subject to the user's [placement policy](../guides/storage.md#choose-drives-and-placement).

### Implications for implementation

- **Memory.** Use checked 64-bit physical addresses and sizes. Discover discontiguous memory and exclude reserved ranges. Budget graphics and pinned device allocations dynamically against usable RAM, preserving capacity for critical services. Avoid a fixed graphics carve-out unless hardware requires one.
- **Shared buffers.** Grant CPU and device mappings independently. Reuse an allocation across authorized clients and devices when placement permits. Charge its physical bytes once, track usage by application and device, synchronize ownership changes and perform cache maintenance on non-coherent systems. Require completion before reuse. Allow device-local copies when sharing is inappropriate.
- **Storage.** Use GPT for PCs, 64-bit block addressing and 4 KiB native filesystem blocks. Discover physical alignment. Support 512-byte logical sectors, including 512e, and native 4 KiB sectors. Require reliable flush or equivalent persistence and the same recovery guarantees across supported media. Plan for multiple outstanding requests in production.
- **Updates.** Budget for both system and [application rollback](decisions.md#027--manage-installations-in-user-space). Confirm peak space on each affected volume before staging. Keep the working installation intact on failure. Capacity should scale with available hardware beyond the small diagnostic images.
- **Efficiency goals.** The review proposed an idle desktop below 1 GiB excluding graphics buffers and reclaimable caches, below 1.5 GiB with ordinary graphics allocations, and a standard installation below 4 GiB. Measure these against a documented workload before using them as acceptance limits.

## Hardware acceleration

**HW-15.** Choose where to run a workload by measuring what users gain in responsiveness, throughput, energy per task or resource use. A faster calculation can still delay an edit if it occupies the GPU when the compositor needs it. Qualify the hardware and measure the benefit of each optimization separately.

| Workload | Accepted direction | Examples to evaluate |
|---|---|---|
| Desktop graphics | Require accelerated composition for [production desktops](#graphics-and-display). Compare each optimization with the best applicable software path. | Scaling, glyph rendering, compositing changed regions |
| General-purpose compute | Let applications and services submit computation independently of a window or display. Start with Vulkan compute behind user-space libraries and device services. | Batched image processing, signal transforms, matrix operations, local inference |
| Multimedia | Qualify encode, decode and processing separately for each supported format and device. Compare dedicated media engines, GPU and CPU at equivalent quality. | Playback, video calls, recording an authorized window |
| OS services | Evaluate individual operations. Keep scheduling, IPC, fault handling, permission checks, boot and essential recovery independent of accelerators. | Bulk indexing, compression, large transfers |

**Backend choice.** Start with Vulkan compute to reuse graphics drivers and shader tools. Check compute queues, features, limits and precision independently of [presentation](#graphics-api-and-vulkan-baseline). Ordinary clients can use libraries without handling Vulkan objects. Keep backend commands out of kernel calls, grants and window protocols. Allow other APIs and specialized hardware such as neural processing units (NPUs), digital signal processors (DSPs) and DMA copy engines where the evidence warrants them. No particular engine is required across all profiles.

**Protection and progress.** Apply [device isolation](#processor-and-platform-requirements), [buffer accounting](#implications-for-implementation) and [GPU client isolation](#gpu-driver-strategy) to accelerated work. A compute grant conveys no display or capture rights. Bound outstanding work and memory per client. Preserve input, presentation and recovery under sustained compute load. On cancellation, client exit or device loss, discard stale results. Reuse memory only after all readers and device operations have stopped accessing it. Quarantine allocations when safe reclamation is uncertain.

### Evidence for each optimization

1. **Profile the task first.** Identify the bottleneck on a named configuration with representative inputs. Check whether avoiding work or improving the algorithm resolves it. Establish a competitive CPU baseline, including applicable SIMD and multicore paths. Define the intended benefit, acceptable result quality and regression limits before comparing candidates.
2. **Measure the complete operation.** Use isolated experiments with matched inputs and repeated runs. Include startup, queueing, copies, synchronization and result delivery. Compare small and large jobs, cold and warm runs, idle and loaded conditions. Record variation, tail latency, throughput, CPU and device use, peak memory and energy per task as relevant. Qualify physical devices independently of VM results.
3. **Check competing work and failures.** Measure key-to-visible-edit latency and missed frames during sustained background work on graphical systems. Verify results against a reference, including any agreed numerical tolerances. Reject regressions outside the declared limits and any loss of correctness, isolation, security, data integrity or recovery.
4. **Decide per workload and configuration.** Implement only when the profile and repeatable end-to-end improvement justify the ongoing maintenance and recovery costs. If benefits depend on input size or placement, measure where the choice changes before adding dispatch logic. Keep the baseline when evidence is missing, inconclusive or negative. A required capability stays unqualified until an implementation passes.

**Status.** The [grid compositor](../../user/compositor/surface.odin) composes on the CPU. The [paired Virtio-GPU 2D grid](decisions.md#087--present-complete-images-through-virtio-gpu-2d) switches between two complete images. The serial diagnostic updates a single resource. Accelerated composition, general-purpose GPU compute and media acceleration remain unimplemented and outside v0.1.0.

## Graphics and display

Keep display control, composition and application rendering separate. This lets a headless VM run the same services and a recovery terminal run before acceleration is available. A shared-memory GPU can meet the desktop target. A discrete GPU still needs a working Zosimos driver.

| Profile | Display and rendering target |
|---|---|
| Diagnostics and recovery | Headless or any usable framebuffer. Allow software rendering. |
| [Graphical MVP](decisions.md#031--freeze-the-v010-mvp) | Sustain 60 Hz at 1920 × 1080 during continuous terminal updates in the supported QEMU window. Show complete frames. Measure input latency separately. |
| Development | Headless tests remain valid. Target 1280 × 720 or better for graphical tests, preferably 1920 × 1080. |
| Production desktop and laptop | Qualify at 1920 × 1080 or equivalent workspace, 60 Hz class, 8-bit RGB channels, sRGB, synchronized presentation and hardware-accelerated composition. Allow usable smaller modes. |
| Future mobile | Use native panel resolution, high-DPI scaling, rotation and hardware composition. |

**[MVP qualification · ADR 089](decisions.md#089--verify-presentation-by-displayed-content).** Match distinct updates through the interactive VM to the host window at the measured mode. Check lost updates, long intervals, input latency, focus, recovery, progress and idle cost in software. The [ten-minute check](../manual/18-roadmap-and-limits.md#181-the-v010-release) passed on the tested KVM host with the interactive X11 Vulkan presenter. The [X11 counter](../manual/16-testing.md#comparing-window-updates-with-the-x11-refresh-counter) cannot certify scanout. Require independent physical evidence for later hardware claims about actual refreshes, tearing and latency.

**[Host diagnostics · ADR 093](decisions.md#093--trace-host-delivery-by-content).** Follow numbered content from device commands through frontend paints and window samples. Bound the trace and compare its effect against the same workload without observation. Keep the host toolkit, its refresh estimates and its test probes out of the guest display contract.

**[Host OpenGL · ADR 094](decisions.md#094--keep-opengl-on-the-qemu-host).** The [QEMU comparison](../manual/16-testing.md#comparing-host-opengl) changes how the host presents a finished 2D image. Both frontends expose the same Virtio-GPU 2D device to Zosimos. This experiment adds no guest OpenGL support or dependency and leaves the [native Vulkan baseline](#graphics-api-and-vulkan-baseline) unchanged.

**Long-term responsiveness.** Treat 60 Hz (16.67 ms per frame) as the baseline. Aim to sustain **120 Hz (8.33 ms per frame)** and eventually **240 Hz (4.17 ms per frame)**. Each step halves the frame budget. Design input handling, scheduling, application updates, rendering, composition and presentation to keep pace together. Measure input-to-visible latency separately because queued frames can delay feedback even at a steady refresh rate.

Plan for multiple displays, ultrawide modes and independent fractional scaling. Prefer 1440p and 120 Hz or higher on desktops. HDR and variable refresh remain optional. Under HW-07 and HW-08, count a shared physical buffer once, bound outstanding work and retain headroom for critical services. Keep separate CPU and device grants even when they refer to the same bytes.

### Graphics API and Vulkan baseline

**Native services.** Define windows, surfaces, authorized buffer access, presentation and completion in Zosimos terms. An application acquires a buffer, arranges rendering, signals when its writes are complete and presents it. The allocation owner signals [release after the final use](decisions.md#085--release-each-buffer-after-its-last-use) before granting a new writer. Describe format, layout and usage explicitly. Neither shared RAM nor a CPU mapping implies device access, cache coherence or completion.

**Rendering.** Use Vulkan for the first accelerated compositor and allow applications that need direct Vulkan access to use it. Keep Vulkan objects, queue operations, synchronization primitives and shader formats inside Vulkan clients and their backend. Translate between those objects and the native presentation contract. Ordinary applications can use native graphics services without creating a Vulkan instance. Boot, recovery and headless operation have no Vulkan dependency.

**Future custom API.** A fully independent renderer may coexist with or replace the Vulkan implementation of the desktop. It must be possible to present through the same native services with its own command model, shader representation and object lifetimes. Avoid encoding Vulkan in kernel calls, shared memory grants or the window protocol. This keeps the choice open without maintaining a second API now. A future renderer would still need its own implementation and device support. Existing direct Vulkan applications would still need a Vulkan implementation.

**Vulkan qualification.** Check the device API version, features, queues and actual presentation path. Require dynamic rendering, synchronization2 and timeline semaphores. Target up to [SPIR-V 1.6](https://docs.vulkan.org/guide/latest/versions.html#spir-v) for Vulkan shaders. Where using WSI, check surface support, presentation queues, swapchain support, formats and present modes. Prefer `VK_EXT_memory_budget` when available. Keep OS memory accounting authoritative. A host driver version alone cannot qualify a guest or a native device.

### Surface buffer transport

**HW-11 transport.** Use one native presentation contract for service-allocated shared buffers and bounded copies. Prefer sharing when the producer and consumer can safely use the same allocation. Permit staging for incompatible device layouts and a bounded copy path for simple software clients. Charge the actual backing storage and limit outstanding frames per client. This accommodates unified, discrete and hybrid graphics. Both paths need equivalent isolation and lifecycle tests.

**[Buffer lifetime · ADR 085](decisions.md#085--release-each-buffer-after-its-last-use).** Scope each use to the current grant, allocation, submission and consumer. Withdraw write access before submission. Track acceptance, presentation and waitable release separately. A copied source can be released before the output appears. A retained scanout buffer can remain in use after it appears. Quarantine uncertain device uses. Discard stale completions after replacement. Never infer device access, cache coherence or completion from a shared physical address.

**[Scheduling · ADR 086](decisions.md#086--bound-each-output-to-one-pending-presentation).** Allow one submitted image awaiting presentation per output. Start with two images per window and retain only the latest ordinary redraw request. Use timing feedback from each output and measured work time to meet its deadline. Combine ready changes without waiting for a stalled window. Keep controls responsive, preserve selection identity and sleep when idle. Evaluate a spare buffer independently of queue depth.

**[MVP presentation · ADR 087](decisions.md#087--present-complete-images-through-virtio-gpu-2d).** Stage the output on a hidden Virtio-GPU 2D resource. Wait for the transfer, scanout switch and flush to finish. A successful fence confirms device work. Measure host presentation independently. The trusted Q35 fixture lacks DMA remapping and pins 16 MiB for the two images. Keep Bochs as a diagnostic baseline. The [persistent guest](decisions.md#095--qualify-paired-output-on-a-separate-persistent-candidate) uses Virtio-GPU at PCI slot 08.0 and fixes the paired output at 1920 × 1080 on startup and reset. Its graphical control uses KVM with GTK and GL disabled. Use the [installed workload](decisions.md#096--measure-the-persistent-candidate-with-an-ordinary-application) on this same boot image for visible qualification. Match demand to the measured target rate and verify [interactive delivery in software](decisions.md#089--verify-presentation-by-displayed-content). Use [host tracing](decisions.md#097--trace-the-installed-workload-on-the-host) only to diagnose delivery gaps. Keep the [separate host presenter](decisions.md#098--evaluate-a-separate-host-presenter) outside the kits and compare it at the same rate as stock QEMU. The [host Vulkan trial](decisions.md#099--screen-host-vulkan-before-interactive-qualification) changes only the test window worker. The [latest-ready trial](decisions.md#102--bound-latest-ready-presentation-on-the-host) adds a second outstanding presentation on the host only. The [MVP kit](decisions.md#104--ship-one-paired-kit-with-two-host-windows) uses the interactive Vulkan window on KVM by default. It requires host presentation timing support. GTK remains available explicitly and is the window for TCG. Only the separate [timing builds](decisions.md#101--select-ready-windows-before-staging) can receive optional clock feedback. The [scheduled experiment](../manual/16-testing.md#testing-display-timing-feedback) also changes when the guest selects a batch.

**[Bulk composition · ADR 088](decisions.md#088--transfer-window-damage-in-bulk).** Transfer validated window regions in one body submission per service boundary. Retain a complete front while its view works. Keep bitmap row reuse local to the renderer and include moved destinations in the next update. Preserve the trusted header and caret.

**[Asynchronous output · ADR 090](decisions.md#090--keep-output-staging-and-commit-asynchronous).** Service focus cancellation through both a slow CPU read and a delayed switch. Preserve the last complete image. A native driver must report the event it can actually observe and track any continuing reads after a flip. A firmware copy without timing feedback gives no tear-free guarantee.

**[Output timing · ADR 092](decisions.md#092--test-pacing-at-the-final-output-switch).** Keep refresh estimates local to the output. Test a short interruptible delay only on continuous background updates after staging. Preserve immediate input handling, skip missed slots and sleep without an idle timer. Measure actual submission, completion and visible delivery separately.

**[M3 surface storage · ADR 039](decisions.md#039--allocate-private-memory-separately-at-launch).** Back the software copy path with a bounded private RAM region allocated to the compositor at launch. Budget both windows’ front and staging images there. Preserve the executable image limit, charge the storage once and reclaim it on failure or exit. Keep this allocation independent of shared buffers and device mappings.

**[Selective redraw · ADR 036](decisions.md#036--version-terminal-snapshots-and-redraw-changed-regions).** Publish a complete first frame on each new surface. For later updates, validate changed rectangles against that surface and ensure untouched pixels match the last presented image. Rebuild the base when necessary. Keep partial and cancelled work private. The compositor includes exposed areas and overlapping windows when it recomposes changed regions for the display.

**Status.** The [Q35 experiment](../../tools/test_display.py#L280) uses one private staging image per test surface and synchronous CPU copies. It exercises bounded acquisition, complete-frame publication and release. The [bitmap grid](../manual/12-terminal-and-input.md#127-the-view) updates validated regions against the last frame acknowledged by the display. The compositor repairs staging after swaps and cancellations. Shaped and flowing views still redraw fully. The [Bochs grid compositor](../manual/11-graphics-and-display.md#116-memory-budget) holds both window pairs in private launch memory. The normal boot opens one window. Ctrl+Enter places [two full-size grids](../manual/12-terminal-and-input.md#122-wiring-on-the-normal-graphical-boot) side by side on the supported display. The [paired grid](../manual/11-graphics-and-display.md#bulk-composition) uses protected calls for renderer copies and waitable requests for output staging and commit. A separate single-CPU diagnostic exercises [waitable release](../../user/init/frame_probe.odin). Persistent qualification, dynamic budgets and accelerated composition remain open.

### GPU driver strategy

**Ownership.** Keep device policy, firmware management, queue setup, scheduling and recovery in native user-space services where protection permits. The kernel enforces hardware ownership, CPU and DMA mappings, interrupt routing and revocation under HW-05. Isolate clients within a GPU using protected contexts and checked submission. An IOMMU domain for the device alone does not establish isolation between clients using it.

**Selective reuse.** Adapt suitable components, such as a Mesa compiler or Vulkan driver, behind a device-specific interface. Keep Linux DRM calls, vendor command buffers and Mesa structures out of the kernel ABI and native presentation contract. This can save substantial compiler and renderer work. Each device family still needs integration, fault containment and qualification.

**Fully custom drivers.** A GPU service, compiler or entire driver stack may be written independently later. Preserve that option separately from HW-11. A custom driver could implement Vulkan, and a future custom API could use an existing device service. Require the same ownership, memory accounting, completion, reset and isolation tests for every implementation. Hardware may still require vendor firmware.

**Bring-up.** Maintain a diagnostic software path and qualify virtual presentation, virtual acceleration and physical hardware independently. Test both shared and discrete memory. Picking a device for the first driver does not make its hardware family or memory architecture a system requirement.

### GPU hardware sequence

Start with [Virtio-GPU 2D](https://www.qemu.org/docs/master/system/devices/virtio/virtio-gpu.html) to run deterministic display tests. Next evaluate [Venus](https://docs.mesa3d.org/drivers/venus.html) for virtualized Vulkan under HW-11. A virtual GPU limits the number of devices needed during development, but it cannot qualify a physical GPU or demonstrate unified memory behavior on real hardware.

Use the **AMD Radeon 780M** as the preferred integrated reference for sharing RAM and the **NVIDIA RTX 5060 Ti** as the first discrete reference for placement and transfer between memory pools. Their order may follow hardware availability. Repeat the same presentation, accounting, isolation and recovery tests on both. Extend coverage to AMD discrete graphics and Intel Xe, then ARM-based systems in a future port. Include hybrid systems in qualification. These reference devices set no vendor requirement for applications.

### Display server and compositor

**HW-14.** Ship one modular user-space compositor per graphical session. It serves native clients, owns surface identity and stacking, determines input targets from the scene and coordinates presentation. Keep privileged display and GPU access in the separate device services from HW-12. Applications can render their own surfaces through the HW-11 contract.

**[Terminal dimensions · ADR 038](decisions.md#038--let-the-session-control-grid-resizing).** The compositor controls the window’s pixel area. Only the terminal session commits a change to its logical grid. A smaller view can follow the caret within an unchanged grid. For M3, keep both terminals at 44 × 8 cells and account for [surface storage](../manual/11-graphics-and-display.md#116-memory-budget) independently. Live resizing remains post-MVP.

**Desktop customization.** Run the graphical shell separately. Give it limited authority over placement, tiling, panels and other desktop policy. Changing shells must preserve essential desktop operations through one native interface per service. Zosimos supplies the implementations and trusted controls. Applications should need no shell detection, extra provider or manual routing. This keeps rendering, authorization and input targeting consistent at the cost of maintaining the common services and their tests.

**Screen sharing.** A qualified graphical desktop supports screenshots, individual window and display capture, a portable frame format, system consent, a visible sharing indicator and revocation. Authorize only the selected source. Never substitute display access for window access. Remote input requires separate permission. Keep hardware-specific optimizations optional. Boot, recovery and headless profiles need no capture service.

**Independent implementations.** Allow a future compositor to qualify by running the same applications and passing the same functional, isolation and compatibility tests. Only the system implementation is planned initially. The wire format and detailed service boundaries remain open.

### Window focus and keyboard input

**Focus.** Change keyboard focus explicitly by default with click, tap or keyboard navigation. Allow users to opt into pointer dwell. Keep pointer hover, keyboard focus and stacking order separate. Consume the [first inactive-content click](decisions.md#105--select-windows-by-lifetime) for focus. Outside capture or a held gesture, scroll only an authorized region under the pointer without transferring focus. Indicate focus visibly. Shells may propose navigation and placement. The compositor validates the [window lifetime and caller authority](decisions.md#105--select-windows-by-lifetime) against the current scene. Keyboard navigation names the intended window. Pointer targeting follows confirmed geometry. A background application may request attention. Focus transfer on launch requires a short-lived, single-use grant tied to the intended recipient, the session and a recent user action. Invalidate the grant on a conflicting focus change, lock or restart.

**[Activation](decisions.md#060--activate-input-after-the-selected-frame).** On the Q35 grid, the [compositor owns focus indicators](decisions.md#065--keep-window-control-independent-of-renderer-progress) and removes the old cue without contacting its renderer. A selection prepares one supersedable presentation on a validated surface. Keep delivery off until the display service accepts the selected frame. Submit the top accent last and reset the driver for a fresh generation before returning to the view. After an ordinary close, select the remaining live window through the same presentation check. Reconnect without focus after a fault. Physical scanout timing remains outside this interface.

**Keyboard.** Give each group of devices used by one person an independent target. Start with one group. User-space drivers normalize device events. The compositor selects the recipient. A common trusted input service coordinates layout, modifiers, repeat, named shortcuts and text composition. Offer physical events for controls and committed text for insertion. Avoid inserting a character twice. A named shortcut grants access to its action alone. Keep protected actions, accessibility, remote viewing and input injection separately authorized.

**Input service placement.** Run [one dedicated user-space process per graphical session](decisions.md#034--run-a-dedicated-input-service-per-graphical-session), shared by all windows. Only this service receives the driver’s key stream. This keeps translation independent of rendering and desktop recovery policy. After input service or compositor loss, stop delivery until fresh grants and valid focus are established.

**[Input handoff](decisions.md#040--bind-input-generations-to-authorized-targets).** Start a fresh generation for the affected device group on a focus or [foreground activation](decisions.md#033--give-each-terminal-one-foreground-job-at-a-time) change. A driver discards prefetched input and completed events visible at the boundary. The input service cancels the reader’s held keys, repeats and unfinished composition. During Ctrl+] navigation, it checks the final batch for releases and further bracket taps within that desktop gesture. Preserve the originating generation on delayed work. Check authorization and freshness separately before delivery. Optional sequence numbers order events within that generation. Switching windows preserves each terminal’s foreground job.

**[Full input queues](decisions.md#041--keep-controls-responsive-when-input-queues-fill).** Bound pending input per target. Continue processing releases, modifier changes, trusted shortcuts and cancellation while a reader stalls. Limit automatic repeat first and preserve deliberate taps in order. If intentional input cannot be retained, invalidate only that generation, discard pending actions including Enter and show a trusted warning. Preserve applied edits. Consume deliberate reactivation before accepting fresh input for a ready, authorized target.

**[Input delivery](decisions.md#042--let-recipients-read-input-when-ready).** The input service publishes readiness per target. Recipients use scoped reads when they have room. Check authority and generation again at delivery. Keep cancellation visible when the recipient pauses reads. A stalled target must leave the input service free to handle other work.

**[Input status](decisions.md#043--publish-input-status-separately-from-queued-keys).** Give each recipient a separate endpoint for its current generation, delivery state and unresolved interruption. The Q35 keyboard reports [Ctrl+C](decisions.md#063--limit-process-control-to-authorized-commands) through this status path. The selected, uninterrupted route can cancel [during editor startup](decisions.md#064--control-foreground-work-from-preparation-through-completion) while text delivery is paused. The terminal watches status even when its input buffer fills and checks changes before using queued keys. Acknowledging an older update cannot clear a newer one. Input loss remains visible until deliberate recovery. On [status closure](decisions.md#050--report-each-closed-endpoint-in-a-wait), discard pending input and reestablish a valid binding and current status before delivery.

**[Key repeat timing](decisions.md#044--schedule-key-repeat-in-the-input-service).** The input service sets the initial delay and cadence from the original physical press. Ignore device repeat reports for text and editing. Keep the [absolute deadline](decisions.md#045--wait-for-events-until-an-absolute-deadline) across unrelated wakeups. Give release and cancellation priority over a simultaneous repeat. [Sample the completed keyboard backlog once](decisions.md#059--sample-queued-key-releases-before-repeating) at expiry, including the prefetched report. Skip missed intervals and suppress repeats under queue pressure.

**[Session grants](decisions.md#054--construct-related-grants-from-one-authorized-session).** Use the same trusted issuer routine at startup and replacement. Derive read, status and target control from one live input service and the terminal's authorized route. Validate the complete set before activation. Keep the route independent of the current focus and input generation.

**[Pointer motion](decisions.md#034--run-a-dedicated-input-service-per-graphical-session).** Target absolute positioning for ordinary Q35 desktop use and qualify relative movement separately for sustained turns. Check the reported axes and buttons before enabling the device. Verify the origin of motion before exposing raw input. Test gaming response through visible application feedback, including long delays during heavy rendering and rapid motion. The [Q35 diagnostic](../manual/16-testing.md#virtual-pointer) gives the keyboard and pointer distinct processes, device mappings and interrupt notifications. Retain keyboard recovery capacity first. Treat devices behind a common controller as a shared failure group where independent reset and access control are unavailable. Process separation alone cannot contain DMA.

Exercise virtual input before xHCI and USB HID. Keep serial diagnostics independent.

**Status.** On the [Q35 boot grid](../manual/12-terminal-and-input.md#122-wiring-on-the-normal-graphical-boot) the input service reads a Virtio keyboard, translates the US layout, schedules repeat and sends named shortcuts to the desktop. The terminal watches separate data and status grants, including status while full. [Repeat timing](../../tools/test_grid.py#L418) now holds when a device report and a deadline coincide. Focus changes and [foreground program changes](../manual/12-terminal-and-input.md#changing-the-reader) reset the driver stream on this grid. [Simultaneous input and status](../../tools/test_grid.py#L460) and [CPU contention](../../tools/test_contention.py) are covered on one grid. [Two diagnostic windows](../../tools/test_grid.py#L2892) share the Virtio keyboard with independent grants. The [synthetic scene](../manual/11-graphics-and-display.md#115-layout-and-compositor-recovery) separately exercises compositor replacement. Both supervised terminals accept input only on their selected routes. Physical keyboards, pointer dwell, composition and configurable shortcuts remain open.

### Compositor failure recovery

**HW-14 recovery.** Keep live native applications running through compositor failure. Retain a bounded, validated snapshot of the last complete layout in a supervisor outside the compositor. Include window associations, placement, stacking order, grouping and workspace membership. Bind windows to live clients through supervisor-held capabilities. Keep pixels, document contents, executable commands, input events and capture grants out of this record. The compositor remains the only owner of the live scene. A busy client may appear late.

**[Exit monitoring · ADR 035](decisions.md#035--separate-exit-monitoring-from-desktop-recovery-policy).** Init retains the compositor and input service waits and reports exits to the desktop supervisor. The supervisor requests replacements through init, maintains the committed layout and manages views. If the supervisor fails, init replaces it and retains outstanding reports so the replacement can identify surviving services before starting any new ones.

**[Individual view failure · ADR 061](decisions.md#061--contain-repeated-view-failures).** Isolate a failed renderer within its window. Retire its grants and images. On exhaustion the compositor draws a noninteractive recovery panel. Preserve the position and keyboard route of a healthy sibling. The terminal retains the budget across scene and desktop takeover.

On compositor failure, stop input and capture, preserve the lock state and isolate the old owner before allowing a replacement to present. Start a fresh generation under a bounded restart policy. Fall back to trusted recovery if retries fail. Keep stale handles closed, ignore old completions and resolve outstanding device access before reusing memory. Grant each surviving client fresh presentation rights and request a full redraw. Allow responsive clients to resume independently. Require explicit refocus against a validated visible scene before resuming input. Require fresh authorization for sensitive actions.

Validate placement against current outputs. Use safe defaults if the layout is missing or unusable. Allow the session to wait for an output, including a future virtual display. Remote access remains a separate decision. Application crashes and loss of power require their own persistence mechanisms.

**Status.** The serial display diagnostic supports [framebuffer service restart](../manual/11-graphics-and-display.md#113-console-mirroring-and-display-recovery). A separate [two-client Q35 experiment](../../tools/test_display.py#L280) covers one compositor fault, copied frames and synthetic input. The [supervisor restarts](../manual/11-graphics-and-display.md#115-layout-and-compositor-recovery) with the compositor, keyboard service and sessions still running. [Both live terminals](../manual/12-terminal-and-input.md#128-recovery) recover after independent and overlapping service exits. A replacement desktop reconstructs [which windows are open](../manual/12-terminal-and-input.md#keymap-and-shortcuts) from both session records, including a close interrupted by desktop loss. Arbitrary placement recovery, production buffers, keyboard hardware, graphical shell replacement and capture remain open.
