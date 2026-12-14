// tsr_ref — Tessera golden-model command line tool.
//
//   tsr_ref scene <basic|random|grid|ties|cube|cubeseq|mesh3d|overflow>[,name...] <frames> <out.hex>
//                 (frames 0: each scene's default count; DRAW buffers go to "@c00" in out.hex)
//   tsr_ref render <cmds.hex> <out_prefix>     -> <prefix>_<k>.ppm, <prefix>_<k>.rec.hex
//   tsr_ref setupvec <seed> <count> <in.hex> <exp.hex>
//   tsr_ref selftest
#include <cmath>
#include <cstdlib>
#include <cstring>
#include <string>
#ifndef M_PI
#define M_PI 3.14159265358979323846
#endif

#include "../sw/common/tsr_cmd.h"
#include "../sw/fw/demo/cube_scene.h"
#include "tsr_model.h"

using namespace tsr;

static std::vector<uint32_t>* g_out = nullptr;
extern "C" void tsr_emit(uint32_t w) { g_out->push_back(w); }

// DRAW buffers: copied into the scene's data section (word address DATA_BASE),
// identical buffers shared.
static const uint32_t DATA_BASE = 0xC00;
static std::vector<uint32_t> g_data;
extern "C" uint32_t tsr_buf(const uint32_t* p, uint32_t n) {
    for (size_t a = 0; a + n <= g_data.size(); a++)
        if (std::equal(p, p + n, g_data.begin() + long(a))) return DATA_BASE + uint32_t(a);
    const uint32_t a = DATA_BASE + uint32_t(g_data.size());
    g_data.insert(g_data.end(), p, p + n);
    return a;
}

struct Rng {
    uint32_t s;
    explicit Rng(uint32_t seed) : s(seed ? seed : 1) {}
    uint32_t next() { s ^= s << 13; s ^= s >> 17; s ^= s << 5; return s; }
    int range(int lo, int hi) { return lo + int(next() % uint32_t(hi - lo + 1)); }
    bool chance(int pct) { return int(next() % 100) < pct; }
};

static uint32_t px(double p) { return uint32_t(int32_t(std::lround(p * 16.0))); }  // pixels -> s11.4

static void tri_px(double x0, double y0, double x1, double y1, double x2, double y2, uint32_t z0,
                   uint32_t z1, uint32_t z2, uint32_t c0, uint32_t c1, uint32_t c2) {
    tsr_tri(TSR_XY(px(x0), px(y0)), TSR_ZC(z0, c0), TSR_XY(px(x1), px(y1)), TSR_ZC(z1, c1),
            TSR_XY(px(x2), px(y2)), TSR_ZC(z2, c2));
}

static const uint32_t RED = TSR_RGB565(255, 0, 0), GRN = TSR_RGB565(0, 255, 0),
                      BLU = TSR_RGB565(0, 0, 255), YEL = TSR_RGB565(255, 230, 0),
                      WHT = TSR_RGB565(255, 255, 255), MAG = TSR_RGB565(255, 0, 255),
                      CYN = TSR_RGB565(0, 255, 255), GRY = TSR_RGB565(96, 96, 96);

