#include "tiny_gpu.h"

#define VEC_LEN 16

volatile int32_t gA[VEC_LEN] = {
    10, -20, 300, -400,
    0x10000, -0x20000, 0x7FFFFFFF, -0x80000000,
    123456, -654321, 7, -9,
    0x40000000, -0x40000000, 15, 25
};

volatile int32_t gB[VEC_LEN] = {
    3, 5, -7, 11,
    0x10000, 0x20000, 2, 2,
    654321, 123456, -8, -9,
    4, 4, 16, -25
};

volatile int32_t  gC[VEC_LEN]; // A + B
volatile int32_t  gD[VEC_LEN]; // A * B (MUL)
volatile int32_t  gE[VEC_LEN]; // MULH + MULHU + MULHSU MAC check

int main(void) {
    uint32_t tid = gpu_tid();
    uint32_t num_threads = gpu_num_threads();

    for (uint32_t i = tid; i < VEC_LEN; i += num_threads) {
        int32_t a = gA[i];
        int32_t b = gB[i];

        gC[i] = a + b;
        gD[i] = a * b;

        int32_t  hi_ss = (int32_t)(((int64_t)a * (int64_t)b) >> 32);
        uint32_t hi_uu = (uint32_t)(((uint64_t)(uint32_t)a * (uint64_t)(uint32_t)b) >> 32);
        int32_t  hi_su = (int32_t)(((int64_t)a * (int64_t)(uint64_t)(uint32_t)b) >> 32);

        gE[i] = hi_ss + (int32_t)hi_uu + hi_su;
    }

    return 0;
}
