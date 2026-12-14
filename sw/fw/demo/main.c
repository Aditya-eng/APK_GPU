/* Tessera 9K demo firmware (v2): spinning Gouraud cube, transformed and rendered by the GPU.
 * The CPU only transforms 8 vertices per frame and streams 12 triangles into
 * the command ring; the GPU paces it (END_FRAME blocks until the vblank swap). */
#include "cube_scene.h"
#include "tessera.h"

#define RING_ADDR  0x1800u  /* 0x1800-0x1FFF: 512-word command ring */
#define RING_WORDS 512u

int main(void) {
    uart_puts("Tessera GPU v2, id ");
    uart_puthex(GPU_ID);
    uart_puts("\r\n");
    tsr_ring_init((volatile uint32_t *)RING_ADDR, RING_WORDS);
    for (uint32_t f = 0;; f++) {
        cube_scene_frame(f);
        SYS_LEDS = f >> 3;
        if ((f & 63u) == 63u) {
            uart_puts("frames ");
            uart_puthex(GPU_SWAPS);
            uart_puts(" underruns ");
            uart_puthex(GPU_UNDERRUNS);
            uart_puts("\r\n");
        }
    }
    return 0;
}
