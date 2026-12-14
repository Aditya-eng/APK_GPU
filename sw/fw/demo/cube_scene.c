/* Spinning Gouraud cube. Compiled twice: for the RV32 firmware and for the
 * host model (sim reference), so both must produce identical images.
 * v2: the GPU transforms the vertices (SPU geometry pass). Per frame the CPU
 * only looks up a 3x3 rotation in the sine table and emits 25 command words;
 * the vertex and index buffers are static and read by the GPU from RAM. */
#include "cube_scene.h"
#include "sintab.h"
#include "tsr_cmd.h"

#define FOCAL 170          /* pixels */
#define CAM_Z (4 * 256)    /* cube centre distance, Q8 model units */
#define HALF 256

#define V(x, y, z, c) TSR_VXY(x, y), TSR_VZC(z, c)
static const uint32_t cube_vb[16] = {
    V(-HALF, -HALF, -HALF, TSR_RGB565(255, 40, 40)),  V(HALF, -HALF, -HALF, TSR_RGB565(255, 220, 40)),
    V(HALF, HALF, -HALF, TSR_RGB565(40, 255, 60)),    V(-HALF, HALF, -HALF, TSR_RGB565(40, 230, 255)),
    V(-HALF, -HALF, HALF, TSR_RGB565(60, 60, 255)),   V(HALF, -HALF, HALF, TSR_RGB565(230, 60, 255)),
    V(HALF, HALF, HALF, TSR_RGB565(255, 255, 255)),   V(-HALF, HALF, HALF, TSR_RGB565(255, 140, 20)),
};

/* Quads with outward normals, counter-clockwise seen from outside, split in two. */
#define Q(a, b, c, d) TSR_IDX(a, b, c), TSR_IDX(a, c, d)
static const uint32_t cube_ib[12] = {
    Q(0, 3, 2, 1), Q(4, 5, 6, 7), Q(0, 4, 7, 3), Q(1, 2, 6, 5), Q(0, 1, 5, 4), Q(3, 7, 6, 2),
};

static int isin(int a) { return tsr_sintab[a & 255]; }
static int icos(int a) { return tsr_sintab[(a + 64) & 255]; }

void cube_scene_frame(uint32_t frame) {
    const int ax = (int)(frame * 3u), ay = (int)(frame * 2u);
    const int sx = isin(ax), cx = icos(ax), sy = isin(ay), cy = icos(ay);
    /* rotate about X, then about Y; the four products come from product-to-sum
     * identities on the sine table, so the CPU does no multiplies at all */
    const int cm = icos(ax - ay), cp = icos(ax + ay), sm = isin(ax - ay), sp = isin(ax + ay);
    const uint32_t g[16] = {
        (uint32_t)cy, (uint32_t)((cm - cp) >> 1), (uint32_t)((sp - sm) >> 1),  /* cy, sx*sy, cx*sy */
        0, (uint32_t)cx, (uint32_t)-sx,
        (uint32_t)-sy, (uint32_t)((sp + sm) >> 1), (uint32_t)((cm + cp) >> 1), /* -sy, sx*cy, cx*cy */
        0, 0, CAM_Z,
        FOCAL * 16, 65535u * 256u, TSR_XY(160 * 16, 120 * 16), 256,
    };
    tsr_set_regs(TSR_REG_M00, g, 16);
    tsr_set_reg(TSR_REG_FLAGS, TSR_F_CULL_NEG | TSR_ZFUNC(TSR_Z_LESS) | TSR_F_ZWRITE |
                                   TSR_F_GOURAUD | TSR_F_DITHER);
    tsr_set_reg(TSR_REG_CLEAR, TSR_RGB565(16, 24, 64));
    cube_scene_draw();
    tsr_end_frame();
}

void cube_scene_draw(void) { tsr_draw(cube_vb, 8, cube_ib, 12); }
