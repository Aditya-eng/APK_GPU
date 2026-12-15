"""Assembler for the Tessera Setup/Geometry Processing Unit (SPU v2).

    python scripts/spuasm.py <source.spu> <image.hex>

The image is 512 x 36-bit words: registers r0..r63 (initial value 0 unless set
with .const; r63 reads as zero) followed by microcode from address 64 (the
entry jump table), ending below the vertex cache at 384. See rtl/gpu/tsr_spu.v
for the datapath and docs/architecture.md for the ISA.

Instruction word: [35:31] op  [30:25] d  [24:19] a  [18:13] b  [12:0] imm

Source syntax (one instruction per line, ';' comments):
    .reg   name number           register alias
    .const reg value             initial register value (32-bit, sign-extended)
    .equ   name value            assembly-time constant for immediates
    .macro name arg...  /  .endm  text macro; \\arg is substituted, and
                                  {expr} is evaluated after substitution
    label:
    add d, a, b      sub d, a, b      addi d, a, imm   min d, a, b   max d, a, b
    sra4 d, a        sll4 d, a        unpk d, a, FIELD tlb d, bx, by
    mova d [, >>14]  movq d, >>20     (accumulator / quotient, arithmetic shift)
    pack d, a, b     d = {b[15:0], a[15:0]}
    ldx d, a, imm    d = RF[a + imm]  stx a, b, imm    RF[a + imm] = b
    mset|madd|msub A, B [, <<17 | <<34]   A: reg | q0 | q1 | q2   B: reg | #const (0..31)
    out idx, FMT [, a, b]   FMT: acc p00 q hdr xr bp zero
    div a, b         brz a, L    brneg a, L    brpos a, L   brbc a, bit, L   brov L
    jmp L            accept      reject
"""
import re
import sys

OPS = {"nop": 0, "add": 1, "sub": 2, "addi": 3, "min": 4, "max": 5, "sra4": 6, "sll4": 7,
       "unpk": 8, "tlb": 9, "mova": 10, "mac": 11, "out": 12, "div": 13, "brz": 14,
       "brneg": 15, "brpos": 16, "brbc": 17, "jmp": 18, "accept": 19, "reject": 20,
       "pack": 21, "ldx": 22, "stx": 23, "brov": 24}
FIELDS = {"xlo": 0, "yhi": 1, "zhi": 2, "r8": 3, "g8": 4, "b8": 5, "lo12": 6, "hi12": 7,
          "i0x2": 8, "i1x2": 9, "i2x2": 10}
FORMATS = {"acc": 0, "p00": 1, "q": 2, "hdr": 3, "xr": 4, "bp": 5, "zero": 6}
MAC_MODES = {"mset": 0, "madd": 1, "msub": 2}
QSEL = {"q0": 1, "q1": 2, "q2": 3}
NREGS = 64
ENTRY = 64
VCACHE = 384
DEPTH = 512


class AsmError(Exception):
    pass


def expand_macros(lines):
    macros, out, i = {}, [], 0
    while i < len(lines):
        no, text = lines[i]
        tok = text.split()
        if tok and tok[0] == ".macro":
            name, params, body = tok[1], tok[2:], []
            i += 1
            while i < len(lines) and lines[i][1].split()[:1] != [".endm"]:
                body.append(lines[i])
                i += 1
            macros[name] = (params, body)
            i += 1
            continue
        if tok and tok[0] in macros:
            params, body = macros[tok[0]]
            args = [a.strip() for a in text[len(tok[0]):].split(",") if a.strip()]
            if len(args) != len(params):
                raise AsmError(f"line {no}: macro {tok[0]} takes {len(params)} arguments")
            for bno, btext in body:
                for p, a in zip(params, args):
                    btext = btext.replace("\\" + p, a)
                btext = re.sub(r"\{([^}]*)\}", lambda m: str(eval(m.group(1), {})), btext)
                out.append((no, btext))
            i += 1
            continue
        out.append((no, text))
        i += 1
    return out


