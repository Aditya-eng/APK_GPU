"""Central tool locations. Override with environment variables if your install differs.

TSR_OSS_CAD   OSS CAD Suite root     (default C:\\oss-cad-suite)
TSR_CXX       host C++ compiler      (default: g++ on PATH, else MSYS2 mingw64)
TSR_RV_PREFIX RISC-V GCC prefix      (default: AMD Vitis 2026.1 riscv64-unknown-elf-)
"""
import os
import shutil
import subprocess
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BUILD = os.path.join(ROOT, "build")

OSS = os.environ.get("TSR_OSS_CAD", r"C:\oss-cad-suite")
EXE = ".exe" if os.name == "nt" else ""


def oss(name):
    p = os.path.join(OSS, "bin", name + EXE)
    return p if os.path.exists(p) else (shutil.which(name) or name)


IVERILOG = oss("iverilog")
VVP = oss("vvp")
YOSYS = oss("yosys")
NEXTPNR = oss("nextpnr-himbaechel")
GOWIN_PACK = oss("gowin_pack")
OPENFPGALOADER = oss("openFPGALoader")

CXX = os.environ.get("TSR_CXX") or shutil.which("g++") or r"C:\msys64\mingw64\bin\g++.exe"
CC = os.environ.get("TSR_CC") or shutil.which("gcc") or os.path.join(os.path.dirname(CXX), "gcc" + EXE)
RV_PREFIX = os.environ.get(
    "TSR_RV_PREFIX", r"C:\AMDDesignTools\2026.1\gnu\riscv\nt\bin\riscv64-unknown-elf-")
RV_ARCH = ["-march=rv32im", "-mabi=ilp32"]


def env():
    """Environment for OSS CAD Suite tools (their DLLs live in bin/ and lib/)."""
    e = dict(os.environ)
    extra = [os.path.join(OSS, "bin"), os.path.join(OSS, "lib")]
    e["PATH"] = os.pathsep.join(extra + [e.get("PATH", "")])
    return e


def run(cmd, cwd=None, check=True, quiet=False, timeout=None):
    """Run a command (list), return CompletedProcess with text output."""
    if not quiet:
        shown = " ".join(os.path.basename(c) if i == 0 else c for i, c in enumerate(cmd))
        print("  $ " + shown.replace(ROOT + os.sep, "").replace(ROOT, "."))
    p = subprocess.run(cmd, cwd=cwd, env=env(), capture_output=True, text=True,
                       timeout=timeout)
    if check and p.returncode != 0:
        sys.stdout.write(p.stdout[-4000:])
        sys.stderr.write(p.stderr[-4000:])
        raise SystemExit(f"command failed ({p.returncode}): {cmd[0]}")
    return p


def mkdir(*parts):
    d = os.path.join(BUILD, *parts)
    os.makedirs(d, exist_ok=True)
    return d
