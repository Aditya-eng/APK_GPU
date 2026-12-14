# Tessera v2 — work log (resume here)

Branch `tessera-v2` (v1 is `main`, pushed to origin). Goal set by the owner:
make the GPU better in performance, efficiency and LUT count than v1. Push
only when the owner says so.

## Done (verified)

| Piece | Where | Check |
|---|---|---|
| v1 baseline: CPU builds a cube frame in **~54,500 clocks** (RV32I, software mul/div) | `main` | `tb_soc` END_FRAME monitor |
| SPU v2: 64 regs, `pack ldx stx brov movq`, 3-entry jump table, 64-vertex cache in RF | `rtl/gpu/tsr_spu.v`, `scripts/spuasm.py` | `setup` test: 4000 vectors bit-exact, worst 846 clk |
| Vertex transform + indexed triangles in microcode | `rtl/gpu/spu_setup.spu` (276 words) | `gpu` test PASS (basic + cube + mesh3d torus, 0 pixel errors) |
| `DRAW` packet, geometry regs `SET_REG 16..31` | `rtl/gpu/tsr_cmdproc.v`, `sw/common/tsr_cmd.h` | same |
| Model: `transform()`, `assemble()`, scene `@c00` data sections | `model/tsr_model.h`, `model/tsr_ref.cpp` | `model` PASS |
| Cube firmware: no multiplies, 25 words/frame | `sw/fw/demo/cube_scene.c` | `soc_s` PASS |
| Bit-serial RV32I core | `rtl/cpu/tsr_rv32s.v` | `cpu_s` PASS (CPI 37.3); `soc_s` PASS |
| v2 CPU cost per cube frame, serial core: **~25,200 clocks** | | `soc_s` |
| v2 CPU cost per cube frame, multi-cycle core: **2,987 clocks** (18x less than v1) | | `soc` PASS |
| Area trims (exact): SPU move mux, CP DRAW (nverts 7 bit, ntris 8 bit, word 2 read after the vertex pass), 16-bit SWAP_COUNT, raster row start precomputed (2-way E/P muxes) | | `model setup raster` PASS |

## Area (Yosys per-module LUT+ALU, `python syn/tangnano9k/breakdown.py`)

| Module | v1 | v2 now |
|---|---|---|
| CPU | 1,322 (tsr_rv32, HAS_M=0) | 524 (tsr_rv32s) |
| SPU | 1,261 (1,400 standalone) | 1,791 (1,743 standalone) |
| Command processor | 395 | 609 |
| Raster | 2,853 | 2,915 (unchanged RTL) |

Problem found: v2 + serial CPU **failed placement** on the 9K (LUT4 7,163 +
ALU 1,554 > 8,640 sites; v1 was 6,855 + 1,552). After the trims the flattened
Yosys count is **LUT 5,151 / ALU 1,313** (v2 before: 5,481 / 1,347; v1 5,175 /
1,367). `build.py --synth-only` prints these in ~4 min.

## Next

1. (done, see above; more margin welcome) Slim the SPU (target ≤ v1's 1,400 standalone: `python scripts/area.py tsr_spu
   rtl/common/tsr_ram_sdp.v rtl/gpu/tsr_divider.v rtl/gpu/tsr_spu.v`, needs
   `build/area/spu_setup.hex` from spuasm) and the CP (ntris 8 bits, narrower
   counters).
2. Rebuild: `python syn/tangnano9k/build.py --out tn9k_v2` (serial CPU) and
   `--cpu mc --out tn9k_v2mc`; record LUT / Fmax.
3. Rerun the full regression (`python sim/run.py`, ~30 min; add `cpu_s soc_s`).
4. Final v1-vs-v2 table in README / roadmap; commit; ask before pushing.

**v2 + multi-cycle CPU bitstream builds** (`build/tn9k_v2mc/tessera.fs`):
LUT4 6,551 / 8,640 (76 %), ALU 1,568, DFF 2,827, BSRAM 24/26, Fmax 45.3 MHz
(v1: 77 %, 55 MHz; target 25.2 MHz).

In flight at last checkpoint: place-and-route `build.py --out tn9k_v2`;
`gpu_sameclk` (checks the CP change end to end, prints SPU cost per job).