static void scene_basic(int frames) {
    for (int f = 0; f < frames; f++) {
        const double o = f * 7.25;  // move things a little per frame
        tsr_set_reg(TSR_REG_CLEAR, TSR_RGB565(20, 30, 50));
        // huge background triangle far away, coordinates well outside the screen
        tsr_set_reg(TSR_REG_FLAGS, TSR_ZFUNC(TSR_Z_LESS) | TSR_F_ZWRITE | TSR_F_GOURAUD);
        tri_px(-1500, -1200, 1900, -900, 160, 1800, 60000, 60000, 60000, GRY, TSR_RGB565(40, 40, 90), GRY);
        // big Gouraud triangle
        tri_px(20 + o, 20, 300, 40 + o, 160, 220, 30000, 30000, 30000, RED, GRN, BLU);
        // flat triangle nearer (provoking colour = v0) partially covering it
        tsr_set_reg(TSR_REG_FLAGS, TSR_ZFUNC(TSR_Z_LESS) | TSR_F_ZWRITE);
        tri_px(40, 150, 120 + o, 60, 200, 200, 20000, 20000, 40000, YEL, RED, BLU);
        // counter-clockwise, dithered Gouraud
        tsr_set_reg(TSR_REG_FLAGS, TSR_ZFUNC(TSR_Z_LEQUAL) | TSR_F_ZWRITE | TSR_F_GOURAUD | TSR_F_DITHER);
        tri_px(250.3, 120.7, 200.1, 230.9, 310.6, 230.2, 10000, 15000, 25000, WHT, MAG, CYN);
        // partially off-screen top-left
        tri_px(-50, -30, 100.5, 10.25, -20, 120.75, 5000, 5000, 5000, CYN, CYN, BLU);
        // sub-pixel sized and sliver triangles
        tri_px(150.3, 100.2, 151.1, 100.6, 150.6, 101.4, 100, 100, 100, WHT, WHT, WHT);
        tri_px(10, 230, 310, 232.5, 11, 231, 100, 200, 300, YEL, MAG, YEL);
        // degenerate (collinear) - must be rejected
        tri_px(10, 10, 20, 20, 30, 30, 0, 0, 0, RED, RED, RED);
        // GREATER test: only draws where the stored depth is nearer than ours
        tsr_set_reg(TSR_REG_FLAGS, TSR_ZFUNC(TSR_Z_GREATER) | TSR_F_GOURAUD);
        tri_px(60, 100, 280, 110, 170, 180, 45000, 45000, 45000, GRN, GRN, YEL);
        // scissor
        tsr_set_reg(TSR_REG_SCISSOR_X, TSR_SCISSOR(200, 260));
        tsr_set_reg(TSR_REG_SCISSOR_Y, TSR_SCISSOR(10, 60));
        tsr_set_reg(TSR_REG_FLAGS, TSR_ZFUNC(TSR_Z_ALWAYS) | TSR_F_GOURAUD | TSR_F_DITHER);
        tri_px(150, 0, 319, 5, 240, 90, 0, 0, 0, BLU, WHT, RED);
        tsr_set_reg(TSR_REG_SCISSOR_X, TSR_SCISSOR(0, 319));
        tsr_set_reg(TSR_REG_SCISSOR_Y, TSR_SCISSOR(0, 239));
        // culled triangles (one of each sign)
        tsr_set_reg(TSR_REG_FLAGS, TSR_F_CULL_POS);
        tri_px(100, 10, 140, 10, 120, 40, 0, 0, 0, RED, RED, RED);  // clockwise -> culled
        tsr_set_reg(TSR_REG_FLAGS, TSR_F_CULL_NEG);
        tri_px(100, 10, 120, 40, 140, 10, 0, 0, 0, MAG, MAG, MAG);  // ccw -> culled
        tsr_fence(0x100 + f);
        tsr_end_frame();
    }
}

static void random_tri(Rng& r, int maxsize) {
    const double cx = r.range(-40 * 16, 360 * 16) / 16.0, cy = r.range(-40 * 16, 280 * 16) / 16.0;
    double v[3][2];
    for (int k = 0; k < 3; k++) {
        v[k][0] = cx + r.range(-maxsize * 16, maxsize * 16) / 16.0;
        v[k][1] = cy + r.range(-maxsize * 16, maxsize * 16) / 16.0;
    }
    uint32_t flags = TSR_ZFUNC(r.range(0, 3));
    if (r.chance(70)) flags |= TSR_F_ZWRITE;
    if (r.chance(70)) flags |= TSR_F_GOURAUD;
    if (r.chance(50)) flags |= TSR_F_DITHER;
    if (r.chance(10)) flags |= TSR_F_CULL_POS;
    if (r.chance(10)) flags |= TSR_F_CULL_NEG;
    tsr_set_reg(TSR_REG_FLAGS, flags);
    tri_px(v[0][0], v[0][1], v[1][0], v[1][1], v[2][0], v[2][1], r.next() & 0xFFFF,
           r.next() & 0xFFFF, r.next() & 0xFFFF, r.next() & 0xFFFF, r.next() & 0xFFFF,
           r.next() & 0xFFFF);
}

