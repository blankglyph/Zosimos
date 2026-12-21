bits 64
section .text

; System V memcpy(dst, src, count). The entry paths keep DF clear.
; Odin's memmove calls this only for disjoint ranges. Copy whole words
; and exactly the remaining bytes, even at the end of a mapped page.
global __wrap_memcpy
__wrap_memcpy:
    mov rax, rdi
    cmp rdi, rsi
    je .done
    mov rcx, rdx
    shr rcx, 3
    rep movsq
    mov ecx, edx
    and ecx, 7
    rep movsb
.done:
    ret
