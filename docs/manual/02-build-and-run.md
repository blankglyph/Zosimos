# 2 · Building and running

This chapter explains how the source becomes a bootable disk image, which images exist, how QEMU is configured for each, and how to debug.

## 2.1 Toolchain

| Tool | Used for |
|---|---|
| Odin compiler | All Odin code. The tested host uses `dev-2026-12:709b1cf51`. |
| GNU Make | The build graph in the [Makefile](../../Makefile). |
| NASM | The loader handoff stub and the kernel and user assembly in [`arch/x86_64/`](../../arch/x86_64/). |
| LLVM LLD | `lld-link` links the PE/COFF UEFI application. `ld.lld` links the static ELF kernel and programs. |
| mtools | Creates the FAT boot volume without mounting it (`mformat`, `mmd`, `mcopy`). |
| `nm` | The contention test locates the diagnostic buffer in the kernel ELF. |
| Clang, host `ld` and the C development libraries | Odin links the native host package checker used when building the example. |
| C compiler, `pkg-config` and [presenter development packages](../guides/getting-started.md#start-from-source) | Vulkan and Zosimos GTK source launches. Full kit builds and headless kit tests need both. Only `FRONTEND=qemu-gtk` skips both presenters on the paired desktop. |
| Python 3.11 or later | The [image builder](../../tools/bundle.py), storage tools and test harnesses. |
| `qemu-system-x86_64` | The virtual machine. The tested host uses QEMU 11.1.3 with KVM and TCG. |
| x64 OVMF | UEFI firmware. The Makefile looks for a combined image, for example `/usr/share/edk2/x64/OVMF.4m.fd`. Override with `OVMF=/path/to/OVMF.fd`. A split CODE/VARS installation needs a combined image or an adapted QEMU command. |

Optional tools: Pillow regenerates the console font masks with [`tools/console_font.py`](../../tools/console_font.py) (normal builds use the checked-in [`ascii.bin`](../../user/console/ascii.bin)). The HarfBuzz experiment additionally needs `curl`, `clang`, `clang++`, `hb-subset`, FreeType with `pkg-config`, and Noto fonts. See [tools/shaping.mk](../../tools/shaping.mk).

## 2.2 Compiler and linker configuration

The development images use these core flags from the Makefile.

```make
COMMON := -collection:os=shared -no-entry-point -no-crt -no-rtti -no-thread-local \
          -disable-red-zone -default-to-nil-allocator -o:speed -use-single-module -build-mode:obj
ELF := $(COMMON) -target:freestanding_amd64_sysv -reloc-mode:static -debug
```

| Flag | Why |
|---|---|
| `-collection:os=shared` | Shared packages are imported as `os:abi`, `os:native`, `os:protocol` and so on. |
| `-no-entry-point -no-crt` | There is no C runtime. The loader exports `efi_main`, the kernel is entered at `_start` (assembly) and calls `kernel_main`, and each program exports `user_main`. |
| `-no-rtti -no-thread-local` | No reflection or TLS support exists in this environment. |
| `-disable-red-zone` | Interrupts and exceptions arrive on the current stack in ring 0, so the System V red zone would be clobbered. |
| `-default-to-nil-allocator` | Allocation through the nil default fails. Applications can select the [Odin heap](../guides/local-applications.md#using-the-odin-heap) or another allocator. |
| `-target:freestanding_amd64_win64` | Loader only. UEFI uses the Microsoft x64 calling convention. |
| `-target:freestanding_amd64_sysv -reloc-mode:static -debug` | Kernel and programs: System V, static addresses, DWARF for GDB. |

The [MVP targets](../../tools/mvp.mk) build the Bochs programs in `build/mvp/`. The paired build in `build/mvp-paired/` also includes the hardware coordinator, a second keyboard build and the pointer driver. Odin records source filenames only, including in the UEFI loader. The ELF build omits `-debug` and links with `-s` to remove symbols and assembly debug sections. This keeps build-machine paths out of the kit and leaves the development images usable with GDB.

Linker scripts place code and data at fixed **virtual** addresses. The loader chooses [physical backing](03-boot.md#32-the-uefi-loader) for the kernel at boot.

| Script | Base | Segments |
|---|---|---|
| [`kernel.ld`](../../arch/x86_64/kernel.ld) | `0x04000000` (64 MiB) | `.text` RX, `.rodata` R, `.data`+`.bss` RW, each on a new 4 KiB page |
| [`user.ld`](../../arch/x86_64/user.ld) | `0x40000000` (1 GiB) | Same three segments, entry `user_main` |

Every program links against [`syscall.asm`](../../arch/x86_64/syscall.asm), which provides `invoke`, the only way into the kernel from user code.

## 2.3 The build pipeline

```mermaid
flowchart LR
    subgraph Loader
        LO["loader/*.odin"] --> LOBJ["loader.obj<br/>(win64)"]
        LA["loader/entry.asm"] --> LAOBJ["entry.obj"]
        LOBJ & LAOBJ --> EFI["BOOTX64.EFI<br/>lld-link"]
    end
    subgraph Kernel
        KO["kernel/*.odin"] --> KOBJ["kernel.o"]
        KA["arch/x86_64/cpu.asm"] --> KAO["cpu.o"]
        MC["arch/x86_64/memcpy.asm"] --> MCO["memcpy.o"]
        KOBJ & KAO & MCO --> KELF["kernel.elf<br/>ld.lld + kernel.ld"]
    end
    subgraph Programs
        UO["user/NAME/*.odin"] --> UOBJ["NAME.o"]
        SA["syscall.asm"] --> SAO["syscall.o"]
        UOBJ & SAO & MCO --> UELF["NAME.elf<br/>ld.lld + user.ld"]
    end
    EFI & KELF & UELF --> B["tools/bundle.py"]
    B --> IMG["build/zosimos.img<br/>64 MiB FAT"]
```

A generic rule builds `build/NAME.elf` from `user/NAME/`. Some executables come from the same package with different compile-time definitions (see [2.7](#27-compile-time-variants)). `build/workspace.elf` is the same program as `build/shell.elf`, linked a second time. The program selects workspace behaviour from the selector it was launched with. The diagnostic grid-view and workspace links omit debug sections to keep the full archive inside the loader limit. Use `build/grid-view.o` and `build/shell.elf` for source debugging.

Guest builds track the package’s ordinary Odin files, including diagnostic variants. Keep host tests in `*_test.odin` under a host-only build condition such as `#+build !freestanding`. Editing one still affects `odin test` and can rebuild the native [package checker](../../tools/application.mk) if the host compiler reads it. It leaves the freestanding binaries up to date. The [incremental build checks](../../tests/host/test_build.py) run under `make test-host`. After deleting or renaming a production source, use `make -B` with the intended target because wildcard prerequisites only see files that still exist.

## 2.4 The boot image

The [builder](../../tools/bundle.py) creates a 64 MiB FAT volume. The development image contains these four files.

| Path on the volume | Contents |
|---|---|
| `EFI/BOOT/BOOTX64.EFI` | The loader, at the removable-media boot path that OVMF searches. |
| `KERNEL.ELF` | The kernel executable (at most 4 MiB). |
| `BOOT.TAR` | The boot bundle: a flat ustar archive (at most 4 MiB). |
| `BOOT.CRC` | The little-endian CRC32 of `BOOT.TAR`. It catches accidental corruption. Anyone who can replace the archive can also replace the checksum. |

The [paired kit](03-boot.md#offline-driver-availability) adds a recovery copy of the kernel, archive and checksum under `SAFE.ELF`, `SAFE.TAR` and `SAFE.CRC`. The loader can retry that complete set if the primary one fails validation. Both sets belong to the same build.

### The boot bundle

The archive holds one regular file per member, with flat names (no directories). Members fall into three groups:

| Member | Meaning |
|---|---|
| **Boot roles** include `init`, `console`, `display`, `virtio-display`, `shell`, `filesystem`, `block`, `grid`, `grid-view`, `keyboard`, `keyboard32`, `pointer`, `appload`, `matcher`, `boot-origin` and `hwcoord` | The builder stores these under fixed keys outside the application index. Some appear only in diagnostic images. |
| **Applications**: every other program, for example `echo`, `files`, `workspace`, `appcheck`, `appstage` | Stored under a private key `app.N` and listed in the `apps` index. The public selector is independent of the key. |
| **Data**: `apps`, optional `mounts`, `font-license.txt`, optional `notices.txt` | The application index (see [9.6](09-init-and-supervision.md#96-the-application-index)), the persistent volume bindings (see [14.8](14-storage.md#148-placement-and-host-tools)), the font licence, and third-party notices for the shaping image. |

The [builder](../../tools/bundle.py) refuses to publish binaries named for boot roles as applications. It also rejects four test binaries by name, `test-init`, `stress-init`, `scene-init` and `recovery-init`. Other `*-init` names receive no automatic protection. The builder also reserves `matcher` and `keyboard32`. The [guest’s reserved selector list](09-init-and-supervision.md#96-the-application-index) omits those two names.

The command line rejects duplicate selectors. When the program set contains `filesystem`, the builder adds `workspace` unless one is already specified. It checks the complete archive, including tar padding, against the 4 MiB limit before opening the destination for writing.

The [base image](../../Makefile) contains the programs in `PROGRAMS` plus `workspace` and the font licence. Its [version 2 index](09-init-and-supervision.md#96-the-application-index) lists `appcheck`, `appstage`, `echo`, `files` and `workspace`. Without `mounts`, storage is volatile. The [persistent grid](../../tools/storage.py) adds `block` and `mounts`. The [MVP builder](../../tools/mvp.py) puts `greet.pkg` on the data disk for the user to install.

## 2.5 Images and how to run them

| Target | Image | Machine | What you get |
|---|---|---|---|
| `make run-mvp` | `.zosimos-mvp-paired/boot.img` | [Q35 paired profile](../guides/getting-started.md#supported-vm-and-limits) | Persistent [two-terminal desktop](../guides/desktop.md) with room for [one installed window application](../guides/local-applications.md#open-field-beside-two-terminals), Vulkan on KVM or Zosimos GTK on TCG. Use `FRONTEND=gtk` to select GTK on KVM and `CONTROLLER=sata` to attach the same disk through a [separate SATA controller](../design/decisions.md#sata-data-disks). |
| `make run-mvp-bochs` | `.zosimos-mvp/boot.img` | Legacy Q35 Bochs display | Keeps older source workspaces separate. |
| `make mvp-image` | `build/zosimos-mvp.zip` | Q35 with Virtio-GPU 2D | Boot and data images, inventory, launcher, GTK and Vulkan presenters and [guide](../guides/getting-started.md#start-from-the-image-kit). |
| `make run` | `build/zosimos.img` | PC, serial | Serial shell in the host terminal with two RAM storage providers. Ctrl+C stops QEMU. |
| `make run-display` | `build/grid-storage.img` | Q35, Bochs display, Virtio keyboard and block device, **no serial port** | Graphical grid with [persistent storage](../guides/storage.md#pick-a-boot-mode) in `.zosimos-grid/`. Type in the QEMU window. |
| `make run-volatile-display` | `build/zosimos.img` | Q35, same display and keyboard, **no serial port** | Disposable grid session with RAM storage. |
| `make run-serial-display` | `build/zosimos.img` | Q35, Bochs display, serial | Serial shell mirrored to the screen by the console. Type in the host terminal. |
| `make run-virtio-display` | `build/virtio-display.img` | Q35, Virtio-GPU, serial | Same mirrored console through the trusted Virtio-GPU 2D driver. |
| `make run-virtio-grid` | `build/virtio-grid.img` | Q35, one CPU, Virtio-GPU and keyboard | [Paired scanout](11-graphics-and-display.md#paired-scanout) with volatile storage, no serial port. |
| `make run-terminal` | `build/terminal.img` | Q35, Bochs display, serial | Terminal diagnostic: detachable view, grid and flow sessions, compositor fault, controlled from the host terminal. |
| `make run-shaped-terminal` | `build/shaped-terminal.img` | Same | The terminal diagnostic with the HarfBuzz view. Downloads a pinned source archive on first use. |
| `make storage-init` then `make storage-run` | Rebuilt per run with a `mounts` member | PC, serial, data images | Persistent storage on one to three provisioned virtio, SATA or NVMe images in `.zosimos-data/`. |
| `make debug` | `build/zosimos.img` | PC, serial, paused | QEMU waits for GDB on `build/gdb.sock`. |

`make clean` removes `build/`. It preserves the default `.zosimos-data/`, `.zosimos-grid/`, `.zosimos-mvp-paired/`, `.zosimos-mvp-vulkan/` and `.zosimos-mvp/` workspaces.

### QEMU configurations

**PC serial profile** (`QEMU_FLAGS` in the Makefile, used by `make run`, `make test` and the storage targets):

```text
-machine pc -cpu qemu64,+nx -accel tcg -smp 1 -m 256M -bios $(OVMF)
-display none -monitor none -serial stdio -no-reboot -net none
-drive format=raw,readonly=on,if=virtio,file=build/zosimos.img
```

The PC machine has no PCIe ECAM table, so the kernel keeps the legacy PIT timer and drivers poll without device interrupts.

**Q35 graphical profile.** `make run-mvp` and a kit built from the same source use [the same launcher](../../tools/mvp_vm.py). They expose one CPU and 2 GiB of RAM, allow guest reboot and disconnect the serial console. The boot drive is read-only and the data disk is writable. The default layout uses Virtio-GPU at `00:08.0` and a Virtio keyboard at `00:09.0`. Vulkan and Zosimos GTK also provide an absolute tablet at `00:15.0`. The launcher adds a standby keyboard and, with pointing enabled, a standby tablet on [separate root ports](appendix-a-reference-tables.md#pci-functions).

The [execution profile](../design/decisions.md#091--qualify-graphical-performance-on-kvm) changes host options for one guest image. The default is `-cpu host -accel kvm` with a separate Vulkan window on x86-64 Linux. Use `FRONTEND=gtk` with Make or `--frontend gtk` in the kit for the GTK window. Without access to `/dev/kvm`, select `ACCEL=tcg` or `--accel tcg` to request `-cpu max -accel tcg` with GTK. Use `FRONTEND=qemu-gtk` or `--frontend qemu-gtk` for keyboard-only operation with QEMU’s own GTK window. See [host requirements](../guides/getting-started.md#choose-a-window). The legacy `run-mvp-paired` target opens GTK on the paired workspace. `run-mvp-vulkan` keeps its separate earlier workspace. The old serial and display diagnostics keep their own machine settings.

**Q35 diagnostic display profile** (the `run-*display` and `run-terminal` targets)

```text
-machine q35,pit=off,hpet=off,i8042=off -cpu max -accel tcg -smp 4 -m 2G -bios $(OVMF)
-vga none -monitor none -net none
-device bochs-display,addr=04.0,xres=1920,yres=1080,vgamem=67108864      (or virtio-gpu-pci at 08.0)
-device virtio-keyboard-pci,disable-legacy=on,addr=09.0 -serial none      (both grid profiles)
-device virtio-blk-pci,disable-legacy=on,drive=data0,addr=05.0            (run-display with data0 attached)
-drive format=raw,readonly=on,if=virtio,file=IMAGE
```

The PIT, HPET and PS/2 controller are removed. The kernel calibrates the local APIC timer against the ACPI PM timer. The paired grid exposes one CPU, the other display diagnostics four. Zosimos schedules only the bootstrap processor. The serial display and detachable terminal targets add `-no-reboot`. The fixed-slot diagnostics require the PCI addresses shown. The paired kit instead selects devices from a boot inventory (see [Devices](10-devices-and-drivers.md#102-device-grants)).

> **Trust.** The Q35 display and storage configurations use DMA-capable devices without IOMMU enforcement. Run them only in a trusted test VM. See [Security model](15-security-model.md#155-known-gaps).

### Typical first session

```sh
make image
make run
```

```text
Zosimos v0.1
zosimos> help
help [command]   show usage
echo [words]     print words
ls @  collections  storage  bind  workspace
pwd  cd  ls  mkdir  info  read  write
edit  copy  move  remove  open
zosimos> echo hello
hello
zosimos>
```

## 2.6 Debugging

**Serial logs.** The kernel writes boot progress and fatal diagnostics to COM1 (port `0x3f8`) with bounded polling, so a missing UART cannot hang it. For example, a Q35 serial display boot can include these lines. The PC profile uses a different timer and the paired graphical VM has no serial console.

```text
Zosimos loader
Zosimos kernel: firmware exited
Zosimos kernel: framebuffer 1920x1080 stride 1920 BGRX
Zosimos kernel: Q35 local timer
Zosimos kernel: starting init
```

A kernel exception prints `kernel exception vector=… rip=… error=… cr2=…` and halts. An essential task's fault prints `user exception vector=…` followed by `essential service failed: NAME`. On the paired guest the [launcher](03-boot.md#310-interrupt-controllers-and-timers) reports the first fatal cause without these details. Reproduce the fault on a serial image to read the registers.

**GDB.** Run `make debug`, then in another terminal:

```sh
gdb -nx build/kernel.elf
```

```text
target remote build/gdb.sock
hbreak *kernel_main
continue
```

Use a hardware breakpoint because the loader copies the kernel into memory after GDB attaches. At `kernel_main`, RDI points at the [boot handoff](03-boot.md#35-the-boot-handoff). For a user fault address, use `addr2line -f -e build/PROGRAM.elf ADDRESS`. All programs share the same virtual addresses, so pick the executable of the process that faulted. The [lab guide](../guides/lab.md) has a step-by-step version.

**Inspecting binaries.** `readelf -Wl build/echo.elf` shows the load segments that init will map. `nm -S build/grid.elf` shows static array sizes, which matter because every image page is allocated eagerly (see [Memory](04-memory.md#48-building-and-tearing-down-an-address-space)).

## 2.7 Compile-time variants

Several executables are built from the same package with `-define:NAME=true`. Tests use them to inject faults or to replace a role. They never appear in the normal image.

| Executable | Package | Definition | Purpose |
|---|---|---|---|
| `grid.elf` | `user/compositor` | `BOOT_GRID` | Input service, terminal session, desktop supervisor and compositor. The paired `OFFLINE_KIT` build also includes the [renderer](../../user/compositor/worker.odin). |
| `routing-grid.elf`, `routing-init.elf` | `user/compositor`, `user/init` | `INPUT_ROUTING_TEST` plus `BOOT_GRID` on the grid | Test [Virtio input isolation](../../tools/test_grid.py#L3031) with two small windows and independent grants. |
| `status-grid.elf`, `status-init.elf` | `user/compositor`, `user/init` | `INPUT_STATUS_TEST` plus `BOOT_GRID` on the grid | Stage simultaneous input changes. Test init grants a separate diagnostic task permission to reconnect the terminal. |
| `grid-view.elf` | `user/compositor` | `BOOT_GRID`, `TERMINAL_DEMO`, `TERMINAL_READER` | The terminal view (`reader` or `reader2`) of the normal grid. |
| `stalled-view.elf` | `user/compositor` | `BOOT_GRID`, `TERMINAL_DEMO`, `TERMINAL_READER`, `VIEW_STALL_TEST` | [Delay one renderer](../../tools/test_grid.py#L1447) for five seconds during focus changes and close. |
| `terminal-demo.elf`, `terminal-reader.elf` | `user/compositor` | `TERMINAL_DEMO` (+`TERMINAL_READER`) | The grid and flow terminal diagnostic. |
| `compositor.elf` | `user/compositor` | none | The two-window compositor recovery experiment. |
| `shaped-reader.elf` | `user/compositor` | `SHAPING_DEMO` | Terminal view with HarfBuzz. |
| `budget-grid.elf` | `user/compositor` | `BOOT_GRID`, `SERVICE_TEST`, `VIEW_BUDGET_TEST` | [Exhaust two independent view budgets](../../tools/test_grid.py#L1327) and fail a retry before the first binding. |
| `focus-grid.elf` | `user/compositor` | `BOOT_GRID`, `SERVICE_TEST`, `FOCUS_TEST` | [Pause a switch](../../tools/test_grid.py#L1512) and inject failures before activation. |
| `service-grid.elf` | `user/compositor` | `BOOT_GRID`, `SERVICE_TEST` | [Service and supervisor fault injection](../../tools/test_grid.py#L1553) with two live terminals. |
| `fault-view.elf` | `user/compositor` | `VIEW_FAULT_TEST` | View that faults mid-frame. |
| `virtio-display.elf` | `user/display` | `VIRTIO_GPU` | Virtio-GPU 2D backend. |
| `gpu-{kernel,init,grid,display}.elf` | Kernel, init, compositor, display | `GPU_GRID` | Paired Virtio-GPU graphical image. |
| `test-display.elf`, `edit-fault-display.elf` | `user/display` | `DISPLAY_FAULT_TEST`, `DISPLAY_EDIT_FAULT_TEST` | Display service faults for recovery tests. |
| `trace-kernel.elf` | `kernel` | `TRACE_SCHEDULER` | Records [Q35 scheduler measurements](../../tools/test_contention.py) for `test-contention`. |
| `probe-init.elf` | `user/init` | `BOOT_PROGRESS_TEST` | Require an independent launch and provider replacement during a stalled boot probe. |
| `stall-1.elf`, `stall-2.elf` | `user/filesystem` | `POWER_STALL=1` or `2` | Leave a shutdown request queued or accepted without a reply. |
| `mvp-paired/held-filesystem.elf` | `user/filesystem` | `FAULT_TEST`, `HELD_TEST` | Refuse, delay, garble or end a shutdown check while a file with a certain name exists. |
| `power-test-block.elf` | `user/block` | `POWER_TEST` | Inject a failed flush during a power request. |
| `memory-kernel.elf`, `memory-init.elf`, `memory-grid.elf` | Kernel, init and service grid | `MEMORY_TEST` | Hold spare frames, interrupt a private mapping and check cleanup. |
| `limit-init.elf`, `limit-grid.elf` | Init and service grid | `LIMIT_TEST` | Exhaust monitor handles and service retries with two sessions. |
| `binding-grid.elf` | Service grid | `BIND_TEST` | Reject partial or malformed input grants during recovery. |
| `generation-keyboard.elf` | `user/keyboard` | `GENERATION_TEST` | Drive the input generation to its final value. |
| `test-init.elf` | `user/init` | `SCHEDULER_TEST` | Init that exercises abort cleanup and grants frame statistics. |
| `stress-init.elf` | `user/init` | `SHELL_STRESS`, `SHELL_RESTARTS=19` | Long shell restart and reclamation run. |
| `scene-init.elf` | `user/init` | `COMPOSITOR_TEST`, `SHELL_RESTARTS=0` | Init for the compositor and terminal diagnostics. |
| `recovery-init.elf` | `user/init` | `RECOVERY_TEST` | Grants a separate diagnostic writer to exercise independent output across shell loss. |
| `recovery-shell.elf` | `user/shell` | `RECOVERY_TEST` | Shell with `test-writer` in the diagnostic workspace, `test-exit`, `test-fault`, `test-error`, `test-final`, `test-grid-fault`, `test-grid-stall`, `test-grid-grants`, `test-grid-repeat`, `test-grid-reader` and [task pressure commands](16-testing.md#166-fault-injection). |
| `gpu-recovery-shell.elf` | `user/shell` | `RECOVERY_TEST` | The recovery shell linked with `--strip-debug` to keep the grid, lifecycle, GPU and cadence test bundles within 4 MiB. For source lines, run `make build/recovery-shell.elf` from the same checkout with the same toolchain. |
| `contention-shell.elf` | `user/shell` | `RECOVERY_TEST`, `CONTENTION_TEST` | Adds `test-grid-load`, `test-grid-pause` and `test-grid-layout` for [contention tests](../../tools/test_contention.py). |
| `repeat-keyboard.elf` | `user/keyboard` | `REPEAT_TEST` | Supplies device repeat reports between deadlines and on empty expiry polls for the [timing test](../../tools/test_grid.py#L523). |
| `alternate-probe.elf` | `user/probe` | `ALTERNATE_PROBE` | Second image with the same 254-byte selector prefix. |
| `test-filesystem.elf` | `user/filesystem` | `FAULT_TEST` | Provider with slow, fault and lost-acknowledgement triggers. |
| `test-block.elf` | `user/block` | `RESET_TEST` | Block driver that drops its first read completion. |
| `origin-init.elf` | `user/init` | `ORIGIN_TEST` | Send a limited boot record to the isolated resolver and report its result. |
| `boot-origin.elf` | `user/origin` | Separate program | Check a direct Virtio boot path and return the candidate PCI lifetime. |
| `supervision-init.elf` | `user/init` | `POINTER_TEST`, `SUPERVISION_TEST` | [Reconcile driver grants](10-devices-and-drivers.md#driver-supervision) after two coordinator failures. |
| `prepared-keyboard.elf` | `user/lifecycle` | `PREPARED_KEYBOARD_TEST` | Answer KEY_READY without activating the keyboard grant. |
| `hwcoord.elf` | `user/hwcoord` | Separate program | Assess one snapshot at a time without device access. |
| `watch-observer.elf` | `user/pointer` | `SUPERVISION_TEST` | Signal input progress while the coordinator is down. |
| `stale-grant-init.elf` | `user/init` | `STALE_BLOCK_TEST` | Supply an incorrect lifetime to the block driver while attaching the real device. |
| `range-filesystem.elf` | `user/filesystem` | `BLOCK_RANGE_TEST` | Probe refusals and the final block of a disposable data range. |

## 2.8 Rebuilding after an ABI change

The native ABI uses `abi.VERSION` (currently 22). The loader and kernel also check the [private handoff layout](03-boot.md#35-the-boot-handoff). The kernel rejects an incompatible handoff, `prepare` rejects a startup record with the wrong version, and each program can check `SYS_VERSION`. There is no compatibility layer. After any change to a shared record, syscall or method, rebuild everything:

```sh
make -B image
```

See [System call reference](07-system-call-reference.md#75-abi-versions) for the version history.