static void scene_random(int frames, int ntris, uint32_t seed) {
    Rng r(seed);
    for (int f = 0; f < frames; f++) {
        tsr_set_reg(TSR_REG_CLEAR, r.next() & 0xFFFF);
        for (int t = 0; t < ntris; t++) random_tri(r, t % 4 == 0 ? 160 : 40);
        tsr_end_frame();
    }
}

// Jittered mesh covering the whole render target: every pixel must be hit exactly once.
static void scene_mesh(int frames, bool ties, uint32_t seed, int GX = 6, int GY = 5) {
    Rng r(seed);
    const double sx = 360.0 / GX, sy = 280.0 / GY;
    for (int f = 0; f < frames; f++) {
        std::vector<std::vector<double>> vx(GY + 1, std::vector<double>(GX + 1)), vy = vx;
        for (int j = 0; j <= GY; j++)
            for (int i = 0; i <= GX; i++) {
                double x = -20 + i * sx, y = -20 + j * sy;
                if (ties) {  // snap to pixel centres -> edges pass exactly through samples
                    x = std::floor(x) + 0.5;
                    y = std::floor(y) + 0.5;
                } else if (i > 0 && i < GX && j > 0 && j < GY) {
                    x += r.range(-int(sx * 4), int(sx * 4)) / 16.0;  // up to 1/4 cell
                    y += r.range(-int(sy * 4), int(sy * 4)) / 16.0;
                    if (r.chance(40)) { x = std::floor(x) + 0.5; }  // some exact ties anyway
                }
                vx[j][i] = x;
                vy[j][i] = y;
            }
        tsr_set_reg(TSR_REG_CLEAR, 0);
        tsr_set_reg(TSR_REG_FLAGS, TSR_ZFUNC(TSR_Z_ALWAYS) | (f & 1 ? TSR_F_GOURAUD : 0));
        for (int j = 0; j < GY; j++)
            for (int i = 0; i < GX; i++) {
                // quad corners (row, col): top-left, top-right, bottom-right, bottom-left
                const int A[4][2] = {{j, i}, {j, i + 1}, {j + 1, i + 1}, {j + 1, i}};
                int t[2][3][2];
                const bool diag = ties ? ((i + j) & 1) : r.chance(50);
                const int idx[2][2][3] = {{{0, 1, 2}, {0, 2, 3}}, {{0, 1, 3}, {1, 2, 3}}};
                for (int k = 0; k < 2; k++)
                    for (int m = 0; m < 3; m++) {
                        t[k][m][0] = A[idx[diag][k][m]][0];
                        t[k][m][1] = A[idx[diag][k][m]][1];
                    }
                for (int k = 0; k < 2; k++) {
                    int o[3] = {0, 1, 2};
                    if (r.chance(50)) std::swap(o[1], o[2]);  // random winding
                    const uint32_t col = (r.next() & 0xFFFF) | 0x0821;
                    double X[3], Y[3];
                    for (int m = 0; m < 3; m++) {
                        X[m] = vx[t[k][o[m]][0]][t[k][o[m]][1]];
                        Y[m] = vy[t[k][o[m]][0]][t[k][o[m]][1]];
                    }
                    tri_px(X[0], Y[0], X[1], Y[1], X[2], Y[2], 0, 0, 0, col, col ^ 0xF81F, col ^ 0x07E0);
                }
            }
        tsr_end_frame();
    }
}


