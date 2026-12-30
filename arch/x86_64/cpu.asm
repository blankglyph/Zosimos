bits 64
default rel
section .text
extern kernel_main
global _start, port_in, port_out, port_out16, halt
_start:
    cli
    cld
    lea rsp, [stack_top]
    xor ebp, ebp
    call kernel_main
halt:
    cli
    hlt
    jmp halt

port_in:
    mov dx, di
    xor eax, eax
    in al, dx
    ret
port_out16:
    mov dx, di
    mov ax, si
    out dx, ax
    ret
port_out:
    mov dx, di
    mov al, sil
    out dx, al
    ret

section .bss
alignb 4096
stack: resb 65536
stack_top:

section .text
global setup_cpu, load_tables, flush_page, flush_context, idle, resume, fault_address
extern trap

setup_cpu:
    ; GDT includes a 64-bit TSS. RSP0 is the stack for all ring 3 entries.
    lea rax, [stack_top]
    mov [tss+4], rax
    lea rax, [emergency_top]
    mov [tss+36], rax
    mov word [tss+102], 104         ; no user I/O bitmap
    lea rax, [tss]
    mov [tss_desc+2], ax
    shr rax, 16
    mov [tss_desc+4], al
    mov [tss_desc+7], ah
    shr rax, 16
    mov [tss_desc+8], eax
    lgdt [gdtr]
    push 8
    lea rax, [rel .cs_loaded]
    push rax
    retfq
.cs_loaded:
    mov ax, 0x10
    mov ds, ax
    mov es, ax
    mov ss, ax
    xor eax, eax
    mov fs, ax
    mov gs, ax
    mov ax, 0x28
    ltr ax

    lea rdi, [idt]
    lea rsi, [vectors]
    xor ecx, ecx
.gate:
    lodsq
    mov [rdi], ax
    mov word [rdi+2], 8
    mov byte [rdi+5], 0x8e
    shr rax, 16
    mov [rdi+6], ax
    shr rax, 16
    mov [rdi+8], eax
    add rdi, 16
    inc ecx
    cmp ecx, 256
    jb .gate
    mov byte [idt+128*16+5], 0xee  ; int 0x80 is callable from ring 3
    mov byte [idt+8*16+4], 1       ; double fault uses IST1
    lidt [idtr]

    mov ecx, 0xc0000080            ; EFER.NXE
    rdmsr
    or eax, 1<<11
    wrmsr
    mov rax, cr0
    and rax, ~((1<<2)|(1<<3))
    or rax, (1<<16)|(1<<1)        ; supervisor write protection
    mov cr0, rax
    mov rax, cr4
    or rax, (1<<9)|(1<<10)        ; FXSR and SSE exceptions
    mov cr4, rax
    fninit
    ret

load_tables:
    mov cr3, rdi
    ret
flush_context:
    mov rax, cr3
    mov cr3, rax
    ret
flush_page:
    invlpg [rdi]
    ret
fault_address:
    mov rax, cr2
    ret
idle:
    ; Only a serviced IRQ replaces RAX. A spurious wake leaves zero, so
    ; wait again with the original alarm and no synthetic timer tick.
    xor eax, eax
    sti
    hlt
    cli
    test eax, eax
    jz idle
    ret

; Before paired init there is no independent wakeup for a failed timer.
; Use the same ring-zero IRQ return as idle, without halting or looping
; with interrupts enabled. STI shadows the NOP. RAX is zero or the vector.
global boot_irq_window
boot_irq_window:
    xor eax, eax
    sti
    nop
    cli
    ret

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

trap_entry:
    cld
    ; Idle, the boot timer probe and private memory steps use ring-zero IRQ windows.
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

; Resume a selected user task. Interrupts stay masked until iretq.
resume:
    mov rax, cr3
    cmp rax, rdx
    je .mapped
    mov cr3, rdx
.mapped:
    fxrstor64 [rsi]
    mov rsp, rdi
    pop r15
    pop r14
    pop r13
    pop r12
    pop r11
    pop r10
    pop r9
    pop r8
    pop rbp
    pop rsi
    pop rdi
    pop rdx
    pop rcx
    pop rbx
    pop rax
    add rsp, 16
.user_return:
    iretq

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

section .text
global pci_read, pci_write, pci_command
pci_read:
    mov eax, edi
    mov dx, 0xcf8
    out dx, eax
    mov dx, 0xcfc
    in eax, dx
    ret
pci_write:
    mov eax, edi
    mov dx, 0xcf8
    out dx, eax
    mov dx, 0xcfc
    mov eax, esi
    out dx, eax
    ret
pci_command:
    mov eax, edi
    mov dx, 0xcf8
    out dx, eax
    mov dx, 0xcfc
    mov ax, si
    out dx, ax
    ret
global read_clock, apic_base, read_counter
read_counter:
    lfence
    rdtsc
    shl rdx, 32
    or rax, rdx
    ret
read_clock:
    mov dx, di
    in eax, dx
    and eax, 0xffffff
    ret
apic_base:
    mov ecx, 0x1b
    rdmsr
    shl rdx, 32
    or rax, rdx
    ret
