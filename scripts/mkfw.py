"""Build RV32IM firmware for the Tessera SoC and emit RAM init files.

    python scripts/mkfw.py <out_dir> <name> [--stack 0x1800] <sources...>

Produces <name>.elf, <name>.bin, <name>.hex (32-bit words) and
<name>_b0..b3.hex (byte lanes for the 4 x 8-bit RAMs, 2048 entries each).
"""
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import tools  # noqa: E402

RAM_BYTES = 8192


def build(out_dir, name, sources, stack_top=None, quiet=False, arch="rv32im"):
    """Paths are passed relative to the repo root: the Vitis GCC driver does not
    cope with spaces in absolute paths (e.g. a user name with a space)."""
    root = tools.ROOT
    out_dir = os.path.relpath(os.path.abspath(out_dir), root)
    os.makedirs(os.path.join(root, out_dir), exist_ok=True)
    srcs = [os.path.relpath(os.path.abspath(s), root) for s in sources]
    elf = os.path.join(out_dir, name + ".elf")
    binf = os.path.join(out_dir, name + ".bin")
    cmd = [tools.RV_PREFIX + "gcc" + tools.EXE, "-march=" + arch, "-mabi=ilp32"] + [
        "-Os", "-g0", "-ffreestanding", "-nostdlib", "-nostartfiles", "-fno-builtin",
        "-Wall", "-Wextra", "-ffunction-sections", "-fdata-sections",
        "-Isw/common", "-Isw/fw/demo", "-T", "sw/common/link.ld", "-Wl,--gc-sections",
        "-o", elf, "sw/common/crt0.S"]
    if stack_top is not None:
        cmd.append(f"-Wl,--defsym=__stack_top={stack_top}")
    cmd += srcs + ["-lgcc"]
    tools.run(cmd, cwd=root, quiet=quiet)
    tools.run([tools.RV_PREFIX + "objcopy" + tools.EXE, "-O", "binary", elf, binf], cwd=root, quiet=quiet)
    data = open(os.path.join(root, binf), "rb").read()
    used = len(data)
    if used > RAM_BYTES:
        raise SystemExit(f"firmware {name} is {used} bytes, RAM is {RAM_BYTES}")
    data = data + bytes(RAM_BYTES - used)
    words = [int.from_bytes(data[i:i + 4], "little") for i in range(0, RAM_BYTES, 4)]
    with open(os.path.join(root, out_dir, name + ".hex"), "w") as f:
        f.write("\n".join(f"{w:08x}" for w in words) + "\n")
    for lane in range(4):
        with open(os.path.join(root, out_dir, f"{name}_b{lane}.hex"), "w") as f:
            f.write("\n".join(f"{(w >> (8 * lane)) & 0xFF:02x}" for w in words) + "\n")
    if not quiet:
        print(f"    {name}: {used} bytes of {RAM_BYTES}")
    return used


if __name__ == "__main__":
    args = sys.argv[1:]
    stack = None
    if "--stack" in args:
        i = args.index("--stack")
        stack = args[i + 1]
        del args[i:i + 2]
    build(args[0], args[1], args[2:], stack)