// Indexed 3D meshes through the GPU transform (DRAW): a torus (40 vertices,
// 80 triangles) plus the cube with a second matrix in the same frame, moving
// through the near plane and out of the guard band in later frames.
static void set_geometry(double ax, double ay, int tx, int ty, int tz) {
    const double sx = std::sin(ax), cx = std::cos(ax), sy = std::sin(ay), cy = std::cos(ay);
    const double m[9] = {cy, sx * sy, cx * sy, 0, cx, -sx, -sy, sx * cy, cx * cy};
    uint32_t g[16];
    for (int k = 0; k < 9; k++) g[k] = uint32_t(int32_t(std::lround(m[k] * 16384.0)));
    g[9] = uint32_t(tx); g[10] = uint32_t(ty); g[11] = uint32_t(tz);
    g[12] = 170 * 16; g[13] = 65535u * 256u; g[14] = TSR_XY(160 * 16, 120 * 16); g[15] = 256;
    tsr_set_regs(TSR_REG_M00, g, 16);
}

static void scene_mesh3d(int frames) {
    const int NU = 8, NV = 5;
    static uint32_t vb[2 * NU * NV], ib[2 * NU * NV];
    for (int u = 0; u < NU; u++)
        for (int v = 0; v < NV; v++) {
            const double a = 2 * M_PI * u / NU, b = 2 * M_PI * v / NV, rr = 300 + 120 * std::cos(b);
            const int i = u * NV + v;
            vb[2 * i] = TSR_VXY(int(std::lround(rr * std::cos(a))), int(std::lround(120 * std::sin(b))));
            vb[2 * i + 1] = TSR_VZC(int(std::lround(rr * std::sin(a))),
                                    TSR_RGB565(80 + 175 * u / NU, 255 - 200 * v / NV, 60 + 40 * v));
            const int u1 = (u + 1) % NU, v1 = (v + 1) % NV;
            const int a0 = u * NV + v, a1 = u1 * NV + v, a2 = u1 * NV + v1, a3 = u * NV + v1;
            ib[2 * i] = TSR_IDX(a0, a1, a2);
            ib[2 * i + 1] = TSR_IDX(a0, a2, a3);
        }
    static const int pose[4][5] = {  // tx ty tz (torus), cube tx tz
        {0, 0, 1400, -700, 1800}, {150, -60, 900, 500, 1200}, {0, 0, 330, 0, 2400}, {2600, 0, 420, 300, 900}};
    for (int f = 0; f < frames; f++) {
        const int* P = pose[f & 3];
        tsr_set_reg(TSR_REG_CLEAR, TSR_RGB565(10, 10, 30));
        tsr_set_reg(TSR_REG_FLAGS, TSR_F_CULL_POS | TSR_ZFUNC(TSR_Z_LESS) | TSR_F_ZWRITE | TSR_F_GOURAUD |
                                       (f & 1 ? TSR_F_DITHER : 0));
        set_geometry(0.7 + 0.31 * f, 0.4 + 0.53 * f, P[0], P[1], P[2]);
        tsr_draw(vb, NU * NV, ib, 2 * NU * NV);
        tsr_set_reg(TSR_REG_FLAGS, TSR_F_CULL_NEG | TSR_ZFUNC(TSR_Z_LESS) | TSR_F_ZWRITE | TSR_F_GOURAUD);
        set_geometry(0.2 * f, -0.45 * f, P[3], -100, P[4]);
        cube_scene_draw();
        tri_px(4, 4, 60, 8, 10, 40, 0, 0, 0, WHT, RED, BLU);  // a 2D triangle in the same frame
        tsr_end_frame();
    }
}

static void scene_cube(int frames) {
    for (int f = 0; f < frames; f++) cube_scene_frame(uint32_t(f * 8));
}

static bool write_hex32(const char* path, const std::vector<uint32_t>& w) {
    FILE* f = std::fopen(path, "w");
    if (!f) { std::perror(path); return false; }
    for (uint32_t v : w) std::fprintf(f, "%08x\n", v);
    std::fclose(f);
    return true;
}

