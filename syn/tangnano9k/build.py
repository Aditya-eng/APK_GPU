"""Tang Nano 9K bitstream, open-source flow:
firmware (RV32IM GCC) -> Yosys synth_gowin -> nextpnr-himbaechel -> gowin_pack.

    python syn/tangnano9k/build.py [--seed N] [--cpu serial|mc] [--out NAME] [--synth-only]

--cpu selects the host CPU: mc = multi-cycle tsr_rv32 (default; 18x less CPU
time per cube frame than v1), serial = bit-serial tsr_rv32s (about the same
placed area on the 9K, 8x slower). Output: build/<NAME, default tangnano9k>/tessera.fs plus yosys.log / nextpnr.log / report.json.
Program the board (SRAM, lost at power-off):
    openFPGALoader -b tangnano9k build/tangnano9k/tessera.fs
Program the on-board flash (persistent):
    openFPGALoader -b tangnano9k -f build/tangnano9k/tessera.fs
"""
import json
import shutil
import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(os.path.dirname(os.path.dirname(HERE)), "scripts"))
import mkfw  # noqa: E402
import tools  # noqa: E402

RTL = [
    "rtl/common/tsr_ram_sdp.v", "rtl/common/tsr_ram_dp.v", "rtl/common/tsr_sync.v",
    "rtl/video/tsr_video_timing.v", "rtl/video/tsr_tmds_enc.v", "rtl/video/tsr_scanout.v",
    "rtl/gpu/tsr_divider.v", "rtl/gpu/tsr_spu.v", "rtl/gpu/tsr_store.v", "rtl/gpu/tsr_raster.v",
    "rtl/gpu/tsr_cmdproc.v", "rtl/gpu/tsr_gpu.v",
    "rtl/cpu/tsr_rv32_muldiv.v", "rtl/cpu/tsr_rv32.v", "rtl/cpu/tsr_rv32s.v",
    "rtl/soc/tsr_uart_tx.v", "rtl/soc/tsr_soc.v",
    "rtl/platform/tangnano9k/tangnano9k_top.v",
]
CST = "rtl/platform/tangnano9k/tangnano9k.cst"
FW = ["sw/fw/demo/main.c", "sw/fw/demo/cube_scene.c", "sw/common/tsr_ring.c"]
DEVICE, FAMILY = "GW1NR-LV9QN88PC6/I5", "GW1N-9C"


def pack(d):
    """Run gowin_pack. Apicula 0.34.dev mis-indexes the input-register bypass fuses
    of a MULT18X18 whose B input is unregistered (it emits IRBY_IREG0BL_0, the
    fuse table has IRBY_IREG0BL_2 -- A uses +0/+1, B +2/+3, as its other DSP
    paths do). Yosys never absorbs input registers into Gowin DSPs, so both of
    Tessera's multipliers hit it. If the installed copy has the bug, pack with a
    patched copy under build/ (the installed toolchain is left untouched)."""
    site = os.path.join(tools.OSS, "lib", "python3.11", "site-packages", "apycula")
    text = open(os.path.join(site, "gowin_pack.py"), encoding="utf-8").read()
    buggy = [
        ("f'IRBY_IREG{pair_idx}{r}H_{pair_idx * 4 + 1}'", "f'IRBY_IREG{pair_idx}{r}H_{pair_idx * 4 + 1 + (2 if r == \"B\" else 0)}'"),
        ("f'IRNS_IREG{pair_idx}{r}H_{pair_idx * 4 + 1}'", "f'IRNS_IREG{pair_idx}{r}H_{pair_idx * 4 + 1 + (2 if r == \"B\" else 0)}'"),
        ("f'IRBY_IREG{pair_idx}{r}L_{pair_idx * 4}'", "f'IRBY_IREG{pair_idx}{r}L_{pair_idx * 4 + (2 if r == \"B\" else 0)}'"),
        ("f'IRNS_IREG{pair_idx}{r}L_{pair_idx * 4}'", "f'IRNS_IREG{pair_idx}{r}L_{pair_idx * 4 + (2 if r == \"B\" else 0)}'"),
    ]
    args = ["-d", FAMILY, "-o", "tessera.fs", "tessera_pnr.json"]
    if not all(text.count(old) == 1 for old, _ in buggy):
        tools.run([tools.GOWIN_PACK] + args, cwd=d)
        return
    dst = os.path.join(d, "apycula_patched", "apycula")
    shutil.copytree(site, dst, dirs_exist_ok=True, ignore=shutil.ignore_patterns("__pycache__"))
    for old, new in buggy:
        text = text.replace(old, new)
    with open(os.path.join(dst, "gowin_pack.py"), "w", encoding="utf-8", newline="\n") as f:
        f.write(text)
    print("    (using build/tangnano9k/apycula_patched: MULT18X18 B-input fuse index fix)")
    py = os.path.join(tools.OSS, "lib", "python3" + tools.EXE)
    code = ("import sys; sys.path.insert(0, 'apycula_patched'); from apycula.gowin_pack import main; "
            "sys.argv = ['gowin_pack'] + sys.argv[1:]; sys.exit(main())")
    tools.run([py, "-c", code] + args, cwd=d)


