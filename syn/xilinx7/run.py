"""Larger-FPGA readiness check: out-of-context Vivado synthesis of the GPU core
scaled to 640x480 / 256 triangles / 100 MHz core clock.

    python syn/xilinx7/run.py [--part PART]

Default part: xc7vx690tffg1761-2 (the VC709's Virtex-7, installed here). For a
Nexys Video use --part xc7a200tsbg484-1 once Artix-7 support is installed.
Reports land in build/xilinx7/util.txt and timing.txt.
"""
import os
import re
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(os.path.dirname(os.path.dirname(HERE)), "scripts"))
import tools  # noqa: E402

VIVADO = os.environ.get("TSR_VIVADO", r"C:\AMDDesignTools\2026.1\Vivado\bin\vivado.bat")


def main(argv):
    part = argv[argv.index("--part") + 1] if "--part" in argv else "xc7vx690tffg1761-2"
    d = tools.mkdir("xilinx7")
    tools.run([sys.executable, os.path.join(tools.ROOT, "scripts", "spuasm.py"),
               os.path.join(tools.ROOT, "rtl", "gpu", "spu_setup.spu"), os.path.join(d, "spu_setup.hex")],
              quiet=True)
    tcl = os.path.relpath(os.path.join(HERE, "synth_gpu.tcl"), d)
    p = subprocess.run([VIVADO, "-mode", "batch", "-nojournal", "-log", "vivado.log", "-source", tcl,
                        "-tclargs", part],
                       cwd=d, capture_output=True, text=True)
    if p.returncode != 0 or "TESSERA: synthesis done" not in p.stdout:
        print(p.stdout[-3000:], p.stderr[-2000:])
        raise SystemExit("Vivado synthesis failed (build/xilinx7/vivado.log)")
    util = open(os.path.join(d, "util.txt")).read()
    for name in ("Slice LUTs", "Slice Registers", "Block RAM Tile", "DSPs"):
        # | Site Type | Used | Fixed | Prohibited | Available | Util% |
        m = re.search(r"\|\s*" + re.escape(name) + r"\*?\s*\|" + r"\s*([\d.]+)\s*\|" * 5, util)
        if m:
            print(f"  {name:16s} {m.group(1):>8s} / {m.group(4):>8s}  ({m.group(5)}%)")
    timing = open(os.path.join(d, "timing.txt")).read()
    m = re.search(r"WNS\(ns\)\s+TNS\(ns\).*?\n[-\s]+\n\s*([-\d.]+)\s+([-\d.]+)", timing)
    if m:
        print(f"  worst negative slack {m.group(1)} ns (100 MHz core / 25.2 MHz pixel) on {part}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