static int scene_one(const char* name, int frames) {
    if (frames <= 0) frames = !std::strcmp(name, "cube") || !std::strcmp(name, "mesh3d") ? 4 : 2;
    if (!std::strcmp(name, "basic")) scene_basic(frames);
    else if (!std::strcmp(name, "random")) scene_random(frames, 60, 12345);
    else if (!std::strcmp(name, "overflow")) scene_random(frames, 110, 777);
    else if (!std::strcmp(name, "grid")) scene_mesh(frames, false, 99);
    else if (!std::strcmp(name, "ties")) scene_mesh(frames, true, 5);
    else if (!std::strcmp(name, "cube")) scene_cube(frames);
    else if (!std::strcmp(name, "cubeseq"))  // exactly what the demo firmware emits
        for (int f = 0; f < frames; f++) cube_scene_frame(uint32_t(f));
    else if (!std::strcmp(name, "mesh3d")) scene_mesh3d(frames);
    else { std::fprintf(stderr, "unknown scene %s\n", name); return 2; }
    return 0;
}

static int cmd_scene(const char* names, int frames, const char* out) {
    std::vector<uint32_t> w;
    g_out = &w;
    g_data.clear();
    std::string list(names);
    for (size_t p = 0; p <= list.size();) {
        const size_t q = std::min(list.find(',', p), list.size());
        if (int rc = scene_one(list.substr(p, q - p).c_str(), frames)) return rc;
        p = q + 1;
    }
    if (w.size() > DATA_BASE) { std::fprintf(stderr, "command stream too long\n"); return 1; }
    if (!write_hex32(out, w)) return 1;
    if (!g_data.empty()) {
        FILE* f = std::fopen(out, "a");
        std::fprintf(f, "@%x\n", DATA_BASE);
        for (uint32_t v : g_data) std::fprintf(f, "%08x\n", v);
        std::fclose(f);
    }
    return 0;
}

static int cmd_render(const char* in, const char* prefix) {
    Config cfg;
    CommandProcessor cp(cfg);
    std::vector<uint32_t> image;
    const std::vector<uint32_t> cmds = read_scene(in, &image);
    cp.mem = &image;
    cp.run(cmds);
    for (size_t k = 0; k < cp.frames.size(); k++) {
        const Frame& fr = cp.frames[k];
        char path[1024];
        std::snprintf(path, sizeof path, "%s_%zu.ppm", prefix, k);
        const std::vector<uint16_t> img = render_frame(cfg, fr);
        write_ppm(path, cfg.rt_w, cfg.rt_h, img);
        std::snprintf(path, sizeof path, "%s_%zu.565.hex", prefix, k);
        FILE* fh = std::fopen(path, "w");
        for (uint16_t c : img) std::fprintf(fh, "%04x\n", c);
        std::fclose(fh);
        std::snprintf(path, sizeof path, "%s_%zu.rec.hex", prefix, k);
        FILE* f = std::fopen(path, "w");
        std::fprintf(f, "%09x\n%09x\n", unsigned(fr.tris.size()), unsigned(fr.clear));
        for (const Record& r : fr.tris)
            for (uint64_t v : pack(r)) std::fprintf(f, "%09llx\n", (unsigned long long)v);
        std::fclose(f);
    }
    std::printf("frames=%zu overflow=%d fence=0x%x tris=", cp.frames.size(), int(cp.overflow), cp.fence);
    for (const Frame& fr : cp.frames) std::printf("%zu ", fr.tris.size());
    std::printf("\n");
    return 0;
}

