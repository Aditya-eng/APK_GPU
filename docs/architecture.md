# Tessera GPU — Architecture Specification (v2)

Tessera is a fixed-function, tile/strip-based 3D rasterizer designed to scale
from a micro FPGA (Sipeed Tang Nano 9K, Gowin GW1NR-9) up to mid-range parts
(Artix-7 / Kintex-7 / Zynq UltraScale+ class). The name refers to the small
tiles of a mosaic: the screen is rendered one on-chip strip at a time.

This document is the **contract** between the RTL (`rtl/`) and the bit-exact
golden model (`model/`). Every arithmetic rule below is implemented identically
in both, and the regression suite (`sim/run.py`) checks them against each other.

---

## 1. Block diagram

```
          host (Tessera RV32I soft CPU on 9K, PCIe/ARM host on mid-range)
                   │ writes command packets into a ring in memory
                   ▼
┌──────────────────────────────────────────────────────────────────┐
│ CP  command processor: fetch ring words, decode packets,          │
│     frame fences; render state lives in the SPU registers         │
└──────┬───────────────────────────────────────────────────────────┘
       │ triangle (3 screen-space vertices + state)
       ▼
┌──────────────┐   records    ┌───────────────────────────────┐
│ SPU (micro-  │ ───────────► │ TRIANGLE STORE (double buffer)│
│ coded setup):│  (back buf)  │ front = being displayed       │
│ edges, bbox, │              │ back  = being built           │
│ plane eqns   │              └───────────────┬───────────────┘
└──────────────┘                              │ front records
   1 ALU, 1 MAC, 1 divider                    ▼
                              ┌───────────────────────────────┐
                              │ STRIP RASTERIZER              │
                              │ clear → for each triangle:    │
                              │ bbox∩strip walk, edge test,   │
                              │ Z test, Gouraud, dither       │
                              └──────┬──────────────┬─────────┘
                                     │ Z           │ RGB565
                                     ▼              ▼
                               ┌──────────┐  ┌──────────────────────┐
                               │ Z strip  │  │ COLOR STRIP BUFFERS  │
                               │ (1 strip)│  │ (2 strips, ping-pong)│
                               └──────────┘  └──────────┬───────────┘
                                         core clock ┄┄┄┄┼┄┄┄┄ pixel clock
                                                        ▼
                                          ┌──────────────────────────┐
                                          │ SCANOUT  (2x scale)      │
                                          │ → TMDS encode → DVI/HDMI │
                                          └──────────────────────────┘
```

### Beam racing ("no framebuffer") mode — the 9K configuration

A GW1NR-9 has 58.5 KB of block RAM, far too little for a framebuffer plus a
Z-buffer. Tessera therefore keeps **no framebuffer at all**:

* The triangle list of a frame is stored (as setup records) in the triangle
  store. The *front* half is re-rendered **every refresh**, strip by strip,
  just ahead of the beam. The *back* half is filled by the CP for the next frame.
* A strip is `STRIP_H` render-target rows (8 on the 9K). While the scanout
  displays strip *n* from colour buffer `n & 1`, the rasterizer renders strip
  *n+1* into the other buffer. A buffer is reused only after the scanout reports
  it has finished displaying it.
* Swap of front/back happens at the start of vertical blanking, and only if the
  CP has seen `END_FRAME` for the back frame. A frame that is not replaced is
  simply re-rendered, so the picture is persistent without memory.
* If the rasterizer misses a strip deadline (too much work in one strip) the
  strip is shown partially rendered and `UNDERRUN_COUNT` increments. At the
  next vertical blank the rasterizer resynchronises to strip 0.

On mid-range parts the same rasterizer writes finished strips/tiles to a DRAM
framebuffer instead ("resolve mode", roadmap phase 6), lifting the per-strip
deadline.

---

## 2. Configuration parameters

| Parameter | 9K value | Meaning |
|---|---|---|
| `RT_W`, `RT_H` | 320, 240 | render-target size in pixels (≤ 2048) |
| `STRIP_H` | 8 | rows per strip; `RT_H % STRIP_H == 0` |
| `SCALE` | 2 | scanout pixel replication (640×480 display) |
| `MAX_TRIS` | 64 | triangle records per frame buffer |
| Video | 640×480@60, 800×525 total, 25.2 MHz | DVI timing |

---

## 3. Number formats

