#include "tiny_gpu.h"

/* .rodata test */
static const int32_t kWeights[4] = {10, -3, 7, 4};

/* .data test */
static int32_t gDataInit[4] = {1, 2, 3, 4};

/* .bss test (must be zero-initialized by ELF loader) */
volatile int32_t gResult[4];
volatile uint8_t gByteBuf[4];

__attribute__((noinline))
static int32_t clamp_add(int32_t a, int32_t b) {
    int32_t sum = a + b;
    if (sum < 0) {
        return 0;
    }
    return sum;
}

int main(void) {
    int32_t acc = 0;
    for (int i = 0; i < 4; i++) {
        int32_t v = clamp_add(kWeights[i], gDataInit[i]);
        acc += v;
        gResult[i] = v;
    }
    gResult[3] += acc;

    /* Test byte/halfword store & load */
    gByteBuf[0] = (uint8_t)0xAB;
    gByteBuf[1] = (uint8_t)0xCD;
    uint32_t combined = ((uint32_t)gByteBuf[1] << 8) | (uint32_t)gByteBuf[0];
    gResult[2] = (int32_t)combined;

    return 0;
}