static void random_setup_input(Rng& r, Vertex v[3], uint32_t& flags, uint32_t& scx, uint32_t& scy) {
    const int mode = r.range(0, 9);
    const int span = mode < 5 ? 400 : (mode < 8 ? 60 : 2040);  // pixels
    const int cx = r.range(-100, 420), cy = r.range(-100, 340);
    for (int k = 0; k < 3; k++) {
        int x = (cx + r.range(-span, span)) * 16 + r.range(0, 15);
        int y = (cy + r.range(-span, span)) * 16 + r.range(0, 15);
        if (mode == 9) { x = r.range(-32768, 32767); y = r.range(-32768, 32767); }
        v[k].x = std::clamp(x, -32768, 32767);
        v[k].y = std::clamp(y, -32768, 32767);
        v[k].z = r.next() & 0xFFFF;
        v[k].rgb = r.next() & 0xFFFF;
    }
    if (r.chance(5)) v[2] = v[1];                                    // degenerate
    if (r.chance(5)) { v[2].x = 2 * v[1].x - v[0].x; v[2].y = 2 * v[1].y - v[0].y; }  // collinear-ish
    for (int k = 0; k < 3; k++) {  // vertices travel as s11.4 in 16 bits
        v[k].x = std::clamp(v[k].x, -32768, 32767);
        v[k].y = std::clamp(v[k].y, -32768, 32767);
    }
    flags = r.next() & 0xFF;
    scx = TSR_SCISSOR(0, 319);
    scy = TSR_SCISSOR(0, 239);
    if (r.chance(20)) {
        const int a = r.range(0, 319), b = r.range(0, 319), c = r.range(0, 239), d = r.range(0, 239);
        scx = TSR_SCISSOR(std::min(a, b), std::max(a, b));
        scy = TSR_SCISSOR(std::min(c, d), std::max(c, d));
    }
    if (r.chance(5)) scx = TSR_SCISSOR(0, 4095);  // larger than the render target
}

static int cmd_setupvec(uint32_t seed, int count, const char* in, const char* exp) {
    Config cfg;
    Rng r(seed);
    FILE* fi = std::fopen(in, "w");
    FILE* fe = std::fopen(exp, "w");
    int accepted = 0;
    for (int n = 0; n < count; n++) {
        Vertex v[3];
        uint32_t flags, scx, scy;
        random_setup_input(r, v, flags, scx, scy);
        for (int k = 0; k < 3; k++)
            std::fprintf(fi, "%08x\n%08x\n", TSR_XY(v[k].x, v[k].y), TSR_ZC(v[k].z, v[k].rgb));
        std::fprintf(fi, "%08x\n%08x\n%08x\n", flags, scx, scy);
        Record rec{};
        const bool ok = setup(cfg, v, flags, scx, scy, rec);
        accepted += ok;
        std::fprintf(fe, "%09x\n", unsigned(ok));
        const auto w = pack(rec);
        for (int k = 0; k < REC_WORDS; k++) std::fprintf(fe, "%09llx\n", ok ? (unsigned long long)w[k] : 0ull);
    }
    std::fclose(fi);
    std::fclose(fe);
    std::printf("setup vectors: %d, accepted %d\n", count, accepted);
    return 0;
}

// --------------------------------------------------------------------------- self tests
static int check_coverage(const char* scene, int frames, int gx, int gy) {
    std::vector<uint32_t> w;
    g_out = &w;
    scene_mesh(frames, !std::strcmp(scene, "ties"), 99, gx, gy);
    Config cfg;
    cfg.max_tris = 2 * gx * gy;
    CommandProcessor cp(cfg);
    cp.run(w);
    int bad = 0;
    for (const Frame& fr : cp.frames) {
        std::vector<uint16_t> col(size_t(cfg.rt_w) * cfg.strip_h), zb(col.size());
        std::vector<uint8_t> cov(col.size());
        for (int s = 0; s < cfg.rt_h / cfg.strip_h; s++) {
            std::fill(cov.begin(), cov.end(), 0);
            render_strip(cfg, fr, s, col.data(), zb.data(), cov.data());
            for (size_t i = 0; i < cov.size(); i++)
                if (cov[i] != 1) {
                    if (bad < 5)
                        std::printf("  %s: pixel (%zu,%zu) covered %d times\n", scene, i % cfg.rt_w,
                                    s * cfg.strip_h + i / cfg.rt_w, cov[i]);
                    bad++;
                }
        }
    }
    std::printf("fill rule [%s, %dx%d cells]: %s (%d bad pixels)\n", scene, gx, gy,
                bad ? "FAIL" : "ok", bad);
    return bad != 0;
}

