# Kernel entry and diagnostics

The firmware loader lands in `_start` in `arch/x86_64/cpu.asm`. Once the kernel stack is ready, `kernel_main` takes over. This code can print to the serial port before there is a scheduler or a console process.

## [kernel/main.odin](../../kernel/main.odin)

### [`kernel_main`](../../kernel/main.odin#L71)

After setting up the CPU, the kernel [checks](../../kernel/main.odin#L65) the magic and [boot version](../../shared/abi/origin.odin) before inspecting the rest of the handoff. The boot version includes both the native ABI and a separate loader layout number. The optional display must be entirely zero or pass the same range and layout checks used by the loader. Invalid records halt startup.

[`memory_init`](memory.md#memory_init) reserves any RAM occupied by the framebuffer and switches to kernel mappings. [`log_display`](../../kernel/main.odin#L33) reports the copied dimensions, stride and format or the absence of a direct display. It never dereferences the framebuffer. The kernel walks PCI, initializes timers, prepares `init` and dispatches the first task.

### [Diagnostic PCI inventory](../../kernel/pci.odin)

`discover_pci` runs once on the bootstrap CPU. Each `pci_step` reads one conventional configuration address and at most eight additional words. A fixed queue follows configured bridges. Only a complete walk makes records available to [attachment](../../kernel/device.odin). [`pci_boot_view`](../../kernel/pci.odin) publishes observations with nonzero lifetimes to init. Diagnostic roles use fixed addresses. The [paired inventory](../../kernel/paired_pci.odin) assigns logical roles after discovery and excludes the boot controller from data grants. `pci_current` rejects a wrong lifetime before configuration reads, then checks the root and ancestors before the endpoint. `pci_retire` invalidates the failed path and descendants in one pass over the parent-first inventory. A DMA grant retains its record and lifetime for exchange mappings, interrupt setup and teardown. See the [ownership boundary](../design/decisions.md#131--keep-pci-ownership-checks-in-the-kernel) and [fixture limits](../manual/10-devices-and-drivers.md#101-the-device-model).

### [Diagnostic PCI claim](../../kernel/pci_claim.odin)

`pci_claim_boot` records the single critical owner and the original functions that match supported fixture roles. The [boot view](../../shared/abi/pci.odin) describes observations separately. `pci_direct_member` checks the owner, building child, lifetime, exclusive assignment and quarantine before revalidating the hardware. [Attachment](../../kernel/device.odin) records the driver only once its mapping succeeds. The filesystem provider receives an exchange mapping without becoming a direct driver.

The interrupt path checks the route and driver in memory. It ignores disabled routes, retired functions and detached drivers. Teardown disables the matching device before `pci_drop_driver` clears the driver and quarantines the DMA role. Aborting a building task uses the same teardown. The boot owner stays fixed. The [pixel grant](../../kernel/display.odin) can be issued again because it gives no DMA access.

### [Device admission](../../kernel/pci_resources.odin)

The role determines the fixed resource template. `pci_budget` checks the complete known cost before BAR sizing. `msix_regions` bounds both MSI-X regions and excludes register pages visible to the driver. [Attachment](../../kernel/device.odin) reserves the handle and supervisor table before the child starts. `activate_device` verifies the exact request and original route, installs the interrupt without allocating and enables bus mastering. Aborting a prepared grant releases the unused supervisor table. The DMA frames remain pinned. See [ADR 142](../design/decisions.md#142--reserve-device-resources-before-activation).

### [Local reset checks](../../kernel/pci_claim.odin)

`pci_check_local_reset` resolves the caller through its live direct grant. The check applies to Virtio block devices in roles 5–7 and to the paired Virtio GPU. It verifies the pinned member, driver, lifetime and recorded PCI path. A failed check returns before the trusted driver reuses its queue. The kernel does not run the Virtio protocol or issue a hardware reset.

### [Diagnostic display grant](../../kernel/display.odin)

When init requests slot 4 for a building child, the kernel checks the Q35 device identity, PCI class, memory decoding and dedicated pixel BAR against the saved handoff. Only the attached child gets the display layout. See [display tests](../manual/16-testing.md#165-display-and-graphical-scenarios).

### [Virtio-GPU grant](../../kernel/virtio_gpu.odin)

Only init can request the slot 8 grant for a building child. The [versioned descriptor](../../shared/abi/virtio_gpu.odin) at `DEVICE_INFO` supplies PCI configuration, queue page addresses and coalesced backing ranges. The kernel maps BAR4 at `DEVICE_BASE`, queue pages at `DEVICE_DMA` and one or two 8 MiB allocations of pinned guest RAM at `DISPLAY_BASE`. It rechecks the boot record before disabling PCI memory decoding and bus mastering on exit. Both the paired release grid and the single-resource serial diagnostic keep DMA targets quarantined until reboot. See [the Virtio-GPU grant](../manual/10-devices-and-drivers.md#104-the-virtio-gpu-grant).

### [`log`](../../kernel/main.odin#L11)

Direct COM1 I/O lets boot and exception handlers report problems before the console task runs. Each byte gets up to 65,536 polls of bit `0x20` in the status register at `0x3fd`. If the UART stays busy the kernel abandons the rest of that message. Otherwise it writes the byte to `0x3f8`. Callers provide their own line endings.

### [`panic_kernel`](../../kernel/main.odin#L57)

[Report the first fatal cause](../../kernel/main.odin#L51) before logging. On the single active CPU, a second entry halts without overwriting the reason. Startup can supply a specific refusal. The [kernel exception handler](../../kernel/task.odin#L413) and essential service exit use the same guard and distinct causes. Only COM1 gets diagnostic text and addresses.

The [spurious entries](../../arch/x86_64/cpu.asm#L143) return before `trap_entry`. Primary PIC vector 39 and local APIC vector 255 each increment a separate counter in zero-filled kernel memory. The two stubs leave RAX intact. [Idle](../../arch/x86_64/cpu.asm#L119) and the boot probe start with RAX zero so a return without a real IRQ cannot reuse an old vector. See [interrupt handling](../manual/05-tasks-scheduling-interrupts.md#56-traps-and-interrupts).

Prints `PANIC: `, the supplied reason and a carriage return plus newline. Then `halt` stops execution. Boot code uses this when it cannot safely continue, for example if `boot_frame` cannot allocate a required page table.

```odin
panic_kernel :: proc "contextless" (s: string, reason: abi.Boot_Stage = .Kernel_Panic) -> ! {
	report_fatal(reason)
	log("PANIC: ")
	log(s)
	log("\r\n")
	halt()
}
```

### [`port_in`](../../kernel/main.odin#L6)

Reads one byte from an x86 I/O port. In `arch/x86_64/cpu.asm` [lines 17–21](../../arch/x86_64/cpu.asm#L17-L21), `mov dx, di` moves the System V argument into the port register. `xor eax, eax` clears the old result before `in al, dx` fills its low byte. The kernel uses this for UART status and input.

```nasm
port_in:
    mov dx, di
    xor eax, eax
    in al, dx
    ret
```

[Assembly implementation](../../arch/x86_64/cpu.asm#L17)

### [`port_out`](../../kernel/main.odin#L7)

Writes one byte to an x86 I/O port. In `arch/x86_64/cpu.asm` [lines 27–31](../../arch/x86_64/cpu.asm#L27-L31), `DX` receives the port number from `DI` and `AL` receives the byte from `SIL`. `out dx, al` performs the write. Kernel callers use it for timer setup, interrupt acknowledgement and serial output. User requests first pass through `syscall`.

```nasm
port_out:
    mov dx, di
    mov al, sil
    out dx, al
    ret
```

[Assembly implementation](../../arch/x86_64/cpu.asm#L27)

### [`halt`](../../kernel/main.odin#L8)

Stops the processor after an unrecoverable failure. In `arch/x86_64/cpu.asm` [lines 12–15](../../arch/x86_64/cpu.asm#L12-L15), `cli` masks ordinary interrupts, `hlt` waits and `jmp halt` repeats the sequence if execution resumes. The scheduler's `idle` routine deliberately enables interrupts so a timer can wake it.

```nasm
halt:
    cli
    hlt
    jmp halt
```

[Assembly implementation](../../arch/x86_64/cpu.asm#L12)

[Back to the function index](README.md)
