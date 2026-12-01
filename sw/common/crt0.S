    .section .text.init
    .globl _start
_start:
    la   sp, _stack_top
    call main
    .insn i 0x0b, 0, x0, x0, 0   /* GPU_EXIT */
1:
    j    1b
