bits 64
section .text
global putc, enter_kernel
putc:
    mov al, cl
    mov dx, 0x3f8
    out dx, al
    ret

; The PE application passes arguments in RCX/RDX. The ELF entry expects RDI.
enter_kernel:
    cli
    cld
    mov rdi, rdx
    jmp rcx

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