| Quantity | Format | Notes |
|---|---|---|
| vertex x, y | s11.4 in a signed 16-bit field | pixel *(px,py)* is sampled at its centre *(16px+8, 16py+8)* |
| vertex z | u16 | 0 = near, 0xFFFF = far; must be affine in screen space (e.g. `a − b/z_view`) |
| vertex colour | RGB565 | expanded to 8 bits by bit replication: `r8 = {r5, r5[4:2]}`, `g8 = {g6, g6[5:4]}` |
| edge value E | 36-bit signed | units of (1/16 px)²; `|E| < 2^34` is guaranteed by the coordinate range |
| edge steps | `dEx = −16·By`, `dEy = 16·Bx` | per pixel; `Bx, By` are 17-bit signed |
| attribute P (z,r,g,b) | 34-bit two's complement, 16 fraction bits | **all attribute arithmetic is modulo 2^34** |
| colour buffer | RGB565 | |
| Z buffer | u16 | cleared to 0xFFFF every strip |

### Why modulo-2^k attributes are safe

The attribute value at a *covered* pixel centre is a convex combination of the
vertex values plus a tiny gradient-truncation error, so it always lies in
`[−2^16, 2^32+2^16)` — representable in 34 bits. Because the rasterizer only
ever *adds* constants (`P += gx`, `Prow += gy`) and multiplies by integers,
computing everything modulo 2^34 yields exactly the true value at covered
pixels, no matter how large intermediate values become at uncovered bbox
corners of sliver triangles. This keeps the datapath narrow without any
gradient clamping. The same argument lets the rasterizer keep the three colour
accumulators modulo 2^26 (a covered colour lies in `(−2^17, 2^24)`; the model's
self-test measures the worst interpolation error at 0.05 of one 8-bit step), so
the image is bit-identical to the model's modulo-2^34 arithmetic. Edge values
are **not** treated this way — their sign is needed at every visited pixel — so
they carry full 36-bit range.

---

## 4. Triangle setup (exact integer algorithm)

Input: vertices `v0, v1, v2` (x, y, z, rgb565), state `flags`, scissor.
All arithmetic is exact integer; `>>` is arithmetic (floor) shift; `/` is
division truncating toward zero.

```
dx1 = x1-x0;  dy1 = y1-y0;  dx2 = x2-x0;  dy2 = y2-y0
area = dx1*dy2 - dx2*dy1                         # twice the signed area, (1/16 px)^2
if area == 0                     -> reject
if CULL_POS and area > 0         -> reject       # area>0 == clockwise on a y-down screen
if CULL_NEG and area < 0         -> reject
if area < 0: swap(v1, v2); swap(dx1,dx2); swap(dy1,dy2); area = -area
                                                 # canonical: clockwise, inside == E >= 0
edges  e0 = v0->v1,  e1 = v1->v2,  e2 = v2->v0   # edge a->b
  Bx = xb-xa;  By = yb-ya
  top_left = (By < 0) or (By == 0 and Bx > 0)
  bias = top_left ? 0 : 1                        # top-left fill rule
bbox (pixels):  xmin = (min(x)+7) >> 4;  xmax = (max(x)-8) >> 4   (same for y)
  clamp to scissor and to the render target; if xmin > xmax or ymin > ymax -> reject
cx = 16*xmin + 8;  cy = 16*ymin + 8               # centre of bbox origin pixel
E00[e] = (cy-ya)*Bx - (cx-xa)*By - bias           # edge value at origin pixel
for each attribute p in (z, r8, g8, b8):
  if p is a colour and not GOURAUD:
      P00 = p0 << 16;  gx = gy = 0                # flat: provoking vertex = v0
  else:
      dp1 = p1-p0;  dp2 = p2-p0
      nx = dp1*dy2 - dp2*dy1;   ny = dp2*dx1 - dp1*dx2
      gx = (nx << 20) / area;   gy = (ny << 20) / area    # per-pixel gradient, 16 frac bits
      t  = gx*(cx-x0) + gy*(cy-y0)                         # evaluated mod 2^38
      P00 = (p0 << 16) + (t >> 4)                          # mod 2^34
  store P00, gx, gy modulo 2^34
```

`v0` is never swapped, so it is the provoking vertex for flat shading.

### Setup / Geometry Processing Unit (SPU v2)

Setup, the vertex transform and indexed primitive assembly run as microcode
(`rtl/gpu/spu_setup.spu`, 276 instructions) on a small programmable engine,
`rtl/gpu/tsr_spu.v`, assembled by `scripts/spuasm.py`:

* 64 registers of 36 bits, the microcode and a 64-vertex **post-transform
  vertex cache** share two 512×36 block RAMs (both written together; port A
  also fetches microcode), so operand selection needs no multiplexers. Map:
  `r0..r63` (`r63` reads as zero), microcode from 64 (a jump table at 64..66
  selects the entry), vertex cache at 384..511 (two words per vertex).
