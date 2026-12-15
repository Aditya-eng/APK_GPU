/* Command ring writer: tsr_emit() for the RV32 firmware.
 * The CP consumes words as soon as RING_WPTR moves past them (it waits for the
 * rest of a packet), so the write pointer is published after every word. */
#include "tessera.h"
#include "tsr_cmd.h"

static volatile uint32_t *ring;
static uint32_t ring_mask, wp;

void tsr_ring_init(volatile uint32_t *base, uint32_t words) {
    ring = base;
    ring_mask = words - 1u;
    wp = 0;
    GPU_CTRL = 0;
    GPU_RING_BASE = (uint32_t)(uintptr_t)base >> 2;
    GPU_RING_MASK = ring_mask;
    GPU_RING_WPTR = 0;
    GPU_CTRL = 1;
}

void tsr_emit(uint32_t w) {
    const uint32_t next = (wp + 1u) & ring_mask;
    while (next == GPU_RING_RPTR) { }  /* ring full: wait for the CP */
    ring[wp] = w;
    wp = next;
    GPU_RING_WPTR = wp;
}

uint32_t tsr_buf(const uint32_t *p, uint32_t nwords) {
    (void)nwords;
    return (uint32_t)(uintptr_t)p >> 2;
}
