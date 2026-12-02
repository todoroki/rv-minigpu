    .section .text.init
    .globl _start
_start:
    la   sp, _stack_top
#ifdef GPU_SIMT
    csrr t0, 0xCC0          /* tid */
    slli t0, t0, 8          /* tid * 256 */
    sub  sp, sp, t0         /* sp = _stack_top - tid * 256 */
#endif
    call main
    .insn i 0x0b, 0, x0, x0, 0   /* GPU_EXIT */
1:
    j    1b
