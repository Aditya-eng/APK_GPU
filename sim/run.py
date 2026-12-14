"""Tessera regression runner.

    python sim/run.py              # run everything
    python sim/run.py model tmds   # run selected tests
    python sim/run.py --list

Every RTL test compares against the bit-exact C++ model (model/tsr_ref).
Artifacts land in build/<test>/ (PNG snapshots included for eyeballing).
"""
import os
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(os.path.dirname(HERE), "scripts"))
import img  # noqa: E402
import tools  # noqa: E402

ROOT = tools.ROOT
TB = os.path.join(HERE, "tb")
REF = os.path.join(tools.BUILD, "model", "tsr_ref" + tools.EXE)
SCENES = os.path.join(tools.BUILD, "scenes")


def rel(*p):
    return os.path.join(ROOT, *p)


# ----------------------------------------------------------------------------- model
def build_model():
    d = tools.mkdir("model")
    obj = os.path.join(d, "cube_scene.o")
    tools.run([tools.CC, "-O2", "-std=c99", "-Wall", "-Wextra", "-I" + rel("sw", "common"),
               "-I" + rel("sw", "fw", "demo"), "-c", rel("sw", "fw", "demo", "cube_scene.c"), "-o", obj])
    tools.run([tools.CXX, "-O2", "-std=c++20", "-Wall", "-Wextra", "-I" + rel("sw", "common"),
               "-o", REF, rel("model", "tsr_ref.cpp"), obj])


SCENE_FRAMES = {"basic": 2, "random": 2, "grid": 2, "ties": 2, "cube": 4, "mesh3d": 4, "overflow": 2}


def make_scene(name):
    os.makedirs(SCENES, exist_ok=True)
    hexf = os.path.join(SCENES, name + ".hex")
    tools.run([REF, "scene", name, str(SCENE_FRAMES[name]), hexf], quiet=True)
    out = tools.run([REF, "render", hexf, os.path.join(SCENES, name)], quiet=True).stdout.strip()
    return hexf, out


def t_model():
    build_model()
    r = tools.run([REF, "selftest"], check=False)
    print("    " + r.stdout.strip().replace("\n", "\n    "))
    if r.returncode != 0:
        return False
    for name in SCENE_FRAMES:
        _, info = make_scene(name)
        print(f"    scene {name:8s} {info}")
    img.save_png(os.path.join(SCENES, "cube_1.png"), *img.load(os.path.join(SCENES, "cube_1.ppm")))
    return True


# ----------------------------------------------------------------------------- RTL helpers
RTL_COMMON = [rel("rtl", "common", f) for f in ("tsr_ram_sdp.v", "tsr_sync.v")]
RTL_VIDEO = [rel("rtl", "video", f) for f in ("tsr_video_timing.v", "tsr_tmds_enc.v", "tsr_scanout.v")]
RTL_GPU = [rel("rtl", "gpu", f) for f in ("tsr_divider.v", "tsr_spu.v", "tsr_store.v", "tsr_raster.v",
                                          "tsr_cmdproc.v", "tsr_gpu.v")]


def spu_image(d):
    """Assemble the setup microcode into work directory d (the RTL loads ./spu_setup.hex)."""
    tools.run([sys.executable, rel("scripts", "spuasm.py"), rel("rtl", "gpu", "spu_setup.spu"),
               os.path.join(d, "spu_setup.hex")], quiet=True)


LAST_OUT = ""


def iverilog(name, top, sources, defines=None, plusargs=None, timeout=3600):
    d = tools.mkdir(name)
    vvp = os.path.join(d, top + ".vvp")
    cmd = [tools.IVERILOG, "-g2012", "-Wall", "-Wno-timescale", "-o", vvp, "-s", top,
           "-I" + rel("rtl", "common")]
    for k, v in (defines or {}).items():
        cmd.append(f"-D{k}={v}")
    tools.run(cmd + sources)
    t0 = time.time()
    r = tools.run([tools.VVP, "-n", vvp] + [f"+{p}" for p in (plusargs or [])], cwd=d,
                  check=False, timeout=timeout)
    out = r.stdout.strip()
    with open(os.path.join(d, "sim.log"), "w") as f:  # full transcript
        f.write(out + "\n")
    global LAST_OUT
    LAST_OUT = out
    lines = out.splitlines()
    for ln in lines[-12:]:
        print("    | " + ln)
    print(f"    ({time.time() - t0:.1f} s)")
    passed = r.returncode == 0 and any("PASS" in ln for ln in lines) and not any(
        "FAIL" in ln or "ERROR" in ln for ln in lines)
    return passed, d


def tb(*names):
    return [os.path.join(TB, n) for n in names]


