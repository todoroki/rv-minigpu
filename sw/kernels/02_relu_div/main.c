#include "tiny_gpu.h"

volatile int32_t  gIn[4]       = {-10, 20, -30, 40};
volatile uint32_t gValidArr[2] = {0xCAFEBABEu, 0x12345678u};

volatile int32_t  gOutBasic[4];
volatile int32_t  gOutNested[4];
volatile int32_t  gOutLoop[4];
volatile int32_t  gOutCall[4];
volatile int32_t  gOutJalr[4];
volatile uint32_t gOutOob[4];
volatile uint32_t gOutExit[4];

typedef int32_t (*op_fn_t)(int32_t);

/* Placed before main (lower address) */
__attribute__((noinline))
static int32_t fn_lane0(int32_t x) { return x + 100; }

__attribute__((noinline))
static int32_t fn_lane1(int32_t x) { return x * 2; }

__attribute__((noinline))
static int32_t fn_lane2(int32_t x) { return -x + 50; }

__attribute__((noinline))
static int32_t fn_lane3(int32_t x) { return (x << 1) + 7; }

/* Forward declarations for high-address functions */
static int32_t high_mid(int32_t x);
static int32_t high_leaf(int32_t x);

int main(void) {
    uint32_t tid = gpu_tid();
    int32_t  val = gIn[tid];

    /* 1. Basic if-else (ReLU + negate) */
    if (val < 0) {
        gOutBasic[tid] = -val;
    } else {
        gOutBasic[tid] = val + 1;
    }

    /* 2. Nested if-else (4 distinct paths across 4 lanes) */
    if (tid < 2) {
        if (tid == 0) {
            gOutNested[tid] = val + 10;
        } else {
            gOutNested[tid] = val + 20;
        }
    } else {
        if (tid == 2) {
            gOutNested[tid] = val + 30;
        } else {
            gOutNested[tid] = val + 40;
        }
    }

    /* 3. Variable-length loop per thread */
    int32_t acc = 0;
    int32_t limit = (int32_t)((tid + 1u) * 3u);
    for (int32_t k = 0; k < limit; k++) {
        acc += (k + 1) * (int32_t)(tid + 1u);
    }
    gOutLoop[tid] = acc;

    /* 4. Divergent nested function calls (to higher addresses) */
    if ((tid & 1u) != 0u) {
        gOutCall[tid] = high_mid(val);
    } else {
        gOutCall[tid] = val * 3;
    }

    /* 5. Per-lane JALR via function pointer table */
    op_fn_t fn_table[4] = {fn_lane0, fn_lane1, fn_lane2, fn_lane3};
    gOutJalr[tid] = fn_table[tid](val);

    /* 6. Inactive-lane OOB resilience test (load pointers BEFORE branch) */
    volatile uint32_t * volatile ptrs[4] = {
        &gValidArr[0],
        &gValidArr[1],
        (volatile uint32_t *)0x00000000u,
        (volatile uint32_t *)0xDEADBEEFu
    };
    volatile uint32_t *p = ptrs[tid];
    if (tid < 2u) {
        gOutOob[tid] = *p;
    } else {
        gOutOob[tid] = 0x1234u + tid;
    }

    /* 7. Early EXIT on subset of threads (per-thread exited[t] test) */
    if (tid < 2u) {
        gOutExit[tid] = 0x1000u + tid;
        GPU_EXIT();
    }
    gOutExit[tid] = 0x2000u + tid;

    return 0;
}

/* Placed after main (higher addresses than caller) */
__attribute__((noinline, section(".high_text")))
static int32_t high_leaf(int32_t x) {
    return (x * 5) + 17;
}

__attribute__((noinline, section(".high_text")))
static int32_t high_mid(int32_t x) {
    int32_t t = high_leaf(x + 2);
    return t + 9;
}
