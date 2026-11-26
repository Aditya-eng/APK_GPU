# Roadmap

Status legend: ✅ done and verified in simulation · 🔶 in progress · ⬜ planned

| Phase | Scope | Status |
|---|---|---|
| 0 | Platform choice, architecture contract, repo layout | ✅ |
| 1 | Bit-exact C++ golden model, image tools, regression runner | ✅ |
| 2 | Video: 640×480 timing, strip scanout, TMDS/DVI encoder | ✅ |
| 3 | Command processor + ring; own RV32IM host CPU + firmware | ✅ |
| 4 | Triangle setup engine + strip rasterizer (edge, Z, Gouraud, dither) | ✅ |
| 5 | Texture unit: 4×4-swizzled textures, palette, bilinear, small cache | ⬜ |
| 6 | Mid-range port: DRAM framebuffer resolve mode, multiple rasterizers | ⬜ |
| 7 | Hardware vertex transform (fixed-point geometry engine) | ⬜ |
| 8 | Host drivers: Linux DRM/KMS + Mesa Gallium (mid-range) | ⬜ |

## Tang Nano 9K bring-up status

* Whole system verified in simulation in the exact 9K configuration (RV32I
  firmware, one 25 MHz clock): decoded HDMI frames pixel-exact, no underruns.
* Open flow: Yosys + nextpnr-himbaechel pack the design at LUT4 7,950 / 8,640
  (92 %), DFF 57 %, BSRAM 22/26, 2 multipliers; **placement fails at that
  density** — more LUTs must go before a bitstream exists.
* Dense 64-triangle scenes need up to 14.6k clocks per strip against a 12.8k
  budget at 25.2 MHz; the cube needs ~3.3k.
* `syn/artix7/run.py` (Vivado OOC, mid-range sizing) fails on the space in the
  repo path.

## Ideas beyond FuryGPU's published design

* Keep several texture/sampler states in flight instead of flushing between primitives.
* Non-blocking (hit-under-miss) texture cache, prefetch at primitive setup.
* Trilinear filtering with a fractional LOD; BC1/DXT1 decode.
* Hierarchical Z per strip/tile, early Z before texturing.
* An OpenGL path through Mesa so unmodified games run without per-game ports.