def copy_into(d, src, dst_name):
    with open(src, "rb") as fi, open(os.path.join(d, dst_name), "wb") as fo:
        fo.write(fi.read())


def to_png(d, txt, png):
    p = os.path.join(d, txt)
    if os.path.exists(p):
        img.save_png(os.path.join(d, png), *img.load(p))


# ----------------------------------------------------------------------------- phase 2
def t_tmds():
    ok, _ = iverilog("tmds", "tb_tmds", [rel("rtl", "video", "tsr_tmds_enc.v")] + tb("tb_tmds.v"))
    return ok


def t_video():
    for s in ("basic", "cube"):
        make_scene(s)
    d = tools.mkdir("video")
    copy_into(d, os.path.join(SCENES, "basic_0.565.hex"), "img0.hex")
    copy_into(d, os.path.join(SCENES, "cube_1.565.hex"), "img1.hex")
    ok, d = iverilog("video", "tb_video", RTL_COMMON + RTL_VIDEO + tb("tb_dvi_capture.v", "tb_video.v"),
                     defines={"IMG0": '"img0.hex"', "IMG1": '"img1.hex"'})
    to_png(d, "frame_0.txt", "frame_0.png")
    to_png(d, "frame_1.txt", "frame_1.png")
    return ok


# ----------------------------------------------------------------------------- phase 4
RASTER_FRAMES = [("basic", 2), ("random", 2), ("grid", 2), ("ties", 2), ("cube", 4), ("overflow", 2)]


def t_raster():
    d = tools.mkdir("raster")
    lines = []
    for name, nfr in RASTER_FRAMES:
        make_scene(name)
        for k in range(nfr):
            copy_into(d, os.path.join(SCENES, f"{name}_{k}.rec.hex"), f"{name}_{k}.rec.hex")
            copy_into(d, os.path.join(SCENES, f"{name}_{k}.565.hex"), f"{name}_{k}.565.hex")
            lines.append(f"{name}_{k}.rec.hex {name}_{k}.565.hex")
    with open(os.path.join(d, "frames.txt"), "w") as f:
        f.write("\n".join(lines) + "\n")
    ok, _ = iverilog("raster", "tb_raster", RTL_COMMON + [rel("rtl", "gpu", "tsr_store.v"), rel("rtl", "gpu", "tsr_raster.v")]
                     + tb("tb_raster.v"))
    return ok


SETUP_VECTORS = 4000


def t_setup():
    d = tools.mkdir("setup")
    tools.run([REF, "setupvec", "2026", str(SETUP_VECTORS), os.path.join(d, "setup_in.hex"),
               os.path.join(d, "setup_exp.hex")])
    spu_image(d)
    ok, _ = iverilog("setup", "tb_setup", RTL_COMMON + [rel("rtl", "gpu", "tsr_divider.v"), rel("rtl", "gpu", "tsr_spu.v")]
                     + tb("tb_setup.v"), defines={"NVEC": str(SETUP_VECTORS)})
    return ok


# ----------------------------------------------------------------------------- phase 3a
def gpu_stream(d, scenes):
    """One command stream (plus DRAW data section) for the scenes, rendered by the model."""
    cmds = os.path.join(d, "cmds.hex")
    tools.run([REF, "scene", ",".join(scenes), "0", cmds], quiet=True)
    lines = [ln.strip() for ln in open(cmds) if ln.strip()]
    words = lines[:next((i for i, ln in enumerate(lines) if ln.startswith("@")), len(lines))]
    out = tools.run([REF, "render", cmds, os.path.join(d, "exp")], quiet=True).stdout
    nexp = int(out.split("frames=")[1].split()[0])
    fence = int(out.split("fence=")[1].split()[0], 16)
    return len(words), nexp, fence


def run_gpu(name, same_clk):
    d = tools.mkdir(name)
    nwords, nexp, fence = gpu_stream(d, ["basic", "cube", "mesh3d"])
    spu_image(d)
    defines = {"NWORDS": str(nwords), "NEXP": str(nexp), "EXP_FENCE": str(fence)}
    if same_clk:
        defines["SAME_CLK"] = "1"
    ok, d = iverilog(name, "tb_gpu", RTL_COMMON + RTL_VIDEO + RTL_GPU + tb("tb_dvi_capture.v", "tb_gpu.v"),
                     defines=defines)
    to_png(d, "frame_a.txt", "frame_a.png")
    to_png(d, "frame_last.txt", "frame_last.png")
    return ok


def t_gpu():
    return run_gpu("gpu", same_clk=False)


def t_gpu_sameclk():
    return run_gpu("gpu_sameclk", same_clk=True)


