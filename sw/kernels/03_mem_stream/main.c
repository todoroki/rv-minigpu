#include "tiny_gpu.h"

#define STREAM_LEN 64

volatile int32_t gA[STREAM_LEN] = {
     1,  2,  3,  4,  5,  6,  7,  8,  9, 10, 11, 12, 13, 14, 15, 16,
    17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31, 32,
    -1, -2, -3, -4, -5, -6, -7, -8, -9,-10,-11,-12,-13,-14,-15,-16,
    100, 200, 300, 400, -100, -200, -300, -400, 0, 1, -1, 42, -42, 7, -7, 99
};

volatile int32_t gB[STREAM_LEN] = {
    10, 20, 30, 40, 50, 60, 70, 80, 11, 22, 33, 44, 55, 66, 77, 88,
    -5, -6, -7, -8,  5,  6,  7,  8,  1,  2,  3,  4, -1, -2, -3, -4,
    100, 101, 102, 103, 104, 105, 106, 107, 108, 109, 110, 111, 112, 113, 114, 115,
    -50, -60, -70, -80, 50, 60, 70, 80, 123, 456, 789, -123, -456, -789, 0, 1
};

volatile int32_t gC[STREAM_LEN];
volatile int32_t gWawOut;

int main(void) {
    uint32_t tid = gpu_tid();
    uint32_t num_threads = gpu_num_threads();

    for (uint32_t i = tid; i < STREAM_LEN; i += num_threads) {
        int32_t a = gA[i];
        int32_t b = gB[i];
        gC[i] = a * 3 + b + (int32_t)(i ^ 0x5Au);
    }

    /* WAW hazard microtest: overwrite destination register before Load completes */
    if (tid == 0u) {
        int32_t tmp;
        asm volatile(
            "lw %0, 0(%1)\n"
            "li %0, 0x1234\n"
            : "=&r"(tmp)
            : "r"(&gA[0])
            : "memory"
        );
        gWawOut = tmp;
    }

    return 0;
}
