/* Spinning Gouraud cube. Compiled twice: for the RV32IM firmware and for the
 * host model (sim reference), so both must produce identical command words.
 * Integer-only: Q8 model space, Q14 rotation, s11.4 screen space. */
#include "cube_scene.h"
#include "sintab.h"
#include "tsr_cmd.h"

#define FOCAL 170          /* pixels */
#define CAM_Z (4 * 256)    /* cube centre distance, Q8 */
#define HALF 256

static const int16_t cube_v[8][3] = {
    {-HALF, -HALF, -HALF}, {HALF, -HALF, -HALF}, {HALF, HALF, -HALF}, {-HALF, HALF, -HALF},
    {-HALF, -HALF, HALF},  {HALF, -HALF, HALF},  {HALF, HALF, HALF},  {-HALF, HALF, HALF},
};

static const uint16_t cube_c[8] = {
    TSR_RGB565(255, 40, 40),   TSR_RGB565(255, 220, 40), TSR_RGB565(40, 255, 60),
    TSR_RGB565(40, 230, 255),  TSR_RGB565(60, 60, 255),  TSR_RGB565(230, 60, 255),
    TSR_RGB565(255, 255, 255), TSR_RGB565(255, 140, 20),
};

/* Quads with outward normals, counter-clockwise seen from outside. */
static const uint8_t cube_q[6][4] = {
    {0, 3, 2, 1}, {4, 5, 6, 7}, {0, 4, 7, 3}, {1, 2, 6, 5}, {0, 1, 5, 4}, {3, 7, 6, 2},
};

static int isin(int a) { return tsr_sintab[a & 255]; }
static int icos(int a) { return tsr_sintab[(a + 64) & 255]; }

void cube_scene_frame(uint32_t frame) {
    const int ax = (int)(frame * 3u), ay = (int)(frame * 2u);
    const int sx = isin(ax), cx = icos(ax), sy = isin(ay), cy = icos(ay);
    uint32_t xy[8], zc[8];
    for (int i = 0; i < 8; i++) {
        const int x = cube_v[i][0], y = cube_v[i][1], z = cube_v[i][2];
        const int y1 = (y * cx - z * sx) >> 14;   /* rotate about X */
        const int z1 = (y * sx + z * cx) >> 14;
        const int x2 = (x * cy + z1 * sy) >> 14;  /* then about Y */
        const int z2 = (z1 * cy - x * sy) >> 14;
        const int zv = z2 + CAM_Z;
        const int px = 160 * 16 + (x2 * FOCAL * 16) / zv;
        const int py = 120 * 16 - (y1 * FOCAL * 16) / zv;
        const int depth = 65535 - (65535 * 256) / zv;  /* affine in 1/z */
        xy[i] = TSR_XY(px, py);
        zc[i] = TSR_ZC(depth, cube_c[i]);
    }
    tsr_set_reg(TSR_REG_FLAGS, TSR_F_CULL_NEG | TSR_ZFUNC(TSR_Z_LESS) | TSR_F_ZWRITE |
                                   TSR_F_GOURAUD | TSR_F_DITHER);
    tsr_set_reg(TSR_REG_CLEAR, TSR_RGB565(16, 24, 64));
    for (int q = 0; q < 6; q++) {
        const uint8_t* f = cube_q[q];
        tsr_tri(xy[f[0]], zc[f[0]], xy[f[1]], zc[f[1]], xy[f[2]], zc[f[2]]);
        tsr_tri(xy[f[0]], zc[f[0]], xy[f[2]], zc[f[2]], xy[f[3]], zc[f[3]]);
    }
    tsr_end_frame();
}