def main(argv):
    seed = argv[argv.index("--seed") + 1] if "--seed" in argv else "1"
    cpu = argv[argv.index("--cpu") + 1] if "--cpu" in argv else "mc"
    out = argv[argv.index("--out") + 1] if "--out" in argv else "tangnano9k"
    d = tools.mkdir(out)
    root = tools.ROOT

    def rel(p):  # paths relative to the build dir (tools choke on spaces in absolute paths)
        return os.path.relpath(os.path.join(root, p), d).replace("\\", "/")

    print("== firmware")
    mkfw.build(d, "fw", [os.path.join(root, f) for f in FW], stack_top="0x1800", arch="rv32i")

    tools.run([sys.executable, os.path.join(root, "scripts", "spuasm.py"),
               os.path.join(root, "rtl", "gpu", "spu_setup.spu"), os.path.join(d, "spu_setup.hex")])

    print("== yosys")
    with open(os.path.join(d, "synth.ys"), "w") as f:
        f.write(f"read_verilog -sv -DTSR_CPU_SERIAL={0 if cpu == 'mc' else 1} -I{rel('rtl/common')} "
                + " ".join(rel(p) for p in RTL) + "\n")
        # -family gw1n enables DSP mapping. Yosys puts OBUFs after the ELVDS_OBUF
        # outputs; nextpnr-himbaechel pairs them when both the P and N pins are
        # constrained (tangnano9k.cst). Ports with explicit IBUF/OBUF are left alone.
        f.write("synth_gowin -family gw1n -top tangnano9k_top -json tessera.json\n")
        f.write("tee -o synth_stat.txt stat\n")
    tools.run([tools.YOSYS, "-q", "-l", "yosys.log", "-s", "synth.ys"], cwd=d, timeout=3600)
    st = open(os.path.join(d, "synth_stat.txt")).read()

    def cells(k):
        return sum(int(x) for x in re.findall(r"\s(\d+)\s+" + k + r"\s*\n", st))
    lut, alu = sum(cells(f"LUT{i}") for i in range(1, 5)), cells("ALU")
    print(f"yosys: LUT {lut}  ALU {alu}  (v1 placed at LUT 5175 / ALU 1367)")
    if "--synth-only" in argv:
        return 0

    print("== nextpnr-himbaechel")
    r = tools.run([tools.NEXTPNR, "--json", "tessera.json", "--write", "tessera_pnr.json",
                   "--device", DEVICE, "--vopt", f"family={FAMILY}", "--vopt", f"cst={rel(CST)}",
                   "--freq", "25.2", "--seed", seed, "--report", "report.json", "-l", "nextpnr.log"],
                  cwd=d, check=False, timeout=3600)
    if r.returncode != 0:
        print(r.stdout[-3000:], r.stderr[-3000:])
        raise SystemExit(f"nextpnr failed (see build/{out}/nextpnr.log)")

    print("== gowin_pack")
    pack(d)

    # ---------------------------------------------------------------- summary
    rep = json.load(open(os.path.join(d, "report.json")))
    print("\nutilisation:")
    for k, v in sorted(rep.get("utilization", {}).items()):
        if v.get("used", 0):
            pct = f"({100.0 * v['used'] / v['available']:.0f}%)" if v.get("available") else ""
            print(f"  {k:12s} {v['used']:6d} / {v['available']:6d}  {pct}")
    print("timing:")
    for k, v in rep.get("fmax", {}).items():
        print(f"  {k:40s} achieved {v['achieved']:7.2f} MHz  (constraint {v['constraint']:.2f} MHz)")
    log = open(os.path.join(d, "nextpnr.log")).read()
    fails = re.findall(r"ERROR: Max frequency .*|FAIL.*", log)
    print(f"bitstream: build/{out}/tessera.fs" + ("  (TIMING FAILURES)" if fails else ""))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
