# Tessera GPU

A from-scratch, fixed-function 3D GPU for FPGAs: a command processor, a
microcoded triangle-setup engine (the SPU) and a strip-based rasterizer with Z-buffer,
Gouraud shading and ordered dithering, driving DVI/HDMI directly — plus
Tessera's own RISC-V CPU as the host that feeds it.

It targets a **Sipeed Tang Nano 9K** (GW1NR-9) today and is parameterised to
scale to a **mid-range FPGA** (Artix-7 / Kintex-7 / Zynq UltraScale+).

The 9K has 58 KB of block RAM, so Tessera keeps **no framebuffer**: it stores
the frame's triangle list and re-renders the screen every refresh, one 8-row
strip ahead of the beam ("beam racing").

* Architecture and bit-exact math: [docs/architecture.md](docs/architecture.md)
* Boards and resource budgets: [docs/platforms.md](docs/platforms.md)
* Phases and status: [docs/roadmap.md](docs/roadmap.md)

## What works (in simulation, pixel-exact against the C++ model)

* Spinning Gouraud cube: firmware on the RTL CPU drives the GPU through the
  command ring; decoded DVI frames equal the model's images of the same frames.
* Setup (SPU microcode): 4000 random triangles, every record word bit-exact.
* Rasterizer: 14 frames (fill-rule meshes, random 64-triangle scenes, Z modes,
  scissor, dither) pixel-exact; CDC with unrelated core/pixel clocks.
* CPU: RV32I and RV32IM builds checked against the same C program on the host.
* Hardware vertex transform (v2): `DRAW` transforms up to 64 vertices
  (3×3 matrix + translation, perspective divide, near-plane and guard-band
  culling) and assembles indexed triangles in SPU microcode; a 40-vertex /
  80-triangle torus scene renders pixel-exact.
* Tang Nano 9K bitstream: 76 % of LUTs, 45 MHz Fmax at a 25.2 MHz clock
  (not yet run on a board).

## v2 against v1 (measured)

| | v1 (`main`) | v2 |
|---|---|---|
| CPU clocks to build one cube frame | ~54,500 | **2,987** (18× less) |
| Where vertices are transformed | CPU, software multiply | GPU microcode, 228 clocks / vertex |
| 9K LUT4 (build report) | 6,676 (77 %) | 6,551 (76 %) |
| Post-route Fmax (needs 25.2 MHz) | 55.5 MHz | 45.3 MHz |

v2 does the vertex work in hardware in no more logic than v1. A bit-serial
RV32I core (`rtl/cpu/tsr_rv32s.v`, `build.py --cpu serial`) is also included:
about 2.5× smaller than the RV32I multi-cycle core on its own (524 against 1,322
LUT+ALU), but in the full 9K
design it saves only ~120 LUTs while running 8× slower, so it is not the default.

## Layout

```
rtl/common    shared RTL: RAMs, CDC synchronisers
rtl/video     video timing, strip scanout, TMDS encoder
rtl/gpu       command processor, SPU (microcoded setup) + microcode, divider, triangle store,
              rasterizer, GPU top
rtl/cpu       tsr_rv32 (RV32I / RV32IM multi-cycle core), its mul/div unit, tsr_rv32s (bit-serial RV32I)
rtl/soc       9K SoC: CPU + RAM + GPU + UART/LEDs
rtl/platform  board tops and constraints (tangnano9k)
model         C++ golden model and vector generators
sim           testbenches and the regression runner
sw            firmware (C), startup code, CPU test
syn           Tang Nano 9K open-source build, Vivado out-of-context synthesis (7-series)
scripts       tool paths, firmware builder, SPU assembler, image helpers
```

## Quick start

```sh
python sim/run.py                    # model + all testbenches (the gpu test takes ~15 min)
python sim/run.py model setup raster # a quick subset
python syn/tangnano9k/build.py       # firmware -> Yosys -> nextpnr-himbaechel -> gowin_pack (--cpu serial|mc)
python scripts/area.py tsr_spu rtl/common/tsr_ram_sdp.v rtl/gpu/tsr_divider.v rtl/gpu/tsr_spu.v  # one module's LUTs
python syn/tangnano9k/breakdown.py   # per-module LUT/ALU/DFF usage on the 9K
python syn/xilinx7/run.py            # Vivado OOC synthesis of the scaled-up core (VC709 part)
```

Tool paths live in `scripts/tools.py` (OSS CAD Suite, MSYS2 GCC, AMD Vitis
RISC-V GCC, Vivado); override them with the `TSR_*` environment variables.

## Running on a Tang Nano 9K

1. `python syn/tangnano9k/build.py` produces `build/tangnano9k/tessera.fs`.
2. Load it into SRAM (lost at power-off): `openFPGALoader -b tangnano9k build/tangnano9k/tessera.fs`
   or into flash: `openFPGALoader -b tangnano9k -f build/tangnano9k/tessera.fs`.
3. HDMI shows the spinning cube at 640×480@60 (25.2 MHz, DVI mode). The USB
   serial port (115200 8N1) prints the GPU ID and, every 64 frames, the frame
   and underrun counters. LED0–4 show a frame counter; LED5 lights on a CPU trap.
   S1 resets.

Not yet tried on real hardware — see docs/roadmap.md for what is verified.

## License

Not chosen yet — until a license is added, all rights are reserved by the author.