# ----------------------------------------------------------------------------- phase 3b
import mkfw  # noqa: E402

RTL_CPU = [rel("rtl", "cpu", "tsr_rv32_muldiv.v"), rel("rtl", "cpu", "tsr_rv32.v"),
           rel("rtl", "cpu", "tsr_rv32s.v")]


def run_cpu(name, has_m, serial=False):
    d = tools.mkdir(name)
    mkfw.build(d, "fw", [rel("sw", "tests", "cputest.c")], arch="rv32im" if has_m else "rv32i")
    host = os.path.join(d, "cputest_host" + tools.EXE)
    tools.run([tools.CC, "-O2", "-std=c99"] + ([] if has_m else ["-DSKIP_M"]) +
              ["-o", host, rel("sw", "tests", "cputest.c")])
    host_out = tools.run([host], quiet=True, check=False).stdout

    def results(text):  # the per-section line and the final checksum line
        lines = [ln.strip().lstrip("| ").strip() for ln in text.splitlines()]
        return [ln for ln in lines if ln.startswith("alu=") or ln.startswith("CHK")]

    expect = results(host_out)
    defines = {"HAS_M": "1" if has_m else "0"}
    if serial:
        defines["SERIAL"] = "1"
    ok, d = iverilog(name, "tb_cpu", RTL_CPU + tb("tb_cpu.v"), defines=defines)
    got = results(LAST_OUT)
    print(f"    host: {' | '.join(expect)}")
    print(f"    rtl:  {' | '.join(got)}")
    return ok and len(expect) == 2 and got == expect


def t_cpu():
    return run_cpu("cpu", True)


def t_cpu_i():
    return run_cpu("cpu_i", False)


def t_cpu_s():  # bit-serial RV32I core (tsr_rv32s)
    return run_cpu("cpu_s", False, serial=True)


RTL_SOC = [rel("rtl", "common", "tsr_ram_dp.v"), rel("rtl", "soc", "tsr_uart_tx.v"),
           rel("rtl", "soc", "tsr_soc.v")]
DEMO_SOURCES = [rel("sw", "fw", "demo", "main.c"), rel("sw", "fw", "demo", "cube_scene.c"),
                rel("sw", "common", "tsr_ring.c")]


def run_soc(name, serial):
    d = tools.mkdir(name)
    mkfw.build(d, "fw", DEMO_SOURCES, stack_top="0x1800", arch="rv32i")  # 9K config: HAS_M = 0
    spu_image(d)
    nexp = 4
    tools.run([REF, "scene", "cubeseq", str(nexp), os.path.join(d, "cmds.hex")], quiet=True)
    tools.run([REF, "render", os.path.join(d, "cmds.hex"), os.path.join(d, "exp")], quiet=True)
    ok, d = iverilog(name, "tb_soc", RTL_COMMON + RTL_VIDEO + RTL_GPU + RTL_CPU + RTL_SOC
                     + tb("tb_dvi_capture.v", "tb_soc.v"),
                     defines={"NEXP": str(nexp), "CPU_SERIAL": "1" if serial else "0"})
    for ln in open(os.path.join(d, "sim.log")).read().splitlines():
        if "cpu: frame" in ln and int(ln.split("frame")[1].split()[0]) <= 3:
            print("    " + ln.strip())
    to_png(d, "soc_frame.txt", "soc_frame.png")
    return ok


def t_soc():
    return run_soc("soc", serial=False)


def t_soc_s():  # 9K configuration: bit-serial host CPU
    return run_soc("soc_s", serial=True)


TESTS = {"model": t_model, "tmds": t_tmds, "video": t_video, "raster": t_raster, "setup": t_setup,
         "gpu": t_gpu, "gpu_sameclk": t_gpu_sameclk, "cpu": t_cpu, "cpu_i": t_cpu_i, "cpu_s": t_cpu_s, "soc": t_soc,
         "soc_s": t_soc_s}


def main(argv):
    if "--list" in argv:
        print(" ".join(TESTS))
        return 0
    names = [a for a in argv if not a.startswith("-")] or list(TESTS)
    if names != ["model"] and "model" not in names and not os.path.exists(REF):
        names.insert(0, "model")
    results = {}
    for n in names:
        print(f"== {n}")
        t0 = time.time()
        try:
            results[n] = bool(TESTS[n]())
        except SystemExit as e:
            print(f"    error: {e}")
            results[n] = False
        print(f"   {'PASS' if results[n] else 'FAIL'}  {n}  ({time.time() - t0:.1f} s)")
    print("\nsummary: " + ", ".join(f"{n}={'PASS' if ok else 'FAIL'}" for n, ok in results.items()))
    return 0 if all(results.values()) else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
