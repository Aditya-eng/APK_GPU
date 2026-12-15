# Roadmap

Status legend: ✅ done and verified in simulation · 🔶 in progress · ⬜ planned

| Phase | Scope | Status |
|---|---|---|
| 0 | Platform choice, architecture contract, repo layout | ✅ |
| 1 | Bit-exact C++ golden model, image tools, regression runner | ✅ |
| 2 | Video: 640×480 timing, strip scanout, TMDS/DVI encoder | ✅ |
| 3 | Command processor + ring; own RV32IM host CPU + firmware | ✅ |
| 4 | Triangle setup engine + strip rasterizer (edge, Z, Gouraud, dither) | ✅ |
| 5 | Texture unit: 4×4-swizzled textures, palette, bilinear, small cache (mid-range board) | ⬜ |
| 6 | Mid-range port: DRAM framebuffer resolve mode, multiple rasterizers | ⬜ |
| 7 | Hardware vertex transform (fixed-point geometry engine): `DRAW`, SPU v2 microcode, 64-vertex cache | ✅ (v2) |
| 8 | Host drivers: Linux DRM/KMS + Mesa Gallium (mid-range) | ⬜ |

## Tang Nano 9K bring-up status

* Whole system verified in simulation in the exact 9K configuration (RV32I
  firmware, one 25 MHz clock): decoded HDMI frames pixel-exact, no underruns.
* **Bitstream builds** (`syn/tangnano9k/build.py`), v2 with the hardware
  vertex transform: LUT4 6,551 / 8,640 (76 %), DFF 44 %, BSRAM 24/26, 2 of 20
  multipliers; post-route Fmax 45.3 MHz against the 25.2 MHz clock (v1:
  6,676 LUT4, 55.5 MHz). The v2 area trims that made room are listed in
  `docs/v2_progress.md`. Getting there took replacing the setup state machine with
  the microcoded SPU (−800 LUTs net) and the earlier sharing/RAM work.
* Packing uses a patched copy of Apicula's `gowin_pack` (MULT18X18 B-input
  fuse index bug in 0.34.dev, see the build script); the installed tools are
  unchanged.
* **Not yet run on a board.** First checks: HDMI picture, UART banner at
  115200, LEDs counting.
* Dense 64-triangle scenes need up to 14.6k clocks per strip against a 12.8k
  budget at 25.2 MHz (the cube needs ~3.3k). With 55 MHz of timing headroom the
  core can move to its own faster clock (the CDC is already verified).

## Larger FPGA readiness

`syn/xilinx7/run.py` synthesises the GPU core out of context at 640×480,
256 triangles per frame and a 100 MHz core clock. On the VC709's
xc7vx690t (the only 7-series family installed here): 2,504 LUTs, 1,985
registers, 23 BRAM tiles, 3 DSPs, +2.74 ns slack at 100 MHz.

## Ideas beyond FuryGPU's published design

* Keep several texture/sampler states in flight instead of flushing between primitives.
* Non-blocking (hit-under-miss) texture cache, prefetch at primitive setup.
* Trilinear filtering with a fractional LOD; BC1/DXT1 decode.
* Hierarchical Z per strip/tile, early Z before texturing.
* An OpenGL path through Mesa so unmodified games run without per-game ports.