def assemble(src):
    raw = []
    for no, line in enumerate(src.splitlines(), 1):
        text = line.split(";")[0].strip()
        if text:
            raw.append((no, text))
    lines = expand_macros(raw)

    regs, labels, prog, equs, consts = {"zero": NREGS - 1}, {}, [], {"VCACHE": VCACHE}, {}
    pc = ENTRY
    for no, text in lines:  # pass 1: aliases, constants, labels
        if text.startswith(".reg"):
            _, name, num = text.split()
            regs[name] = int(num)
            continue
        if text.startswith(".equ"):
            _, name, val = text.split()
            equs[name] = int(val, 0)
            continue
        if text.startswith(".const"):
            _, name, val = text.split()
            consts[name] = (no, int(val, 0))
            continue
        while ":" in text and re.match(r"^[A-Za-z_]\w*:", text):
            lab, text = text.split(":", 1)
            labels[lab.strip()] = pc
            text = text.strip()
        if text:
            prog.append((no, text, pc))
            pc += 1
    if pc > VCACHE:
        raise AsmError(f"microcode too long ({pc - ENTRY} words, limit {VCACHE - ENTRY})")

    def reg(no, t):
        t = t.strip()
        if t in regs:
            return regs[t]
        m = re.fullmatch(r"r(\d+)", t)
        if m and int(m.group(1)) < NREGS:
            return int(m.group(1))
        raise AsmError(f"line {no}: unknown register '{t}'")

    def target(no, t):
        if t.strip() not in labels:
            raise AsmError(f"line {no}: unknown label '{t}'")
        return labels[t.strip()]

    def num(no, t, bits=13):
        t = t.strip()
        v = equs[t] if t in equs else int(eval(t, {}, dict(equs)))
        if not -(1 << (bits - 1)) <= v < (1 << (bits - 1)):
            raise AsmError(f"line {no}: immediate {v} out of range")
        return v & ((1 << bits) - 1)

    words = []
    for no, text, addr in prog:  # pass 2: encode
        mn, _, rest = text.partition(" ")
        args = [a.strip() for a in rest.split(",")] if rest.strip() else []
        d = a = b = imm = 0
        if mn in ("add", "sub", "min", "max", "tlb", "pack"):
            d, a, b = reg(no, args[0]), reg(no, args[1]), reg(no, args[2])
        elif mn in ("addi", "ldx"):
            d, a, imm = reg(no, args[0]), reg(no, args[1]), num(no, args[2])
        elif mn == "stx":
            a, b, imm = reg(no, args[0]), reg(no, args[1]), num(no, args[2])
        elif mn in ("sra4", "sll4"):
            d, a = reg(no, args[0]), reg(no, args[1])
        elif mn == "unpk":
            d, a, imm = reg(no, args[0]), reg(no, args[1]), FIELDS[args[2]]
        elif mn in ("mova", "movq"):  # mova d [, >>14]   movq d, >>20
            d = reg(no, args[0])
            sh = args[1] if len(args) > 1 else ""
            if (mn == "movq") != (sh == ">>20") or (mn == "mova" and sh not in ("", ">>14")):
                raise AsmError(f"line {no}: {mn} {sh}: use mova d [, >>14] or movq d, >>20")
            imm = 6 if mn == "movq" else (1 if sh else 0)
            mn = "mova"
        elif mn in MAC_MODES:
            asel = QSEL.get(args[0], 0)
            if not asel:
                a = reg(no, args[0])
            imm = asel | (MAC_MODES[mn] << 5)
            if args[1].startswith("#"):
                c = int(args[1][1:], 0)
                if not 0 <= c < 32:
                    raise AsmError(f"line {no}: MAC constant out of range")
                imm |= 4 | (c << 7)
            else:
                b = reg(no, args[1])
            if len(args) > 2:
                imm |= {"<<17": 1, "<<34": 2}[args[2]] << 3
            mn = "mac"
        elif mn == "out":
            idx, fmt = int(args[0], 0), FORMATS[args[1]]
            if not 0 <= idx < 20:
                raise AsmError(f"line {no}: record word index {idx}")
            imm = idx | (fmt << 5)
            if len(args) > 2:
                a, b = reg(no, args[2]), reg(no, args[3])
        elif mn == "div":
            a, b = reg(no, args[0]), reg(no, args[1])
        elif mn in ("brz", "brneg", "brpos"):
            a, imm = reg(no, args[0]), target(no, args[1])
        elif mn == "brbc":
            bit = int(args[1], 0)
            if not 0 <= bit < 8:
                raise AsmError(f"line {no}: brbc bit {bit}")
            a, imm = reg(no, args[0]), target(no, args[2]) | (bit << 9)
        elif mn in ("jmp", "brov"):
            imm = target(no, args[0])
        elif mn not in ("accept", "reject", "nop"):
            raise AsmError(f"line {no}: unknown instruction '{mn}'")
        words.append((addr, (OPS[mn] << 31) | (d << 25) | (a << 19) | (b << 13) | imm))
    image = [0] * DEPTH
    for name, (no, v) in consts.items():
        r = reg(no, name)
        if r == NREGS - 1:
            raise AsmError(f"line {no}: the zero register is not writable")
        image[r] = v & ((1 << 36) - 1) if v < 0 else v
    for addr, w in words:
        image[addr] = w
    return image, len(words)


def main(argv):
    if len(argv) != 2:
        print(__doc__)
        return 2
    image, n = assemble(open(argv[0]).read())
    with open(argv[1], "w") as f:
        f.write("\n".join(f"{w:09x}" for w in image) + "\n")
    print(f"spuasm: {n} microinstructions")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
