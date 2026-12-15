/* Tessera GPU command-stream helpers, shared by firmware (RV32) and the host model. */
#ifndef TSR_CMD_H
#define TSR_CMD_H
#include <stdint.h>

#define TSR_OP_NOP       0u
#define TSR_OP_SET_REG   1u
#define TSR_OP_TRI       2u
#define TSR_OP_END_FRAME 3u
#define TSR_OP_FENCE     4u
#define TSR_OP_DRAW      5u

#define TSR_HDR(op, args) ((((uint32_t)(op)) << 24) | ((uint32_t)(args) & 0xFFFFFFu))
#define TSR_SET_REG_HDR(first, n) TSR_HDR(TSR_OP_SET_REG, (((uint32_t)(n)) << 8) | (uint32_t)(first))

#define TSR_REG_FLAGS     0u
#define TSR_REG_CLEAR     1u
#define TSR_REG_SCISSOR_X 2u
#define TSR_REG_SCISSOR_Y 3u
/* Geometry registers (SPU v2 vertex transform), SET_REG 16..31 */
#define TSR_REG_M00   16u  /* 3x3 matrix, Q14, row major: 16..24 */
#define TSR_REG_TX    25u  /* translation, model units: 25..27 */
#define TSR_REG_FOCAL 28u  /* focal length, 1/16 pixel */
#define TSR_REG_ZK    29u  /* depth = 65535 - ZK / z */
#define TSR_REG_VPC   30u  /* viewport centre TSR_XY(cx, cy), 1/16 pixel */
#define TSR_REG_NEAR  31u  /* vertices with z < NEAR are culled */
#define TSR_MAX_VERTS 64u  /* per DRAW */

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
/* GPU word address of a buffer the GPU reads (RV32: its RAM address >> 2;
 * host: a copy placed in the model's memory image). */
uint32_t tsr_buf(const uint32_t* p, uint32_t nwords);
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

/* Model-space vertex: s15 coordinates (the transform's units), rgb565 colour. */
#define TSR_VXY(x, y) TSR_XY(x, y)
#define TSR_VZC(z, c) ((((uint32_t)(uint16_t)(int16_t)(z)) << 16) | ((uint32_t)(c) & 0xFFFFu))
#define TSR_IDX(a, b, c) (((uint32_t)(c) << 16) | ((uint32_t)(b) << 8) | (uint32_t)(a))

static inline void tsr_set_regs(uint32_t first, const uint32_t* v, uint32_t n) {
    tsr_emit(TSR_SET_REG_HDR(first, n));
    for (uint32_t i = 0; i < n; i++) tsr_emit(v[i]);
}

/* Transform nverts (<= 64) vertices of vb (2 words each), then draw ntris
 * (<= 255) indexed triangles of ib (one TSR_IDX word each). */
static inline void tsr_draw(const uint32_t* vb, uint32_t nverts, const uint32_t* ib, uint32_t ntris) {
    tsr_emit(TSR_HDR(TSR_OP_DRAW, 0));
    tsr_emit((nverts << 16) | tsr_buf(vb, 2u * nverts));
    tsr_emit((ntris << 16) | tsr_buf(ib, ntris));
}

static inline void tsr_end_frame(void) { tsr_emit(TSR_HDR(TSR_OP_END_FRAME, 0)); }
static inline void tsr_fence(uint32_t v) { tsr_emit(TSR_HDR(TSR_OP_FENCE, v)); }

#endif
