#include "tiny_gpu.h"

volatile int32_t gIn[4] = {10, 20, 30, 40};
volatile int32_t gOut[16];

int main(void) {
    volatile int32_t *in  = gIn;
    volatile int32_t *out = gOut;

    /* 1. EX/MEM -> EX forwarding (rs1 & rs2) */
    asm volatile(
        "li   t0, 10\n"
        "li   t1, 20\n"
        "add  t2, t0, t1\n"
        "add  t3, t2, t0\n"
        "sw   t3, 0(%0)\n"
        :
        : "r"(out)
        : "t0", "t1", "t2", "t3", "memory"
    );

    /* 2. MEM/WB -> EX forwarding (rs1 & rs2) */
    asm volatile(
        "li   t0, 5\n"
        "li   t1, 7\n"
        "nop\n"
        "add  t2, t0, t1\n"
        "sw   t2, 4(%0)\n"
        :
        : "r"(out)
        : "t0", "t1", "t2", "memory"
    );

    /* 3. WB -> ID internal bypass (3 instructions apart) */
    asm volatile(
        "li   t0, 33\n"
        "nop\n"
        "nop\n"
        "add  t1, t0, zero\n"
        "sw   t1, 8(%0)\n"
        :
        : "r"(out)
        : "t0", "t1", "memory"
    );

    /* 4. Forwarding to Store rs2 (after ALU and after Load) */
    asm volatile(
        "li   t0, 11\n"
        "addi t0, t0, 22\n"
        "sw   t0, 12(%0)\n"
        "lw   t1, 0(%1)\n"
        "sw   t1, 16(%0)\n"
        :
        : "r"(out), "r"(in)
        : "t0", "t1", "memory"
    );

    /* 5. JAL / JALR PC+4 (ra) check + forwarding into JALR target */
    asm volatile(
        "la   t4, 1f\n"
        "jal  ra, 1f\n"
        "addi t0, zero, 99\n"
        "nop\n"
        "1:\n"
        "sub  t1, ra, t4\n"
        "sw   t1, 20(%0)\n"
        "la   t0, 2f\n"
        "la   t4, 2f\n"
        "addi t0, t0, 4\n"
        "jalr ra, 0(t0)\n"
        "li   t2, 111\n"
        "li   t2, 222\n"
        "2:\n"
        "nop\n"
        "sub  t3, ra, t4\n"
        "sw   t3, 24(%0)\n"
        :
        : "r"(out)
        : "ra", "t0", "t1", "t2", "t3", "t4", "memory"
    );

    /* 6. Load-Use hazard (ALU and Branch immediately after lw) */
    asm volatile(
        "lw   t0, 4(%1)\n"
        "addi t1, t0, 5\n"
        "sw   t1, 28(%0)\n"
        "lw   t0, 8(%1)\n"
        "li   t1, 30\n"
        "lw   t2, 8(%1)\n"
        "beq  t2, t1, 3f\n"
        "li   t3, 999\n"
        "j    4f\n"
        "3:\n"
        "li   t3, 777\n"
        "4:\n"
        "sw   t3, 32(%0)\n"
        :
        : "r"(out), "r"(in)
        : "t0", "t1", "t2", "t3", "memory"
    );

    /* 7. Branch taken 2-instruction flush (speculative stores must be cancelled) */
    asm volatile(
        "li   t0, 1\n"
        "li   t1, 1\n"
        "beq  t0, t1, 5f\n"
        "sw   t0, 36(%0)\n"
        "sw   t0, 40(%0)\n"
        "5:\n"
        "li   t2, 55\n"
        "sw   t2, 44(%0)\n"
        :
        : "r"(out)
        : "t0", "t1", "t2", "memory"
    );

    /* 8. mem_stall in MEM concurrent with ex_redirect in EX (lw immediately followed by taken branch) */
    asm volatile(
        "li   t1, 1\n"
        "lw   t0, 12(%1)\n"
        "beq  t1, t1, 6f\n"
        "sw   t1, 48(%0)\n"
        "sw   t1, 52(%0)\n"
        "6:\n"
        "sw   t0, 56(%0)\n"
        :
        : "r"(out), "r"(in)
        : "t0", "t1", "memory"
    );

    /* 9. Speculative EXIT in ID/IF cancelled by preceding taken branch */
    asm volatile(
        "li   t0, 1\n"
        "beq  t0, t0, 7f\n"
        ".insn i 0x0b, 0, x0, x0, 0\n"
        "nop\n"
        "7:\n"
        "li   t1, 888\n"
        "sw   t1, 60(%0)\n"
        :
        : "r"(out)
        : "t0", "t1", "memory"
    );

    return 0;
}
