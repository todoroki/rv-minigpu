#include "tiny_gpu.h"

volatile int32_t  gInS[4]   = {-10, 5, -1, 0x7FFFFFFF};
volatile uint32_t gInU[4]   = {0xFFFFFFF6u, 5u, 0xFFFFFFFFu, 0x7FFFFFFFu};
volatile uint8_t  gBytes[4] = {0x80u, 0x7Fu, 0xFFu, 0x01u};
volatile uint16_t gHalfs[2] = {0x8001u, 0x7FFEu};

volatile int32_t  gOut[16];

__attribute__((noinline))
static int32_t fn_add(int32_t a, int32_t b) {
    return a + b;
}

__attribute__((noinline))
static int32_t fn_sub(int32_t a, int32_t b) {
    return a - b;
}

typedef int32_t (*binop_fn_t)(int32_t, int32_t);

int main(void) {
    int32_t s0 = gInS[0]; // -10
    int32_t s1 = gInS[1]; // 5
    uint32_t u0 = gInU[0]; // 0xFFFFFFF6
    uint32_t u1 = gInU[1]; // 5

    /* SLT / SLTU */
    gOut[0] = (s0 < s1) ? 1 : 0;   // 1 (signed: -10 < 5)
    gOut[1] = (u0 < u1) ? 1 : 0;   // 0 (unsigned: 0xFFFFFFF6 > 5)

    /* BLT / BLTU / BGE / BGEU */
    int32_t branch_acc = 0;
    if (s0 < s1)   branch_acc += 1;  else branch_acc += 100; // +1
    if (s0 >= s1)  branch_acc += 200; else branch_acc += 2;  // +2
    if (u0 < u1)   branch_acc += 400; else branch_acc += 4;  // +4
    if (u0 >= u1)  branch_acc += 8;  else branch_acc += 800; // +8
    gOut[2] = branch_acc; // 15

    /* SRA / SRAI vs SRL / SRLI on negative value */
    volatile int32_t sh = 4;
    gOut[3] = (s0 >> 2);                    // SRAI: -3 (0xFFFFFFFD)
    gOut[4] = (int32_t)(u0 >> 2);           // SRLI: 0x3FFFFFFD
    gOut[5] = (s0 >> sh);                   // SRA:  -1 (0xFFFFFFFF)
    gOut[6] = (int32_t)(u0 >> (uint32_t)sh);// SRL:  0x0FFFFFFF

    /* LB / LBU / LH / LHU */
    volatile int8_t*  p_s8  = (volatile int8_t*)gBytes;
    volatile uint8_t* p_u8  = gBytes;
    volatile int16_t* p_s16 = (volatile int16_t*)gHalfs;
    volatile uint16_t* p_u16 = gHalfs;

    gOut[7]  = (int32_t)p_s8[0];   // LB:  -128 (0xFFFFFF80)
    gOut[8]  = (int32_t)p_u8[0];   // LBU: 128  (0x00000080)
    gOut[9]  = (int32_t)p_s16[0];  // LH:  -32767 (0xFFFF8001)
    gOut[10] = (int32_t)p_u16[0];  // LHU: 32769  (0x00008001)

    /* JALR via function pointer */
    volatile uint32_t sel = (uint32_t)(u1 & 1u);
    binop_fn_t fn = sel ? fn_add : fn_sub;
    gOut[11] = fn(s0, s1); // -5

    /* AUIPC check (pc-relative address materialization) */
    uint32_t pc_val = 0;
    asm volatile("auipc %0, 0" : "=r"(pc_val));
    gOut[12] = (int32_t)(pc_val & 0xFFFF0000u); // 0x00000000

    /* Explicit LB / LH / SH coverage (prevent GCC from lowering lb/lh to lbu+slli+srai) */
    int32_t lb_val, lh_val;
    uint16_t sh_val = 0xBEEFu;
    asm volatile("lb %0, 0(%1)" : "=r"(lb_val) : "r"(gBytes) : "memory");
    asm volatile("lh %0, 0(%1)" : "=r"(lh_val) : "r"(gHalfs) : "memory");
    asm volatile("sh %0, 2(%1)" :: "r"(sh_val), "r"(gHalfs) : "memory");
    gOut[13] = lb_val;          // -128 (0xFFFFFF80)
    gOut[14] = lh_val;          // -32767 (0xFFFF8001)
    gOut[15] = (int32_t)gHalfs[1]; // 0x0000BEEF

    return 0;
}
