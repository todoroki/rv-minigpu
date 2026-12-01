#ifndef TINY_GPU_H
#define TINY_GPU_H

#include <stdint.h>

#define GPU_EXIT()     asm volatile(".insn i 0x0b, 0, x0, x0, 0" ::: "memory")
#define GPU_BAR_SYNC() asm volatile(".insn i 0x0b, 1, x0, x0, 0" ::: "memory")

#endif // TINY_GPU_H