* One 36-bit ALU, one signed 18×18 multiply-accumulator into a 40-bit
  accumulator (shift 0 / 17 / 34 for the chunked `gx·(cx−x0)` mod 2^38), and the
  54-iteration divider (with an overflow flag: quotient ≥ 2^34). Two clocks per
  instruction (three for `ldx`) plus divider stalls: at most 846 clocks per
  Gouraud triangle.
* Entry 0 (`TRI`): the command processor writes the vertex words into `r0..r5`.
  Entry 1 (DRAW vertex): `r0`, `r1` = model-space vertex, `r2` = 2·index.
  Entry 2 (DRAW triangle): `r0` = `{i2, i1, i0}`. Render state lives in `r6`
  (flags), `r7`, `r8` (scissor, high bounds clamped to the render target as they
  are stored — the same result as clamping in setup); the geometry registers
  `G0..G15` (`SET_REG` 16..31) in `r32..r47`. Host writes are sign-extended
  from 32 to 36 bits.
* Instruction word `[35:31] op [30:25] d [24:19] a [18:13] b [12:0] imm`; ops:
  `add sub addi min max sra4 sll4 unpk tlb pack` (ALU), `mova`/`movq` (move the
  accumulator, optionally `>>> 14`, or the quotient `>>> 20`), `mset madd msub` (MAC),
  `ldx stx` (register-file indexed load / store, for the vertex cache), `out`
  (write a record word in one of seven formats), `div`, `brz brneg brpos brbc
  brov jmp`, `accept`, `reject`.

### Vertex transform (DRAW, exact integer algorithm)

For each vertex `(x, y, z)` (signed 16-bit model units) of a DRAW, with the
geometry registers `M` (3×3, Q14, used as 18-bit signed), `T`, `FOCAL` (1/16
pixel), `ZK`, `VPC = {cy, cx}` (1/16 pixel) and `NEAR`:

1. `E_r = ((M_r0·x + M_r1·y + M_r2·z) >>> 14) + T_r` (40-bit accumulator,
   36-bit registers; `E.x`, `E.y` must fit 18 bits signed to be meaningful).
2. If `E.z < NEAR` the vertex is **culled**.
3. `q = trunc((E.x·FOCAL) · 2^20 / E.z)` (sign-magnitude divide); if
   `|q| ≥ 2^34` (more than 1024 pixels off centre) the vertex is culled;
   `sx = cx + (q >>> 20)`; likewise `sy = cy − ((E.y·FOCAL·2^20 / E.z) >>> 20)`.
4. `depth = max(0, 65535 − (trunc(ZK·2^20 / E.z) >>> 20))`.
5. The cache gets `xy = {sy[15:0], sx[15:0]}`, `zc = {depth[15:0], rgb565}`;
   a culled vertex gets `xy = 0x8000_8000` (unreachable for a live vertex).

A DRAW triangle that uses a culled vertex is rejected (guard band instead of
clipping: triangles crossing the near plane, or with a vertex more than 1024
pixels from the centre, disappear rather than being clipped). Otherwise its
three cached vertices go through triangle setup exactly as a `TRI` packet. The
cache keeps its contents between DRAWs, so later DRAWs may reuse vertices.
`model/tsr_model.h` (`transform`, `assemble`) is the executable form.

## 5. Strip rasterization (exact)

```
for strip s:  y0 = s*STRIP_H;  y1 = y0 + STRIP_H - 1
  colour[] = CLEAR_COLOR (of the front frame);  Z[] = 0xFFFF
  for each record in submission order:
    if ymax < y0 or ymin > y1: skip
    r0 = max(ymin, y0);  r1 = min(ymax, y1);  dy = r0 - ymin
    Erow[e] = E00[e] + dy*16*Bx[e]
    Prow[a] = P00[a] + dy*gy[a]               (mod 2^34)
    for y in r0..r1:
      E = Erow;  P = Prow
      for x in xmin..xmax:
        if E[0] >= 0 and E[1] >= 0 and E[2] >= 0:  shade(x, y, P)
        E[e] += -16*By[e];   P[a] += gx[a]
      Erow[e] += 16*Bx[e];   Prow[a] += gy[a]
```

The hardware ends a row early once it leaves the triangle (a row of a convex
region is one span). This changes timing only, never the image.

**shade(x, y, P)**

