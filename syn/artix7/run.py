"""Mid-range readiness check: out-of-context Vivado synthesis of the GPU core
scaled to 640x480 / 256 triangles / 100 MHz on an Artix-7 200T.

    python syn/artix7/run.py

Reports land in build/artix7/util.txt and timing.txt.
"""
import os
import re
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(os.path.dirname(os.path.dirname(HERE)), "scripts"))
import tools  # noqa: E402

VIVADO = os.environ.get("TSR_VIVADO", r"C:\AMDDesignTools\2026.1\Vivado\bin\vivado.bat")


def main():
    d = tools.mkdir("artix7")
    tcl = os.path.relpath(os.path.join(HERE, "synth_gpu.tcl"), d)
    p = subprocess.run([VIVADO, "-mode", "batch", "-nojournal", "-log", "vivado.log", "-source", tcl],
                       cwd=d, capture_output=True, text=True)
    if p.returncode != 0 or "TESSERA: synthesis done" not in p.stdout:
        print(p.stdout[-3000:], p.stderr[-2000:])
        raise SystemExit("Vivado synthesis failed (build/artix7/vivado.log)")
    util = open(os.path.join(d, "util.txt")).read()
    for name in ("Slice LUTs", "Slice Registers", "Block RAM Tile", "DSPs"):
        m = re.search(r"\|\s*" + re.escape(name) + r"\*?\s*\|\s*([\d.]+)\s*\|.*?\|\s*([\d.]+)\s*\|\s*([\d.]+)\s*\|", util)
        if m:
            print(f"  {name:16s} {m.group(1):>8s} / {m.group(2):>8s}  ({m.group(3)}%)")
    timing = open(os.path.join(d, "timing.txt")).read()
    m = re.search(r"WNS\(ns\)\s+TNS\(ns\).*?\n[-\s]+\n\s*([-\d.]+)\s+([-\d.]+)", timing)
    if m:
        print(f"  worst negative slack {m.group(1)} ns (100 MHz core / 25.2 MHz pixel)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
