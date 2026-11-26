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


SCENE_FRAMES = {"basic": 2, "random": 2, "grid": 2, "ties": 2, "cube": 4, "overflow": 2}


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
RTL_GPU = [rel("rtl", "gpu", f) for f in ("tsr_divider.v", "tsr_setup.v", "tsr_raster.v",
                                          "tsr_cmdproc.v", "tsr_gpu.v")]


def iverilog(name, top, sources, defines=None, plusargs=None, timeout=1800):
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
    ok, _ = iverilog("raster", "tb_raster", RTL_COMMON + [rel("rtl", "gpu", "tsr_raster.v")] + tb("tb_raster.v"))
    return ok


SETUP_VECTORS = 4000


def t_setup():
    d = tools.mkdir("setup")
    tools.run([REF, "setupvec", "2026", str(SETUP_VECTORS), os.path.join(d, "setup_in.hex"),
               os.path.join(d, "setup_exp.hex")])
    ok, _ = iverilog("setup", "tb_setup", [rel("rtl", "gpu", "tsr_divider.v"), rel("rtl", "gpu", "tsr_setup.v")]
                     + tb("tb_setup.v"), defines={"NVEC": str(SETUP_VECTORS)})
    return ok


TESTS = {"model": t_model, "tmds": t_tmds, "video": t_video, "raster": t_raster, "setup": t_setup}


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
