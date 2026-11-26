/* Tessera 9K SoC register map and helpers (docs/architecture.md sections 7-8). */
#ifndef TESSERA_H
#define TESSERA_H
#include <stdint.h>

#define TSR_REG32(a) (*(volatile uint32_t *)(uintptr_t)(a))

#define GPU_BASE        0x10000000u
#define GPU_ID          TSR_REG32(GPU_BASE + 0x00)
#define GPU_STATUS      TSR_REG32(GPU_BASE + 0x04)
#define GPU_RING_BASE   TSR_REG32(GPU_BASE + 0x08)
#define GPU_RING_MASK   TSR_REG32(GPU_BASE + 0x0C)
#define GPU_RING_WPTR   TSR_REG32(GPU_BASE + 0x10)
#define GPU_RING_RPTR   TSR_REG32(GPU_BASE + 0x14)
#define GPU_CTRL        TSR_REG32(GPU_BASE + 0x18)
#define GPU_FENCE       TSR_REG32(GPU_BASE + 0x1C)
#define GPU_VBLANKS     TSR_REG32(GPU_BASE + 0x20)
#define GPU_SWAPS       TSR_REG32(GPU_BASE + 0x24)
#define GPU_UNDERRUNS   TSR_REG32(GPU_BASE + 0x28)
#define GPU_FRONT_TRIS  TSR_REG32(GPU_BASE + 0x2C)

#define SYS_BASE        0x20000000u
#define SYS_LEDS        TSR_REG32(SYS_BASE + 0x00)
#define SYS_UART        TSR_REG32(SYS_BASE + 0x04)
#define SYS_BUTTONS     TSR_REG32(SYS_BASE + 0x08)
#define SYS_CYCLES      TSR_REG32(SYS_BASE + 0x0C)
#define SYS_SIM_EXIT    TSR_REG32(SYS_BASE + 0x10)

static inline void uart_putc(char c) {
    while (SYS_UART & 1u) { }
    SYS_UART = (uint8_t)c;
}

static inline void uart_puts(const char *s) {
    while (*s) uart_putc(*s++);
}

static inline void uart_puthex(uint32_t v) {
    for (int i = 28; i >= 0; i -= 4) uart_putc("0123456789abcdef"[(v >> i) & 15u]);
}

/* Command ring (tsr_ring.c) */
void tsr_ring_init(volatile uint32_t *base, uint32_t words);

#endif