// Compare incrementally interpolated attributes against exact barycentric values.
static int check_precision(int count) {
    Config cfg;
    Rng r(4242);
    double worst = 0;
    long samples = 0;
    for (int n = 0; n < count; n++) {
        Vertex v[3];
        uint32_t flags, scx, scy;
        random_setup_input(r, v, flags, scx, scy);
        flags = (flags | TSR_F_GOURAUD) & ~(TSR_F_CULL_POS | TSR_F_CULL_NEG);
        Record rec{};
        if (!setup(cfg, v, flags, scx, scy, rec)) continue;
        const double x0 = v[0].x, y0 = v[0].y, dx1 = v[1].x - x0, dy1 = v[1].y - y0,
                     dx2 = v[2].x - x0, dy2 = v[2].y - y0, area = dx1 * dy2 - dx2 * dy1;
        uint32_t p[3][4];
        for (int i = 0; i < 3; i++) { p[i][0] = v[i].z; expand565(v[i].rgb, p[i][1], p[i][2], p[i][3]); }
        int64_t erow[3] = {rec.e00[0], rec.e00[1], rec.e00[2]};
        uint64_t prow[4] = {rec.p00[0], rec.p00[1], rec.p00[2], rec.p00[3]};
        for (int y = rec.ymin; y <= rec.ymax; y++) {
            int64_t E[3] = {erow[0], erow[1], erow[2]};
            uint64_t P[4] = {prow[0], prow[1], prow[2], prow[3]};
            for (int x = rec.xmin; x <= rec.xmax; x++) {
                if (E[0] >= 0 && E[1] >= 0 && E[2] >= 0) {
                    const double qx = 16.0 * x + 8 - x0, qy = 16.0 * y + 8 - y0;
                    const double a = (qx * dy2 - qy * dx2) / area, b = (qy * dx1 - qx * dy1) / area;
                    for (int k = 0; k < 4; k++) {
                        const double exact = p[0][k] + a * (double(p[1][k]) - p[0][k]) + b * (double(p[2][k]) - p[0][k]);
                        const double got = double(sext(P[k], ATTR_W)) / 65536.0;
                        worst = std::max(worst, std::fabs(got - exact));
                    }
                    samples++;
                }
                for (int e = 0; e < 3; e++) E[e] -= 16 * int64_t(rec.by[e]);
                for (int k = 0; k < 4; k++) P[k] = (P[k] + rec.gx[k]) & ATTR_MASK;
            }
            for (int e = 0; e < 3; e++) erow[e] += 16 * int64_t(rec.bx[e]);
            for (int k = 0; k < 4; k++) prow[k] = (prow[k] + rec.gy[k]) & ATTR_MASK;
        }
    }
    const bool ok = worst < 0.1;
    std::printf("attribute precision: worst |err| = %.6f over %ld covered samples: %s\n", worst,
                samples, ok ? "ok" : "FAIL");
    return !ok;
}

int main(int argc, char** argv) {
    if (argc >= 5 && !std::strcmp(argv[1], "scene")) return cmd_scene(argv[2], std::atoi(argv[3]), argv[4]);
    if (argc >= 4 && !std::strcmp(argv[1], "render")) return cmd_render(argv[2], argv[3]);
    if (argc >= 6 && !std::strcmp(argv[1], "setupvec"))
        return cmd_setupvec(uint32_t(std::strtoul(argv[2], nullptr, 0)), std::atoi(argv[3]), argv[4], argv[5]);
    if (argc >= 2 && !std::strcmp(argv[1], "selftest")) {
        int fails = check_coverage("grid", 4, 6, 5) + check_coverage("grid", 4, 24, 20) +
                    check_coverage("ties", 2, 6, 5) + check_coverage("ties", 2, 30, 22) +
                    check_precision(3000);
        std::printf("selftest: %s\n", fails ? "FAIL" : "PASS");
        return fails != 0;
    }
    std::fprintf(stderr,
                 "usage: tsr_ref scene <name> <frames> <out.hex> | render <cmds.hex> <prefix> |\n"
                 "       setupvec <seed> <count> <in.hex> <exp.hex> | selftest\n");
    return 2;
}
