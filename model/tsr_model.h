// Tessera GPU — bit-exact golden model.
// This file *is* the executable form of docs/architecture.md sections 3-6.
// Any change here must be mirrored in the RTL (and vice versa).
#pragma once
#include <algorithm>
#include <array>
#include <cstdint>
#include <cstdio>
#include <string>
#include <vector>

namespace tsr {

struct Config {
    int rt_w = 320, rt_h = 240, strip_h = 8, max_tris = 64;
};

constexpr int ATTR_W = 34;
constexpr uint64_t ATTR_MASK = (uint64_t(1) << ATTR_W) - 1;
constexpr uint64_t MASK36 = (uint64_t(1) << 36) - 1;
constexpr int REC_WORDS = 20;

enum : uint32_t {
    F_CULL_POS = 1u << 0,
    F_CULL_NEG = 1u << 1,
    F_ZFUNC_SHIFT = 2,
    F_ZWRITE = 1u << 4,
    F_GOURAUD = 1u << 5,
    F_DITHER = 1u << 6,
};
enum { Z_ALWAYS = 0, Z_LESS = 1, Z_LEQUAL = 2, Z_GREATER = 3 };
enum : uint32_t { OP_NOP = 0, OP_SET_REG = 1, OP_TRI = 2, OP_END_FRAME = 3, OP_FENCE = 4, OP_DRAW = 5 };
enum { R_FLAGS = 0, R_CLEAR = 1, R_SCISSOR_X = 2, R_SCISSOR_Y = 3, R_COUNT = 4 };
static const uint32_t REG_MASK[R_COUNT] = {0xFF, 0xFFFF, 0x0FFF0FFF, 0x0FFF0FFF};

inline int64_t sext(uint64_t v, int bits) {
    const uint64_t m = uint64_t(1) << (bits - 1);
    v &= (uint64_t(1) << bits) - 1;
    return int64_t((v ^ m) - m);
}

struct Vertex {
    int32_t x, y;  // s11.4
    uint32_t z;    // u16
    uint32_t rgb;  // rgb565
};

inline Vertex unpack_vertex(uint32_t xy, uint32_t zc) {
    Vertex v;
    v.x = int16_t(xy & 0xFFFF);
    v.y = int16_t(xy >> 16);
    v.z = zc >> 16;
    v.rgb = zc & 0xFFFF;
    return v;
}

inline void expand565(uint32_t c, uint32_t& r, uint32_t& g, uint32_t& b) {
    const uint32_t r5 = (c >> 11) & 31, g6 = (c >> 5) & 63, b5 = c & 31;
    r = (r5 << 3) | (r5 >> 2);
    g = (g6 << 2) | (g6 >> 4);
    b = (b5 << 3) | (b5 >> 2);
}

struct Record {
    int xmin, xmax, ymin, ymax;
    uint32_t flags;
    int64_t e00[3];
    int32_t bx[3], by[3];
    uint64_t p00[4], gx[4], gy[4];  // mod 2^34
};

// ---------------------------------------------------------------- setup
inline bool setup(const Config& cfg, const Vertex in[3], uint32_t flags, uint32_t scx,
                  uint32_t scy, Record& rec) {
    Vertex v0 = in[0], v1 = in[1], v2 = in[2];
    int64_t dx1 = v1.x - v0.x, dy1 = v1.y - v0.y, dx2 = v2.x - v0.x, dy2 = v2.y - v0.y;
    int64_t area = dx1 * dy2 - dx2 * dy1;
    if (area == 0) return false;
    if ((flags & F_CULL_POS) && area > 0) return false;
    if ((flags & F_CULL_NEG) && area < 0) return false;
    if (area < 0) {
        std::swap(v1, v2);
        std::swap(dx1, dx2);
        std::swap(dy1, dy2);
        area = -area;
    }
    const int32_t minx = std::min({v0.x, v1.x, v2.x}), maxx = std::max({v0.x, v1.x, v2.x});
    const int32_t miny = std::min({v0.y, v1.y, v2.y}), maxy = std::max({v0.y, v1.y, v2.y});
    int xmin = (minx + 7) >> 4, xmax = (maxx - 8) >> 4;
    int ymin = (miny + 7) >> 4, ymax = (maxy - 8) >> 4;
    const int sxmin = scx & 0xFFF, sxmax = (scx >> 16) & 0xFFF;
    const int symin = scy & 0xFFF, symax = (scy >> 16) & 0xFFF;
    xmin = std::max(xmin, sxmin);
    ymin = std::max(ymin, symin);
    xmax = std::min({xmax, sxmax, cfg.rt_w - 1});
    ymax = std::min({ymax, symax, cfg.rt_h - 1});
    if (xmin > xmax || ymin > ymax) return false;

    rec.xmin = xmin; rec.xmax = xmax; rec.ymin = ymin; rec.ymax = ymax;
    rec.flags = flags & 0xFF;
    const int64_t cx = 16 * int64_t(xmin) + 8, cy = 16 * int64_t(ymin) + 8;
    const Vertex* va[3] = {&v0, &v1, &v2};
    const Vertex* vb[3] = {&v1, &v2, &v0};
    for (int e = 0; e < 3; e++) {
        const int64_t bx = vb[e]->x - va[e]->x, by = vb[e]->y - va[e]->y;
        const bool top_left = (by < 0) || (by == 0 && bx > 0);
        rec.bx[e] = int32_t(bx);
        rec.by[e] = int32_t(by);
        rec.e00[e] = (cy - va[e]->y) * bx - (cx - va[e]->x) * by - (top_left ? 0 : 1);
    }
    uint32_t p[3][4];
    const Vertex* vv[3] = {&v0, &v1, &v2};
    for (int i = 0; i < 3; i++) {
        p[i][0] = vv[i]->z;
        expand565(vv[i]->rgb, p[i][1], p[i][2], p[i][3]);
    }
    const bool gouraud = flags & F_GOURAUD;
    const int64_t ox = cx - v0.x, oy = cy - v0.y;
    for (int a = 0; a < 4; a++) {
        const int64_t p0 = p[0][a];
        if (a > 0 && !gouraud) {
            rec.p00[a] = (uint64_t(p0) << 16) & ATTR_MASK;
            rec.gx[a] = rec.gy[a] = 0;
            continue;
        }
        const int64_t dp1 = int64_t(p[1][a]) - p0, dp2 = int64_t(p[2][a]) - p0;
        const int64_t nx = dp1 * dy2 - dp2 * dy1, ny = dp2 * dx1 - dp1 * dx2;
        const int64_t qx = (nx * (int64_t(1) << 20)) / area;  // truncates toward zero
        const int64_t qy = (ny * (int64_t(1) << 20)) / area;
        const uint64_t t = uint64_t(qx) * uint64_t(ox) + uint64_t(qy) * uint64_t(oy);  // mod 2^64
        rec.p00[a] = ((uint64_t(p0) << 16) + (t >> 4)) & ATTR_MASK;
        rec.gx[a] = uint64_t(qx) & ATTR_MASK;
        rec.gy[a] = uint64_t(qy) & ATTR_MASK;
    }
    return true;
}

// RTL triangle-store layout: 20 words of 36 bits (architecture.md section 10).
inline std::array<uint64_t, REC_WORDS> pack(const Record& r) {
    std::array<uint64_t, REC_WORDS> w{};
    w[0] = (uint64_t(r.flags & 0xFF) << 28) | (uint64_t(r.ymax & 0xFFF) << 12) | uint64_t(r.ymin & 0xFFF);
    w[1] = (uint64_t(r.xmax & 0xFFF) << 12) | uint64_t(r.xmin & 0xFFF);
    for (int e = 0; e < 3; e++) {
        w[2 + e] = uint64_t(r.e00[e]) & MASK36;
        w[5 + e] = ((uint64_t(uint32_t(r.by[e])) & 0x1FFFF) << 17) | (uint64_t(uint32_t(r.bx[e])) & 0x1FFFF);
    }
    for (int a = 0; a < 4; a++) {
        w[8 + 3 * a] = r.p00[a];
        w[9 + 3 * a] = r.gx[a];
        w[10 + 3 * a] = r.gy[a];
    }
    return w;
}

// ---------------------------------------------------------------- raster
static const int BAYER4[4][4] = {{0, 8, 2, 10}, {12, 4, 14, 6}, {3, 11, 1, 9}, {15, 7, 13, 5}};

inline uint32_t attr_int(uint64_t p, int64_t maxv) {
    const int64_t v = sext(p, ATTR_W) >> 16;
    return uint32_t(v < 0 ? 0 : (v > maxv ? maxv : v));
}

inline uint16_t pack565(uint32_t r8, uint32_t g8, uint32_t b8, int x, int y, bool dither) {
    uint32_t r, g, b;
    if (dither) {
        const int d = BAYER4[y & 3][x & 3];
        r = std::min<uint32_t>(255, r8 + (d >> 1)) >> 3;
        g = std::min<uint32_t>(255, g8 + (d >> 2)) >> 2;
        b = std::min<uint32_t>(255, b8 + (d >> 1)) >> 3;
    } else {
        r = r8 >> 3; g = g8 >> 2; b = b8 >> 3;
    }
    return uint16_t((r << 11) | (g << 5) | b);
}

struct Frame {
    std::vector<Record> tris;
    uint32_t clear = 0;
};

// Optional per-pixel coverage counter (used by the fill-rule self test).
inline void render_strip(const Config& cfg, const Frame& f, int strip, uint16_t* col,
                         uint16_t* zb, uint8_t* cover = nullptr) {
    const int y0 = strip * cfg.strip_h, y1 = y0 + cfg.strip_h - 1;
    const int n = cfg.rt_w * cfg.strip_h;
    for (int i = 0; i < n; i++) { col[i] = uint16_t(f.clear); zb[i] = 0xFFFF; }
    for (const Record& r : f.tris) {
        if (r.ymax < y0 || r.ymin > y1) continue;
        const int r0 = std::max(r.ymin, y0), r1 = std::min(r.ymax, y1);
        const int64_t dy = r0 - r.ymin;
        int64_t erow[3];
        uint64_t prow[4];
        for (int e = 0; e < 3; e++) erow[e] = r.e00[e] + dy * 16 * r.bx[e];
        for (int a = 0; a < 4; a++) prow[a] = (r.p00[a] + uint64_t(dy) * r.gy[a]) & ATTR_MASK;
        const int zf = (r.flags >> F_ZFUNC_SHIFT) & 3;
        for (int y = r0; y <= r1; y++) {
            int64_t E[3] = {erow[0], erow[1], erow[2]};
            uint64_t P[4] = {prow[0], prow[1], prow[2], prow[3]};
            for (int x = r.xmin; x <= r.xmax; x++) {
                if (E[0] >= 0 && E[1] >= 0 && E[2] >= 0) {
                    const int i = (y - y0) * cfg.rt_w + x;
                    if (cover) cover[i]++;
                    const uint32_t z = attr_int(P[0], 65535);
                    const uint32_t zo = zb[i];
                    const bool pass = zf == Z_ALWAYS ? true : zf == Z_LESS ? z < zo
                                    : zf == Z_LEQUAL ? z <= zo : z > zo;
                    if (pass) {
                        col[i] = pack565(attr_int(P[1], 255), attr_int(P[2], 255),
                                         attr_int(P[3], 255), x, y, r.flags & F_DITHER);
                        if (r.flags & F_ZWRITE) zb[i] = uint16_t(z);
                    }
                }
                for (int e = 0; e < 3; e++) E[e] += -16 * int64_t(r.by[e]);
                for (int a = 0; a < 4; a++) P[a] = (P[a] + r.gx[a]) & ATTR_MASK;
            }
            for (int e = 0; e < 3; e++) erow[e] += 16 * int64_t(r.bx[e]);
            for (int a = 0; a < 4; a++) prow[a] = (prow[a] + r.gy[a]) & ATTR_MASK;
        }
    }
}

inline std::vector<uint16_t> render_frame(const Config& cfg, const Frame& f) {
    std::vector<uint16_t> img(size_t(cfg.rt_w) * cfg.rt_h);
    std::vector<uint16_t> col(size_t(cfg.rt_w) * cfg.strip_h), zb(col.size());
    for (int s = 0; s < cfg.rt_h / cfg.strip_h; s++) {
        render_strip(cfg, f, s, col.data(), zb.data());
        std::copy(col.begin(), col.end(), img.begin() + size_t(s) * col.size());
    }
    return img;
}


// ---------------------------------------------------------------- geometry (SPU v2)
// Mirrors the xform / prim microcode of rtl/gpu/spu_setup.spu operation by
// operation (36-bit registers, 40-bit accumulator, 38-bit quotient).
constexpr int G_FIRST = 16, G_COUNT = 16, VCACHE_VERTS = 64;
enum { G_M00 = 0, G_TX = 9, G_FOCAL = 12, G_ZK = 13, G_VPC = 14, G_NEAR = 15 };
constexpr uint64_t SENTINEL = 0x80008000ull;
constexpr uint64_t MASK38 = (uint64_t(1) << 38) - 1, MASK40 = (uint64_t(1) << 40) - 1;

struct Geometry {
    uint64_t g[G_COUNT] = {};              // SET_REG 16..31, sign-extended to 36 bits
    uint64_t vc[2 * VCACHE_VERTS] = {};    // vertex cache: {xy, zc} per vertex
};

inline uint64_t m36(int64_t v) { return uint64_t(v) & MASK36; }
inline int64_t s36(uint64_t v) { return sext(v, 36); }

struct Quot { uint64_t q; bool ovf; };
inline Quot spu_div(uint64_t a, uint64_t b) {  // DIV: q = (a << 20) / b, sign-magnitude
    const uint64_t M34 = (uint64_t(1) << 34) - 1;
    const bool neg = (a >> 35) & 1;
    const uint64_t mag = neg ? (0 - (a & M34)) & M34 : (a & M34);
    const uint64_t den = b & M34;
    const uint64_t quo = den ? (mag << 20) / den : (uint64_t(1) << 54) - 1;
    return {(neg ? 0 - quo : quo) & MASK38, (quo >> 34) != 0};
}
inline uint64_t movq20(uint64_t q) { return m36(sext(q, 38) >> 20); }

inline void transform(Geometry& G, uint32_t w0, uint32_t w1, int v) {
    const int64_t vx = int16_t(w0 & 0xFFFF), vy = int16_t(w0 >> 16), vz = int16_t(w1 >> 16);
    uint64_t e[3];
    for (int r = 0; r < 3; r++) {
        const int64_t acc = vx * sext(G.g[3 * r], 18) + vy * sext(G.g[3 * r + 1], 18) +
                            vz * sext(G.g[3 * r + 2], 18);
        e[r] = m36(s36(m36(sext(uint64_t(acc) & MASK40, 40) >> 14)) + s36(G.g[G_TX + r]));
    }
    uint64_t& xy = G.vc[2 * v];
    uint64_t& zc = G.vc[2 * v + 1];
    if (s36(m36(s36(e[2]) - s36(G.g[G_NEAR]))) < 0) { xy = SENTINEL; return; }
    const int64_t focal = sext(G.g[G_FOCAL], 18), vpc = int64_t(G.g[G_VPC]);
    Quot d = spu_div(m36(sext(e[0], 18) * focal), e[2]);
    if (d.ovf) { xy = SENTINEL; return; }
    const uint64_t px = m36(int16_t(vpc & 0xFFFF) + s36(movq20(d.q)));
    d = spu_div(m36(sext(e[1], 18) * focal), e[2]);
    if (d.ovf) { xy = SENTINEL; return; }
    const uint64_t py = m36(int16_t((vpc >> 16) & 0xFFFF) - s36(movq20(d.q)));
    d = spu_div(G.g[G_ZK], e[2]);
    uint64_t depth = m36(65535 - s36(movq20(d.q)));
    if (s36(depth) < 0) depth = 0;
    xy = ((py & 0xFFFF) << 16) | (px & 0xFFFF);
    zc = ((depth & 0xFFFF) << 16) | (w1 & 0xFFFF);
}

// Indexed triangle {i2, i1, i0}: false if it uses a culled vertex.
inline bool assemble(const Geometry& G, uint32_t w, Vertex out[3]) {
    for (int k = 0; k < 3; k++) {
        const int i = (w >> (8 * k)) & 63;
        if (G.vc[2 * i] == SENTINEL) return false;
        out[k] = unpack_vertex(uint32_t(G.vc[2 * i]), uint32_t(G.vc[2 * i + 1]));
    }
    return true;
}

// ---------------------------------------------------------------- command processor
struct CommandProcessor {
    Config cfg;
    uint32_t regs[R_COUNT];
    Geometry geo;
    const std::vector<uint32_t>* mem = nullptr;  // word memory for DRAW (vertex / index buffers)
    std::vector<Frame> frames;
    Frame cur;
    bool overflow = false;
    uint32_t fence = 0;
    explicit CommandProcessor(const Config& c) : cfg(c) {
        regs[R_FLAGS] = 0;
        regs[R_CLEAR] = 0;
        regs[R_SCISSOR_X] = uint32_t(cfg.rt_w - 1) << 16;
        regs[R_SCISSOR_Y] = uint32_t(cfg.rt_h - 1) << 16;
    }
    uint32_t rd(uint32_t a) const { return mem && a < mem->size() ? (*mem)[a] : 0; }
    void accept(const Vertex v[3]) {
        Record rec;
        if (setup(cfg, v, regs[R_FLAGS], regs[R_SCISSOR_X], regs[R_SCISSOR_Y], rec)) {
            if (int(cur.tris.size()) < cfg.max_tris) cur.tris.push_back(rec);
            else overflow = true;
        }
    }
    void run(const std::vector<uint32_t>& w) {
        size_t i = 0;
        auto next = [&]() -> uint32_t { return i < w.size() ? w[i++] : 0; };
        while (i < w.size()) {
            const uint32_t h = next(), op = h >> 24;
            if (op == OP_SET_REG) {
                const int r = h & 0xFF, n = (h >> 8) & 0xFF;
                for (int k = 0; k < n; k++) {
                    const uint32_t v = next();
                    if (r + k < R_COUNT) regs[r + k] = v & REG_MASK[r + k];
                    else if (r + k >= G_FIRST && r + k < G_FIRST + G_COUNT)
                        geo.g[r + k - G_FIRST] = m36(int32_t(v));
                }
            } else if (op == OP_TRI) {
                Vertex v[3];
                for (int k = 0; k < 3; k++) {
                    const uint32_t xy = next(), zc = next();
                    v[k] = unpack_vertex(xy, zc);
                }
                accept(v);
            } else if (op == OP_DRAW) {
                const uint32_t a = next(), b = next();
                const uint32_t nv = std::min<uint32_t>((a >> 16) & 127, VCACHE_VERTS), vb = a & 0xFFFF;
                const uint32_t nt = (b >> 16) & 255, ib = b & 0xFFFF;
                for (uint32_t v = 0; v < nv; v++)
                    transform(geo, rd((vb + 2 * v) & 0xFFFF), rd((vb + 2 * v + 1) & 0xFFFF), int(v));
                for (uint32_t t = 0; t < nt; t++) {
                    Vertex v[3];
                    if (assemble(geo, rd((ib + t) & 0xFFFF), v)) accept(v);
                }
            } else if (op == OP_END_FRAME) {
                cur.clear = regs[R_CLEAR];
                frames.push_back(cur);
                cur = Frame();
            } else if (op == OP_FENCE) {
                fence = h & 0xFFFFFF;
            }  // anything else: NOP
        }
    }
};

// ---------------------------------------------------------------- files
// Scene files: command words from address 0, then optional "@addr" data sections
// (the $readmemh convention). Returns the command words; the whole image goes to *image.
inline std::vector<uint32_t> read_scene(const std::string& path, std::vector<uint32_t>* image) {
    std::vector<uint32_t> cmds;
    FILE* f = std::fopen(path.c_str(), "r");
    if (!f) { std::perror(path.c_str()); return cmds; }
    char line[256];
    uint32_t addr = 0;
    bool in_cmds = true;
    while (std::fgets(line, sizeof line, f)) {
        char* s = line;
        while (*s == ' ' || *s == '\t') s++;
        if (*s == '/' || *s == '#' || *s == '\n' || *s == '\r' || *s == 0) continue;
        if (*s == '@') { addr = uint32_t(std::strtoul(s + 1, nullptr, 16)); in_cmds = false; continue; }
        const uint32_t v = uint32_t(std::strtoul(s, nullptr, 16));
        if (in_cmds) cmds.push_back(v);
        if (image) {
            if (image->size() <= addr) image->resize(addr + 1, 0);
            (*image)[addr] = v;
        }
        addr++;
    }
    std::fclose(f);
    return cmds;
}

inline std::vector<uint32_t> read_hex_words(const std::string& path) {
    std::vector<uint32_t> w;
    FILE* f = std::fopen(path.c_str(), "r");
    if (!f) { std::perror(path.c_str()); return w; }
    char line[256];
    while (std::fgets(line, sizeof line, f)) {
        char* s = line;
        while (*s == ' ' || *s == '\t') s++;
        if (*s == '/' || *s == '#' || *s == '\n' || *s == '\r' || *s == 0) continue;
        w.push_back(uint32_t(std::strtoul(s, nullptr, 16)));
    }
    std::fclose(f);
    return w;
}

inline bool write_ppm(const std::string& path, int w, int h, const std::vector<uint16_t>& img) {
    FILE* f = std::fopen(path.c_str(), "wb");
    if (!f) return false;
    std::fprintf(f, "P6\n%d %d\n255\n", w, h);
    for (uint16_t c : img) {
        uint32_t r, g, b;
        expand565(c, r, g, b);
        std::fputc(int(r), f); std::fputc(int(g), f); std::fputc(int(b), f);
    }
    std::fclose(f);
    return true;
}

}  // namespace tsr
