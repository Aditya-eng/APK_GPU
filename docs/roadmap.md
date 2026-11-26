# Roadmap

Status legend: ✅ done and verified in simulation · 🔶 in progress · ⬜ planned

| Phase | Scope | Status |
|---|---|---|
| 0 | Platform choice, architecture contract, repo layout | ✅ |
| 1 | Bit-exact C++ golden model, image tools, regression runner | ⬜ |
| 2 | Video: 640×480 timing, strip scanout, TMDS/DVI encoder | ⬜ |
| 3 | Command processor + ring; own RV32IM host CPU + firmware | ⬜ |
| 4 | Triangle setup engine + strip rasterizer (edge, Z, Gouraud, dither) | ⬜ |
| 5 | Texture unit: 4×4-swizzled textures, palette, bilinear, small cache | ⬜ |
| 6 | Mid-range port: DRAM framebuffer resolve mode, multiple rasterizers | ⬜ |
| 7 | Hardware vertex transform (fixed-point geometry engine) | ⬜ |
| 8 | Host drivers: Linux DRM/KMS + Mesa Gallium (mid-range) | ⬜ |

## Ideas beyond FuryGPU's published design

* Keep several texture/sampler states in flight instead of flushing between primitives.
* Non-blocking (hit-under-miss) texture cache, prefetch at primitive setup.
* Trilinear filtering with a fractional LOD; BC1/DXT1 decode.
* Hierarchical Z per strip/tile, early Z before texturing.
* An OpenGL path through Mesa so unmodified games run without per-game ports.
