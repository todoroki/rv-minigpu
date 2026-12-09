#ifndef TINY_GPU_H
#define TINY_GPU_H

#include <stdint.h>

#define GPU_EXIT()     asm volatile(".insn i 0x0b, 0, x0, x0, 0" ::: "memory")
#define GPU_BAR_SYNC() asm volatile(".insn i 0x0b, 1, x0, x0, 0" ::: "memory")

#ifdef GPU_SIMT
static inline uint32_t gpu_tid(void) {
    uint32_t v;
    asm volatile("csrr %0, 0xCC0" : "=r"(v));
    return v;
}

static inline uint32_t gpu_wid(void) {
    uint32_t v;
    asm volatile("csrr %0, 0xCC1" : "=r"(v));
    return v;
}

static inline uint32_t gpu_num_threads(void) {
    uint32_t v;
    asm volatile("csrr %0, 0xCC2" : "=r"(v));
    return v;
}

static inline uint32_t gpu_num_warps(void) {
    uint32_t v;
    asm volatile("csrr %0, 0xCC3" : "=r"(v));
    return v;
}
#else
static inline uint32_t gpu_tid(void)         { return 0u; }
static inline uint32_t gpu_wid(void)         { return 0u; }
static inline uint32_t gpu_num_threads(void) { return 1u; }
static inline uint32_t gpu_num_warps(void)   { return 1u; }
#endif

#endif // TINY_GPU_H