```
z  = clamp(P_z >> 16, 0, 65535)          (P interpreted as signed 34-bit)
c8 = clamp(P_c >> 16, 0, 255)            for r, g, b
pass = ZFUNC: ALWAYS | z < Zbuf | z <= Zbuf | z > Zbuf
if pass:
  colour = pack565(r8, g8, b8, x, y)
  if ZWRITE: Zbuf = z
pack565 without DITHER: (r8>>3, g8>>2, b8>>3)
pack565 with DITHER:    d = BAYER4[y&3][x&3]   (0 8 2 10 / 12 4 14 6 / 3 11 1 9 / 15 7 13 5)
                        r5 = min(255, r8 + (d>>1)) >> 3
                        g6 = min(255, g8 + (d>>2)) >> 2
                        b5 = min(255, b8 + (d>>1)) >> 3
```

---

## 6. Command packets

The CP reads 32-bit words from a ring (`RING_BASE`, `RING_MASK`) between the
read pointer it owns (`RING_RPTR`) and the host-written `RING_WPTR`.
Header: `[31:24]` opcode, `[23:0]` arguments.

| Opcode | Name | Payload | Effect |
|---|---|---|---|
| 0x00 | `NOP` | — | — |
| 0x01 | `SET_REG` | hdr `[7:0]` first reg, `[15:8]` count n; then n words | write state registers |
| 0x02 | `TRI` | 6 words: `v0.xy v0.zc v1.xy v1.zc v2.xy v2.zc` | set up one triangle into the back frame |
| 0x03 | `END_FRAME` | — | back frame complete; CP stalls until it is swapped to front at vblank |
| 0x04 | `FENCE` | hdr `[23:0]` value | `FENCE = value` once all earlier work has been consumed |
| 0x05 | `DRAW` | 2 words: `{nverts[22:16], vb[15:0]}`, `{ntris[23:16], ib[15:0]}` | transform `min(nverts, 64)` vertices from word address `vb` (2 words each: `{y, x}`, `{z, rgb565}`), then set up `ntris` indexed triangles from `ib` (one word each: `{i2[23:16], i1[15:8], i0[7:0]}`, 6 bits used) |

Vertex words: `xy = {y[15:0], x[15:0]}`, `zc = {z[15:0], rgb565[15:0]}`.
More than `MAX_TRIS` accepted triangles in one frame are dropped and set the
sticky `TRI_OVERFLOW` status bit.

### State registers (written through `SET_REG`)

| Index | Name | Reset | Fields |
|---|---|---|---|
| 0 | `RENDER_FLAGS` | 0 | `[0]` CULL_POS, `[1]` CULL_NEG, `[3:2]` ZFUNC (0 always, 1 less, 2 lequal, 3 greater), `[4]` ZWRITE, `[5]` GOURAUD, `[6]` DITHER |
| 1 | `CLEAR_COLOR` | 0 | `[15:0]` RGB565, latched into the frame at `END_FRAME` |
| 2 | `SCISSOR_X` | `{RT_W-1, 0}` | `[11:0]` xmin, `[27:16]` xmax |
| 3 | `SCISSOR_Y` | `{RT_H-1, 0}` | `[11:0]` ymin, `[27:16]` ymax |
| 16..24 | `M00..M22` | 0 | 3×3 matrix, row major, Q14 (18-bit signed range) |
| 25..27 | `TX, TY, TZ` | 0 | translation, model units |
| 28 | `FOCAL` | 0 | focal length, 1/16 pixel |
| 29 | `ZK` | 0 | depth numerator (`depth = 65535 − ZK / z`) |
| 30 | `VPC` | 0 | viewport centre `{cy, cx}`, 1/16 pixel each |
| 31 | `NEAR` | 0 | near plane, model units |

`RENDER_FLAGS` and scissor are captured **per triangle** at setup time.

---

### Triangle store organisation

A record is 20 words of 36 bits. Word `w` of the record in slot `s` lives in
memory `w mod 5` at row `{s, w div 5}`: five 512×36 block RAMs (one each on the
9K) read in parallel, so a record arrives in four clocks and no block-RAM read
multiplexer is needed. Slots `0..MAX_TRIS-1` and `MAX_TRIS..2·MAX_TRIS-1` are
the two frame buffers.

## 7. MMIO registers (host view, GPU base)

