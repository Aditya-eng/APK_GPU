"""Quick Gowin LUT count of one module (Yosys synth_gowin, flattened).

    python scripts/area.py <top> <files...>

Work files go to build/area/. Used to keep v2 blocks inside the 9K budget."""
import os
import re
import subprocess
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import tools  # noqa: E402

top, files = sys.argv[1], sys.argv[2:]
here = tools.mkdir("area")
files = [os.path.relpath(os.path.abspath(p), here) for p in files]
inc = os.path.relpath(os.path.join(tools.ROOT, "rtl", "common"), here).replace("\\", "/")
ys = os.path.join(here, f"s_{top}.ys")
with open(ys, "w") as f:
    f.write(f"read_verilog -sv -I{inc} " + " ".join(p.replace("\\", "/") for p in files) + "\n")
    f.write(f"synth_gowin -family gw1n -top {top}\n")
    f.write(f"tee -q -o stat_{top}.txt stat\n")
r = subprocess.run([tools.YOSYS, "-q", "-s", os.path.basename(ys)], cwd=here, capture_output=True, text=True,
                   env=tools.env())
if r.returncode:
    print(r.stdout[-2000:], r.stderr[-2000:])
    sys.exit(1)
t = open(os.path.join(here, f"stat_{top}.txt")).read()


def c(k):
    return sum(int(x) for x in re.findall(r"\s(\d+)\s+" + k + r"\s*\n", t))


lut = sum(c(f"LUT{i}") for i in range(1, 5))
alu = c("ALU")
mux = sum(c(f"MUX2_LUT{i}") for i in range(5, 9))
print(f"{top}: LUT+ALU {lut + alu}  LUT {lut}  ALU {alu}  MUX2 {mux}")
