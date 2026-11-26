# Tessera GPU

A from-scratch, fixed-function 3D GPU for FPGAs: a command processor, a
hardware triangle-setup engine and a strip-based rasterizer with Z-buffer,
Gouraud shading and ordered dithering, driving DVI/HDMI directly.

It is designed to run on a **Sipeed Tang Nano 9K** (GW1NR-9, with Tessera's
own RV32IM soft CPU as the host) and to scale to a **mid-range FPGA**
(Artix-7 / Kintex-7 / Zynq UltraScale+) with the same RTL.

The 9K has 58 KB of block RAM, so Tessera keeps **no framebuffer**: it stores
the frame's triangle list and re-renders the screen every refresh, one 8-row
strip ahead of the beam ("beam racing").

* Architecture and bit-exact math: [docs/architecture.md](docs/architecture.md)
* Boards and resource budgets: [docs/platforms.md](docs/platforms.md)
* Phases and status: [docs/roadmap.md](docs/roadmap.md)

## Layout

```
rtl/common    shared RTL: RAMs, CDC synchronisers
rtl/video     video timing, strip scanout, TMDS encoder
rtl/gpu       command processor, setup engine, divider, strip rasterizer, GPU top
rtl/cpu       tsr_rv32 — RV32IM multi-cycle core
rtl/soc       9K SoC: CPU + RAM + GPU + UART/LEDs
rtl/platform  board tops and constraints (tangnano9k)
model         C++ golden model and vector generators
sim           testbenches and the regression runner
sw            firmware (C, RV32IM), startup code, CPU tests
syn           synthesis / place-and-route scripts
scripts       image conversion and comparison helpers
```

## Quick start

```sh
python sim/run.py            # build the model, run every testbench, compare images
python syn/tangnano9k/build.py   # Yosys + nextpnr-himbaechel + gowin_pack → .fs bitstream
```

Tool paths are configured in `scripts/tools.py` (OSS CAD Suite, MSYS2 GCC,
AMD Vitis RISC-V GCC).

## License

Not chosen yet — until a license is added, all rights are reserved by the author.
