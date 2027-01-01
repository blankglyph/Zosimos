# Assembly entry paths and executable layout

The assembly files connect three calling conventions in this project. UEFI passes arguments in Win64 registers, the kernel and applications use System V and the `int 0x80` interface uses its own register order. The linker scripts decide where those instructions and their data will appear in memory.

## [arch/x86_64/cpu.asm](../../arch/x86_64/cpu.asm)

### Routines called from Odin

- [`halt`](../../arch/x86_64/cpu.asm#L12) · [Walkthrough](kernel.md#halt)
- [`port_in`](../../arch/x86_64/cpu.asm#L17) · [Walkthrough](kernel.md#port_in)
- [`port_out`](../../arch/x86_64/cpu.asm#L27) · [Walkthrough](kernel.md#port_out)
- [`setup_cpu`](../../arch/x86_64/cpu.asm#L42) · [Walkthrough](tasks.md#setup_cpu)
- [`load_tables`](../../arch/x86_64/cpu.asm#L106) · [Walkthrough](memory.md#load_tables)
- [`flush_page`](../../arch/x86_64/cpu.asm#L113) · [Walkthrough](memory.md#flush_page)
- [`fault_address`](../../arch/x86_64/cpu.asm#L116) · [Walkthrough](tasks.md#fault_address)
- [`idle`](../../arch/x86_64/cpu.asm#L119) · [Walkthrough](tasks.md#idle)
- [`resume`](../../arch/x86_64/cpu.asm#L212) · [Walkthrough](tasks.md#resume)

### [`_start`](../../arch/x86_64/cpu.asm#L6)

Begins the kernel at the ELF entry address. The loader has already put the boot record pointer in `RDI`. `cli` keeps ordinary interrupts masked, `cld` selects forward string operations and `lea rsp, [stack_top]` switches from the firmware stack to the kernel stack. Clearing `EBP` starts a fresh frame chain. `call kernel_main` leaves `RDI` intact. An unexpected return would fall straight into `halt`.

```nasm
_start:
    cli
    cld
    lea rsp, [stack_top]
    xor ebp, ebp
    call kernel_main
```

### [`trap_entry`](../../arch/x86_64/cpu.asm#L164)

Receives interrupts and exceptions through a common stack layout, then either returns an interrupt vector to the waiting kernel code or hands the interrupted state to Odin.

**[Lines 141–162](../../arch/x86_64/cpu.asm#L141-L162)** generate one stub per vector with NASM `%rep`. The two [spurious vectors](../manual/05-tasks-scheduling-interrupts.md#56-traps-and-interrupts) never reach `trap_entry`. Vector 39 comes from the primary PIC and 255 from the local APIC. Each stub counts the event and returns with `iretq`, preserving every register. It sends no end of interrupt because the controller has nothing in service. A waiting `idle` or `boot_irq_window` still sees zero in RAX.

The remaining stubs normalize the stack. Some exceptions already put an error word on the stack. The other stubs push zero before pushing the vector. This makes the first four words at entry consistently vector, error, RIP and CS.

```nasm
%assign vector 0
%rep 256
isr%+vector:
    ; No error code or in-service bit. Preserve every register, including
    ; the zero in boot_irq_window and idle. IRETQ restores the saved flags.
    ; IRQ7 must stay masked. The slave's IRQ15 requires a different EOI.
%if vector == 39
    inc qword [rel spurious_pic_count]
    iretq
%elif vector == 255
    inc qword [rel spurious_apic_count]
    iretq
%else
    ; Normalize the stack for exceptions that already push an error code.
%if vector != 8 && vector != 10 && vector != 11 && vector != 12 && vector != 13 && vector != 14 && vector != 17 && vector != 21 && vector != 29 && vector != 30
    push 0
%endif
    push vector
    jmp trap_entry
%endif
%assign vector vector+1
%endrep
```

**[Lines 164–186](../../arch/x86_64/cpu.asm#L164-L186)** check for timer, host notice, serial and device interrupts (32, 35, 36 and 48–55). The saved CS at `rsp+24` distinguishes a ring 0 interrupt during idle or the boot timer probe from an interrupt in user space. For ring 0, clearing IF in the saved flags prevents a second interrupt from overwriting the vector. `pop rax` returns that vector to the caller. After skipping the error word, `iretq` resumes the interrupted kernel code.

```nasm
trap_entry:
    cld
    ; Only idle and the boot timer probe enable interrupts in ring 0.
    ; Return the vector so device interrupts never advance scheduler time.
    cmp qword [rsp], 32
    je .check_idle
    cmp qword [rsp], 35
    je .check_idle
    cmp qword [rsp], 36
    je .check_idle
    cmp qword [rsp], 48
    jb .save
    cmp qword [rsp], 55
    ja .save
.check_idle:
    test byte [rsp+24], 3
    jnz .save
    ; Return to idle with IF clear in the saved RFLAGS. A second IRQ
    ; before the CLI could overwrite RAX and lose the first vector's EOI.
    and qword [rsp+32], ~(1 << 9)
    pop rax
    add rsp, 8
    iretq
```

**[Lines 187–209](../../arch/x86_64/cpu.asm#L187-L209)** push 15 registers in reverse `Frame` field order. Save the frame pointer in `RDI` before aligning `RSP` down to 16 bytes and reserving 512 bytes for `fxsave64`. `RSI` points to that second snapshot. `trap` takes both arguments and never returns. `ud2` would signal an unexpected return.

```nasm
.save:
    push rax
    push rbx
    push rcx
    push rdx
    push rdi
    push rsi
    push rbp
    push r8
    push r9
    push r10
    push r11
    push r12
    push r13
    push r14
    push r15
    mov rdi, rsp
    and rsp, -16
    sub rsp, 512
    fxsave64 [rsp]
    mov rsi, rsp
    call trap
    ud2
```

### Local control flow

| Symbol | Meaning |
| --- | --- |
| [`setup_cpu.cs_loaded`](../../arch/x86_64/cpu.asm#L61) | Far return destination after loading the GDT. Execution now uses selector 8 for kernel code. The following instructions reload data selectors and load the task register. |
| [`setup_cpu.gate`](../../arch/x86_64/cpu.asm#L75) | One iteration reads an ISR address with `lodsq`, splits it across the gate's offset fields and advances 16 bytes. The loop fills all 256 IDT entries before the user-callable and double-fault overrides. |
| [`trap_entry.save`](../../arch/x86_64/cpu.asm#L187) | Saves general registers in the reverse of `Frame`'s memory order. Keep RDI pointing at the frame while aligning the stack and reserving 512 bytes for the x87/SSE snapshot passed in RSI. |
| [`resume.mapped`](../../arch/x86_64/cpu.asm#L217) | Both address-space paths meet here. Restore floating-point state, point RSP at the selected frame, pop its integer registers and skip the vector and error before `iretq`. |

### Tables and stacks

```nasm
section .bss
alignb 4096
stack: resb 65536
stack_top:
```

```nasm
section .rodata
vectors:
%assign vector 0
%rep 256
    dq isr%+vector
%assign vector vector+1
%endrep
gdtr: dw gdt_end-gdt-1
      dq gdt
idtr: dw 4095
      dq idt

section .data
align 16
gdt:
    dq 0, 0x00af9a000000ffff, 0x00cf92000000ffff
    dq 0x00cff2000000ffff, 0x00affa000000ffff
tss_desc: dq 0x0000890000000067, 0
gdt_end:
```

```nasm
section .bss
alignb 16
tss: resb 104
alignb 16
idt: resb 4096
emergency: resb 16384
emergency_top:
; Diagnostic only. The paired profile runs a single CPU.
alignb 8
spurious_pic_count: resq 1
spurious_apic_count: resq 1
```

| Symbol | Meaning |
| --- | --- |
| [`stack`](../../arch/x86_64/cpu.asm#L35) | Page-aligned 64 KiB kernel stack in BSS. The boot path and later ring 3 entries use it at different times on this single CPU. |
| [`stack_top`](../../arch/x86_64/cpu.asm#L36) | Address just above the stack allocation. Both `_start` and TSS.RSP0 use it because the x86 stack grows toward lower addresses. |
| [`vectors`](../../arch/x86_64/cpu.asm#L240) | Array of 256 handler addresses built by NASM repetition. `setup_cpu.gate` reads one address per interrupt vector to construct the IDT. |
| [`gdtr`](../../arch/x86_64/cpu.asm#L246) | Operand for `lgdt`. The first word is the table size minus one, followed by the eight-byte address of `gdt`. |
| [`idtr`](../../arch/x86_64/cpu.asm#L248) | Operand for `lidt`. The limit 4,095 includes the last byte of 256 gates of 16 bytes each. The following address points to `idt`. |
| [`gdt`](../../arch/x86_64/cpu.asm#L253) | Segment descriptors for the null entry, kernel code and data, user data and code, followed by the TSS descriptor. The selectors in `prepare` refer to this order. |
| [`tss_desc`](../../arch/x86_64/cpu.asm#L256) | Two consecutive eight-byte slots describe the 64-bit task state segment. `setup_cpu` patches the split base address before `ltr` selects it at `0x28`. |
| [`gdt_end`](../../arch/x86_64/cpu.asm#L257) | Marks the first byte beyond the GDT so `gdtr` can compute the inclusive size limit at assembly time. |
| [`tss`](../../arch/x86_64/cpu.asm#L261) | The 104-byte task state segment holds the kernel stack pointer for privilege changes and IST1 for double faults. Task registers are saved separately in `Task`. |
| [`idt`](../../arch/x86_64/cpu.asm#L263) | Space for the interrupt descriptor table. Each of its 256 gates records a handler address, code selector, stack choice and access flags. |
| [`emergency`](../../arch/x86_64/cpu.asm#L264) | Dedicated 16 KiB stack used through IST1 for a double fault, so the handler can start with a fresh stack. |
| [`emergency_top`](../../arch/x86_64/cpu.asm#L265) | First address past the emergency stack. `setup_cpu` writes it at TSS offset 36 for IST1, selected by the vector 8 gate. |
| [`spurious_pic_count`](../../arch/x86_64/cpu.asm#L268), [`spurious_apic_count`](../../arch/x86_64/cpu.asm#L269) | Separate counts for vectors 39 and 255 since boot. Only the [spurious interrupt checks](../../tools/test_spurious.py) read them. |

## [arch/x86_64/syscall.asm](../../arch/x86_64/syscall.asm)

### User syscall wrapper

- [`invoke`](../../arch/x86_64/syscall.asm#L4) · [Walkthrough](native.md#invoke)

## [arch/x86_64/memcpy.asm](../../arch/x86_64/memcpy.asm)

The [ELF link rules](../../Makefile) redirect `memcpy` calls to `__wrap_memcpy` in both kernel and user programs. The Win64 firmware loader keeps its own runtime. Odin's `memmove` handles overlapping ranges itself and can call `memcpy` for disjoint ranges.

The System V arguments are the destination in RDI, source in RSI and byte count in RDX. The routine returns the original destination in RAX. With the direction flag clear, `rep movsq` copies groups of eight bytes forward, then `rep movsb` copies the remaining zero to seven bytes. Neither step rounds up the range. The [guest exercise](../../user/exercise/main.odin) checks both ends against page protections. Run [the Q35 benchmark](../../tools/bench.py) with `make bench`.

## [arch/x86_64/kernel.ld](../../arch/x86_64/kernel.ld)

### Kernel executable

```ld
ENTRY(_start)
PHDRS {
    code PT_LOAD FLAGS(5);
    ro PT_LOAD FLAGS(4);
    rw PT_LOAD FLAGS(6);
}
SECTIONS {
    . = 0x04000000;
    .text : { *(.text .text.*) } :code
    .rodata ALIGN(4096) : { *(.rodata .rodata.*) } :ro
    .data ALIGN(4096) : { *(.data .data.* .got .got.*) } :rw
    .bss ALIGN(4096) (NOLOAD) : { *(.bss .bss.* COMMON) } :rw
    /DISCARD/ : { *(.eh_frame* .comment .note*) }
}
```

| Symbol | Meaning |
| --- | --- |
| [`_start`](../../arch/x86_64/kernel.ld#L1) | Sets the kernel ELF entry to the assembly label `_start`. The loader jumps there after mapping the kernel segments at linked virtual addresses beginning at `0x04000000`. |
| [`code`](../../arch/x86_64/kernel.ld#L3) | Readable and executable load segment. `FLAGS(5)` combines ELF read (4) and execute (1) for instructions. |
| [`ro`](../../arch/x86_64/kernel.ld#L4) | Read-only load segment. `FLAGS(4)` keeps constant bytes separate from executable code and writable storage. |
| [`rw`](../../arch/x86_64/kernel.ld#L5) | Readable and writable load segment. `FLAGS(6)` combines read and write. It includes both initialized data and zero-filled memory. |
| [`.text`](../../arch/x86_64/kernel.ld#L9) | Collects the main and suffixed text sections into the executable segment at the image's starting address. |
| [`.rodata`](../../arch/x86_64/kernel.ld#L10) | Starts constants at a 4 KiB boundary in the read-only segment. This allows the preceding code page to keep separate execution permissions. |
| [`.data`](../../arch/x86_64/kernel.ld#L11) | Starts writable data on a new page and includes global offset table entries. Its initialized bytes come from the ELF file. |
| [`.bss`](../../arch/x86_64/kernel.ld#L12) | Page-aligned uninitialized storage in the writable segment. `NOLOAD` leaves these bytes out of the file payload. The loading path supplies zeros. |
| [`/DISCARD/`](../../arch/x86_64/kernel.ld#L13) | Drops matching unwind, comment and note sections from the resulting freestanding image. |

## [arch/x86_64/user.ld](../../arch/x86_64/user.ld)

### User executable

```ld
ENTRY(user_main)
PHDRS {
    code PT_LOAD FLAGS(5);
    ro PT_LOAD FLAGS(4);
    rw PT_LOAD FLAGS(6);
}
SECTIONS {
    . = 0x40000000;
    .text : { *(.text .text.*) } :code
    .rodata ALIGN(4096) : { *(.rodata .rodata.*) } :ro
    .data ALIGN(4096) : { *(.data .data.* .got .got.*) } :rw
    .bss ALIGN(4096) (NOLOAD) : { *(.bss .bss.* COMMON) } :rw
    /DISCARD/ : { *(.eh_frame* .comment .note*) }
}
```

| Symbol | Meaning |
| --- | --- |
| [`user_main`](../../arch/x86_64/user.ld#L1) | Makes the exported `user_main` of each separately linked program its first instruction. The script starts the image at `0x40000000`, matching `USER_BASE`. |
| [`code`](../../arch/x86_64/user.ld#L3) | Readable and executable load segment. `FLAGS(5)` combines ELF read (4) and execute (1) for instructions. |
| [`ro`](../../arch/x86_64/user.ld#L4) | Read-only load segment. `FLAGS(4)` keeps constant bytes separate from executable code and writable storage. |
| [`rw`](../../arch/x86_64/user.ld#L5) | Readable and writable load segment. `FLAGS(6)` combines read and write. It includes both initialized data and zero-filled memory. |
| [`.text`](../../arch/x86_64/user.ld#L9) | Collects the main and suffixed text sections into the executable segment at the image's starting address. |
| [`.rodata`](../../arch/x86_64/user.ld#L10) | Starts constants at a 4 KiB boundary in the read-only segment. This allows the preceding code page to keep separate execution permissions. |
| [`.data`](../../arch/x86_64/user.ld#L11) | Starts writable data on a new page and includes global offset table entries. Its initialized bytes come from the ELF file. |
| [`.bss`](../../arch/x86_64/user.ld#L12) | Page-aligned uninitialized storage in the writable segment. `NOLOAD` leaves these bytes out of the file payload. The loading path supplies zeros. |
| [`/DISCARD/`](../../arch/x86_64/user.ld#L13) | Drops matching unwind, comment and note sections from the resulting freestanding image. |

[Back to the function index](README.md)
