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
