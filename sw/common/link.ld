ENTRY(_start)

MEMORY
{
    IMEM (rx)  : ORIGIN = 0x00000000, LENGTH = 64K
    DMEM (rwx) : ORIGIN = 0x80000000, LENGTH = 64K
}

SECTIONS
{
    .text : {
        *(.text.init)
        *(.text*)
        *(.high_text)
    } > IMEM

    .rodata : ALIGN(4) {
        *(.rodata*)
    } > DMEM

    .data : ALIGN(4) {
        *(.data*)
        *(.sdata*)
    } > DMEM

    .bss : ALIGN(4) {
        __bss_start = .;
        *(.bss*)
        *(.sbss*)
        *(COMMON)
        . = ALIGN(4);
        __bss_end = .;
    } > DMEM

    _stack_top = ORIGIN(DMEM) + LENGTH(DMEM) - 16;
}
