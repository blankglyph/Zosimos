bits 64
section .text
global invoke
invoke:
    mov rax, rdi
    mov rdi, rsi
    mov rsi, rdx
    mov rdx, rcx
    mov rcx, r8
    int 0x80
    ret
