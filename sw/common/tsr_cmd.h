/* Tessera GPU command-stream helpers, shared by firmware (RV32) and the host model. */
#ifndef TSR_CMD_H
#define TSR_CMD_H
#include <stdint.h>

#define TSR_OP_NOP       0u
#define TSR_OP_SET_REG   1u
#define TSR_OP_TRI       2u
#define TSR_OP_END_FRAME 3u
#define TSR_OP_FENCE     4u

#define TSR_HDR(op, args) ((((uint32_t)(op)) << 24) | ((uint32_t)(args) & 0xFFFFFFu))
#define TSR_SET_REG_HDR(first, n) TSR_HDR(TSR_OP_SET_REG, (((uint32_t)(n)) << 8) | (uint32_t)(first))

#define TSR_REG_FLAGS     0u
#define TSR_REG_CLEAR     1u
#define TSR_REG_SCISSOR_X 2u
#define TSR_REG_SCISSOR_Y 3u

#define TSR_F_CULL_POS (1u << 0) /* cull clockwise (area > 0) triangles   */
#define TSR_F_CULL_NEG (1u << 1) /* cull counter-clockwise triangles      */
#define TSR_ZFUNC(n)   (((uint32_t)(n) & 3u) << 2)
#define TSR_Z_ALWAYS  0u
#define TSR_Z_LESS    1u
#define TSR_Z_LEQUAL  2u
#define TSR_Z_GREATER 3u
#define TSR_F_ZWRITE   (1u << 4)
#define TSR_F_GOURAUD  (1u << 5)
#define TSR_F_DITHER   (1u << 6)

/* x, y are s11.4 sub-pixel coordinates; pixel centres are at 16*p + 8. */
#define TSR_XY(x, y) ((((uint32_t)(uint16_t)(int16_t)(y)) << 16) | (uint32_t)(uint16_t)(int16_t)(x))
#define TSR_ZC(z, c) ((((uint32_t)(z) & 0xFFFFu) << 16) | ((uint32_t)(c) & 0xFFFFu))
#define TSR_RGB565(r, g, b) ((uint32_t)((((r) >> 3) << 11) | (((g) >> 2) << 5) | ((b) >> 3)))
#define TSR_SCISSOR(lo, hi) ((((uint32_t)(hi) & 0xFFFu) << 16) | ((uint32_t)(lo) & 0xFFFu))

#ifdef __cplusplus
extern "C" {
#endif
/* Provided by the platform: the RV32 ring writer, or a vector on the host. */
void tsr_emit(uint32_t word);
#ifdef __cplusplus
}
#endif

static inline void tsr_set_reg(uint32_t reg, uint32_t value) {
    tsr_emit(TSR_SET_REG_HDR(reg, 1));
    tsr_emit(value);
}

static inline void tsr_tri(uint32_t xy0, uint32_t zc0, uint32_t xy1, uint32_t zc1,
                           uint32_t xy2, uint32_t zc2) {
    tsr_emit(TSR_HDR(TSR_OP_TRI, 0));
    tsr_emit(xy0); tsr_emit(zc0);
    tsr_emit(xy1); tsr_emit(zc1);
    tsr_emit(xy2); tsr_emit(zc2);
}

static inline void tsr_end_frame(void) { tsr_emit(TSR_HDR(TSR_OP_END_FRAME, 0)); }
static inline void tsr_fence(uint32_t v) { tsr_emit(TSR_HDR(TSR_OP_FENCE, v)); }

#endif
