"""Per-module resource breakdown of the Tang Nano 9K design (Yosys, unflattened).

    python syn/tangnano9k/breakdown.py

Synthesises each module hierarchy separately with synth_gowin -noflatten and
prints LUT / ALU / DFF / mux counts per module, largest first. Numbers are a
little higher than the flattened build (no cross-module optimisation), but
they show where the LUTs go.
"""
import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(os.path.dirname(os.path.dirname(HERE)), "scripts"))
sys.path.insert(0, HERE)
import build  # noqa: E402
import mkfw  # noqa: E402
import tools  # noqa: E402


def main():
    d = tools.mkdir("tangnano9k_breakdown")
    root = tools.ROOT
    mkfw.build(d, "fw", [os.path.join(root, f) for f in build.FW], stack_top="0x1800",
               arch="rv32i", quiet=True)
    tools.run([sys.executable, os.path.join(root, "scripts", "spuasm.py"),
               os.path.join(root, "rtl", "gpu", "spu_setup.spu"), os.path.join(d, "spu_setup.hex")], quiet=True)

    def rel(p):
        return os.path.relpath(os.path.join(root, p), d).replace("\\", "/")

    with open(os.path.join(d, "synth.ys"), "w") as f:
        f.write(f"read_verilog -sv -I{rel('rtl/common')} " + " ".join(rel(p) for p in build.RTL) + "\n")
        f.write("synth_gowin -family gw1n -noflatten -top tangnano9k_top\n")
        f.write("tee -q -o modstat.txt stat\n")
    tools.run([tools.YOSYS, "-q", "-l", "yosys.log", "-s", "synth.ys"], cwd=d, timeout=3600)
    txt = open(os.path.join(d, "modstat.txt")).read()
    rows = []
    for block in re.split(r"\n=== ", txt):
        m = re.match(r"(\S+) ===", block)
        if not m:
            continue
        name = re.sub(r"^\$paramod\$[0-9a-f]+\\", "", m.group(1)).replace("$paramod\\", "")

        def cnt(t):
            r = re.search(r"\s(\d+)\s+" + t + r"\s*\n", block)
            return int(r.group(1)) if r else 0

        lut = sum(cnt(f"LUT{i}") for i in range(1, 5))
        alu = cnt("ALU")
        dff = sum(cnt(x) for x in ("DFF", "DFFE", "DFFR", "DFFRE", "DFFS", "DFFSE",
                                    "DFFC", "DFFCE", "DFFP", "DFFPE"))
        mux = sum(cnt(f"MUX2_LUT{i}") for i in range(5, 9))
        if lut + alu > 0:
            rows.append((lut + alu, name, lut, alu, dff, mux))
    print(f"{'module':34s} {'LUT+ALU':>8s} {'LUT':>6s} {'ALU':>6s} {'DFF':>6s} {'MUX2':>6s}")
    for total, name, lut, alu, dff, mux in sorted(rows, reverse=True):
        print(f"{name[:34]:34s} {total:8d} {lut:6d} {alu:6d} {dff:6d} {mux:6d}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
