# Platforms

Tessera's RTL is vendor-neutral Verilog-2005: memories are inferred, the only
vendor primitives live in `rtl/platform/<board>/` (PLL, clock divider, TMDS
serializer, differential output buffers).

## Tier 1 — Sipeed Tang Nano 9K (bitstream builds; not yet run on a board)

Measured (nextpnr-himbaechel, post-route): LUT4 6,676 / 8,640 (77 %), DFF 2,779
(43 %), BSRAM 24 / 26, MULT18X18 2 / 20, rPLL 1, Fmax 55.5 MHz at 25.2 MHz.

| Resource | GW1NR-9 | Tessera use |
|---|---|---|
| LUT4 / FF | 8,640 / 6,480 | CPU + GPU + video |
| Block RAM | 26 × 18 Kbit | 24 blocks (architecture.md §10 + 2 for the SPU) |
| 18×18 multipliers | 20 | SPU MAC, raster strip start |
| PLL | 2 rPLL | 27 MHz → 126 MHz TMDS 5× clock, ÷5 → 25.2 MHz pixel |
| On-package PSRAM | 64 Mbit | not used in v0.1 (needed for resolve mode) |
| Video | HDMI connector (driven as DVI) | 640×480@60, 320×240 render target ×2 |

"RISC-V on the Tang Nano 9K" is a *soft* core: the GW1NR-9 has no hard CPU.
Gowin ships an encrypted PicoRV32 IP; Tessera uses its own small RV32IM core
(`rtl/cpu/tsr_rv32.v`) instead, so the whole system simulates in open tools.

Pins (`rtl/platform/tangnano9k/tangnano9k.cst`): clk 52, LEDs 10/11/13/14/15/16
(active low), S1 = 3, S2 = 4, UART TX 17 / RX 18 (on-board BL702 USB-UART),
HDMI TMDS clock 69/68, data0 71/70, data1 73/72, data2 75/74.

Toolchains available on this machine:
* Open flow: `C:\oss-cad-suite` — Yosys 0.68, nextpnr-himbaechel, Apicula
  (`gowin_pack`), openFPGALoader, Icarus Verilog 14.
* Vendor flow: Gowin EDA 1.9.11.03 Education (`gw_sh`).
* Firmware: `riscv64-unknown-elf-gcc` 13.4 from AMD Vitis 2026.1
  (`-march=rv32im -mabi=ilp32` multilib present).

## Tier 2 — mid-range (scale-up target, board not chosen yet)

The same core, re-parameterised: larger render target, `MAX_TRIS` in the
thousands, 2–4 strip rasterizers, a DRAM framebuffer ("resolve mode"),
texture units, and a faster pipelined setup engine.

| Candidate | FPGA | Host link | Video out | DRAM | Fit for Tessera |
|---|---|---|---|---|---|
| Digilent Nexys Video | XC7A200T (134k LUT6, 365 BRAM36, 740 DSP) | USB/UART only | HDMI out | 512 MB DDR3 | Best "display GPU" board: real HDMI, big BRAM, onboard soft CPU host |
| AMD Kria KV260 | Zynq UltraScale+ (K26 SOM) | Cortex-A53 Linux as host over AXI | DisplayPort + HDMI | 4 GB DDR4 | Same silicon family as FuryGPU; Linux DRM driver path |
| Artix-7 PCIe M.2 card (LiteFury / NiteFury class) | XC7A100T/200T | PCIe Gen2 x4 | none (read back over PCIe) | 512 MB DDR3 | Closest to a real "plug-in GPU" on a budget |
| AMD VC709 (you have a project for it) | XC7VX690T | PCIe Gen3 x8 | none on board (FMC HDMI card needed) | 2 × DDR3 SODIMM | Overkill fabric, excellent for multi-rasterizer and PCIe experiments |

Vivado 2026.1 is installed with **Virtex-7 device support only**; the Artix-7 /
Kintex-7 / Zynq UltraScale+ options need their device files added first.
`syn/xilinx7/run.py` (default part: the VC709's xc7vx690t) shows the GPU core
scaled to 640×480 / 256 triangles at 100 MHz needs 2,504 LUTs, 1,985 FFs,
23 BRAM tiles and 3 DSPs, with +2.74 ns slack.

The board decision mainly hinges on **host model** (soft CPU vs ARM vs PCIe)
and **video output** (HDMI on board vs readback).
