bits 64
section .text
global putc, enter_kernel
global boot_status
boot_status:
    in al, 0xe9
    cmp al, 0xe9
    jne .done
    mov al, cl
    out 0xe9, al
.done:
    ret

putc:
    mov al, cl
    mov dx, 0x3f8
    out dx, al
    ret

; Keep both instructions on one executable page. The loader maps that
; page at its current address and the kernel replaces the transition root.
global bridge_address, alternate_address
bridge_address:
    lea rax, [rel switch_root]
    ret
alternate_address:
%ifdef PAIRED_HANDOFF
    lea rax, [rel alternate_root]
%else
    xor eax, eax
%endif
    ret
enter_kernel:
    cli
    cld
    mov r10, rcx
    mov rdi, rdx
    mov ecx, 0xc0000080
    rdmsr
    or eax, 1<<11                 ; NXE before walking NX entries
    wrmsr
    mov rax, cr0
    or rax, 1<<16                 ; supervisor writes obey read-only pages
    mov cr0, rax
    mov rax, cr4
    and rax, ~(1<<7)              ; discard inherited global translations
    mov cr4, rax
%ifdef PAIRED_HANDOFF
    test r9, r9                   ; select from two fixed sites only
    jnz alternate_root
%endif
    align 16
switch_root:
    mov cr3, r8
    jmp r10

%ifdef PAIRED_HANDOFF
; Space between sites in the loaded image costs no file padding.
; Check both against the actual linked segments on every boot.
section .reserve bss align=4096
    resb 384*1024
section .standby code align=16
alternate_root:
    mov cr3, r8
    jmp r10
section .text
%endif

; Check the final firmware state after ExitBootServices. The paired
; kernel uses four-level paging, xAPIC, RDTSC, MSRs and FXSAVE64.
; It cannot switch extra task state or access user mappings under SMAP.
global paired_cpu_ready, stop_loader
paired_cpu_ready:
    cli
    push rbx
    mov eax, 1
    cpuid
    ; FPU, TSC, MSR, APIC, FXSR, SSE, SSE2
    and edx, 0x07000231
    cmp edx, 0x07000231
    jne .no
    mov rax, cr4
    ; LA57, FSGSBASE, PCIDE, OSXSAVE, SMAP, PKE, CET, PKS
    test eax, (1<<12)|(1<<16)|(1<<17)|(1<<18)|(1<<21)|(1<<22)|(1<<23)|(1<<24)
    jnz .no
    mov eax, 1
    pop rbx
    ret
.no:
    xor eax, eax
    pop rbx
    ret

stop_loader:
    cli
    hlt
    jmp stop_loader

; Required by the Win64 object format when LLVM emits floating-point code.
section .data
global _fltused
_fltused: dd 0

section .text
global nx_supported
nx_supported:
    push rbx
    mov eax, 0x80000000
    cpuid
    cmp eax, 0x80000001
    jb .no
    mov eax, 0x80000001
    cpuid
    mov eax, edx
    shr eax, 20
    and eax, 1
    pop rbx
    ret
.no:
    xor eax, eax
    pop rbx
    ret

; The paired image builder fills these two SHA-256 pins in the EFI copy.
section .rdata
kit_pins: db 'ZOSIMOS-Q35-OFFLINE-V1:'
    times 64 db 0
section .text
global approved_kit
approved_kit:
    lea rax, [rel kit_pins + 23]
    ret