| Offset | Name | Access | Description |
|---|---|---|---|
| 0x00 | `ID` | R | `0x54535232` ("TSR2") |
| 0x04 | `STATUS` | R | `[0]` CP busy, `[1]` back frame queued (waiting for swap), `[2]` raster busy, `[3]` TRI_OVERFLOW (sticky) |
| 0x08 | `RING_BASE` | W | ring start, word address in shared RAM |
| 0x0C | `RING_MASK` | W | ring size in words − 1 (power of two) |
| 0x10 | `RING_WPTR` | W | host write offset (words) |
| 0x14 | `RING_RPTR` | R | CP read offset (words) |
| 0x18 | `CTRL` | W | `[0]` CP enable |
| 0x1C | `FENCE` | R | last fence value |
| 0x20 | `VBLANK_COUNT` | R | vertical blanks seen (16 bit) |
| 0x24 | `SWAP_COUNT` | R | frames presented (16 bit) |
| 0x28 | `UNDERRUN_COUNT` | R | strips that missed their deadline (16 bit) |
| 0x2C | `FRONT_TRIS` | R | triangles in the displayed frame |

---

## 8. Tang Nano 9K SoC memory map

| Range | Device |
|---|---|
| `0x0000_0000 – 0x0000_1FFF` | 8 KB RAM (code, data, stack, command ring); 2nd port owned by the CP |
| `0x1000_0000 – 0x1000_00FF` | GPU MMIO (section 7) |
| `0x2000_0000` | `LEDS` (W, 6 bits, active-high in software) |
| `0x2000_0004` | `UART_TX` (W byte / R `[0]` busy), 115200 8N1 |
| `0x2000_0008` | `BUTTONS` (R, `[1:0]`) |
| `0x2000_000C` | `CYCLES` (R, free-running core-clock counter) |
| `0x2000_0010` | `SIM_EXIT` (W, ends simulation; ignored in hardware) |

The v2 9K build uses `rtl/cpu/tsr_rv32s.v`, a **bit-serial RV32I** core: two
32-bit shift registers and a 1-bit ALU, immediates picked bit by bit out of the
instruction register, the PC with its own +4 incrementer and everything else
(targets, addresses, link values) through the serial ALU. CPI 37 on the
differential test. With the GPU transforming vertices, the host only writes
about 25 command words per cube frame, so the slow core costs nothing visible.

The multi-cycle core (`rtl/cpu/tsr_rv32.v`, `build.py --cpu mc`) is also kept: multi-cycle,
serial shifter, synchronous-read register file, no CSRs or interrupts.
`HAS_M = 1` adds the iterative RV32M unit (36 clocks per mul/div). The 9K build
uses `HAS_M = 0` (RV32I) to fit the LUT budget; its firmware is compiled with
`-march=rv32i` and libgcc supplies multiply/divide, which is plenty for
transforming 8 vertices a frame. Measured CPI on the differential test: 5.8
(RV32I build) / 8.0 (RV32IM build, divide-heavy).

---

## 9. Clocking and CDC

* `clk_pix` drives video timing, scanout and TMDS encoding.
* `clk_core` drives CP, setup, rasterizer, CPU and triangle store.
* The colour strip buffers are simple dual-port RAMs written on `clk_core` and
  read on `clk_pix` — the only data path crossing domains.
* Two control events cross pix→core: `strip_done` and `frame_start`, each as a
  toggle through a 2-flop synchroniser (`tsr_sync_pulse`). Events are thousands
  of cycles apart, so none are lost. Quasi-static configuration needs no
  crossing.
* On the 9K v0.1 bitstream both clocks are the same 25.2 MHz net; the testbench
  also runs them at different frequencies to prove the CDC logic.

---

## 10. Block RAM budget (9K)

| Memory | Geometry | 18 Kbit blocks |
|---|---|---|
| Colour strips (2 banks) | 2 × 2560 × 16 | 6 |
| Z strip | 2560 × 16 | 3 |
| Triangle store (2 × 64 records × 20 words) | 5 × 512 × 36 | 5 |
| CPU RAM 8 KB (4 byte lanes, no-change port A) | 4 × 2048 × 8 | 4 |
| CPU register file | 32 × 32 | LUT RAM |
| **Total (Yosys)** | | **22 of 26** |

---

## 11. Verification strategy

1. `model/` — C++ golden model (setup, raster, CP) that defines the expected
   image of any command stream; also checks the fill rule (shared edges are
   covered exactly once).
2. Unit testbenches (Icarus Verilog): TMDS encode/decode round trip, setup
   records vs model, rasterized strips vs model.
3. GPU testbench: command stream → full GPU → scanout → TMDS → decoded frame,
   compared pixel-exact with the model.
4. CPU tests: instruction self-checks and C programs on the RTL core.
5. SoC testbench: the real firmware drives the GPU; the command stream it
   produces is compared against the same firmware compiled for the host.
