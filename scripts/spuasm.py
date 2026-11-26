"""Assembler for the Tessera Setup Processing Unit (SPU).

    python scripts/spuasm.py <source.spu> <image.hex>

The image is 512 x 36-bit words: registers r0..r31 (initial value 0) followed
by microcode from address 32 (the entry point). See rtl/gpu/tsr_spu.v for the
datapath and docs/architecture.md for the ISA.

Instruction word: [35:31] op  [30:26] d  [25:21] a  [20:16] b  [15:0] imm

Source syntax (one instruction per line, ';' comments):
    .reg  name number            register alias
    .macro name arg...  /  .endm  text macro; \\arg is substituted, and
                                  {expr} is evaluated after substitution
    label:
    add d, a, b      sub d, a, b      addi d, a, imm   min d, a, b   max d, a, b
    sra4 d, a        sll4 d, a        unpk d, a, FIELD tlb d, bx, by mova d
    mset|madd|msub A, B [, <<17 | <<34]   A: reg | q0 | q1 | q2   B: reg | #const
    out idx, FMT [, a, b]   FMT: acc p00 q hdr xr bp zero
    div a, b         brz a, L    brneg a, L    brpos a, L   brbc a, bit, L
    jmp L            accept      reject
"""
import re
import sys

OPS = {"nop": 0, "add": 1, "sub": 2, "addi": 3, "min": 4, "max": 5, "sra4": 6, "sll4": 7,
       "unpk": 8, "tlb": 9, "mova": 10, "mac": 11, "out": 12, "div": 13, "brz": 14,
       "brneg": 15, "brpos": 16, "brbc": 17, "jmp": 18, "accept": 19, "reject": 20}
FIELDS = {"xlo": 0, "yhi": 1, "zhi": 2, "r8": 3, "g8": 4, "b8": 5, "lo12": 6, "hi12": 7}
FORMATS = {"acc": 0, "p00": 1, "q": 2, "hdr": 3, "xr": 4, "bp": 5, "zero": 6}
MAC_MODES = {"mset": 0, "madd": 1, "msub": 2}
QSEL = {"q0": 1, "q1": 2, "q2": 3}
ENTRY = 32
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

    regs, labels, prog = {"zero": 31}, {}, []
    pc = ENTRY
    for no, text in lines:  # pass 1: aliases, labels
        if text.startswith(".reg"):
            _, name, num = text.split()
            regs[name] = int(num)
            continue
        while ":" in text and re.match(r"^[A-Za-z_]\w*:", text):
            lab, text = text.split(":", 1)
            labels[lab.strip()] = pc
            text = text.strip()
        if text:
            prog.append((no, text, pc))
            pc += 1
    if pc > DEPTH:
        raise AsmError(f"microcode too long ({pc - ENTRY} words)")

    def reg(no, t):
        t = t.strip()
        if t in regs:
            return regs[t]
        m = re.fullmatch(r"r(\d+)", t)
        if m and int(m.group(1)) < 32:
            return int(m.group(1))
        raise AsmError(f"line {no}: unknown register '{t}'")

    def target(no, t):
        if t.strip() not in labels:
            raise AsmError(f"line {no}: unknown label '{t}'")
        return labels[t.strip()]

    words = []
    for no, text, addr in prog:  # pass 2: encode
        mn, _, rest = text.partition(" ")
        args = [a.strip() for a in rest.split(",")] if rest.strip() else []
        d = a = b = imm = 0
        if mn in ("add", "sub", "min", "max", "tlb"):
            d, a, b = reg(no, args[0]), reg(no, args[1]), reg(no, args[2])
        elif mn == "addi":
            d, a, imm = reg(no, args[0]), reg(no, args[1]), int(args[2], 0) & 0xFFFF
        elif mn in ("sra4", "sll4"):
            d, a = reg(no, args[0]), reg(no, args[1])
        elif mn == "unpk":
            d, a, imm = reg(no, args[0]), reg(no, args[1]), FIELDS[args[2]]
        elif mn == "mova":
            d = reg(no, args[0])
        elif mn in MAC_MODES:
            asel = QSEL.get(args[0], 0)
            if not asel:
                a = reg(no, args[0])
            imm = asel | (MAC_MODES[mn] << 6)
            if args[1].startswith("#"):
                c = int(args[1][1:], 0)
                if not 0 <= c < 256:
                    raise AsmError(f"line {no}: MAC constant out of range")
                imm |= 4 | (c << 8)
            else:
                b = reg(no, args[1])
            if len(args) > 2:
                imm |= {"<<17": 1, "<<34": 2}[args[2]] << 4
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
            a, imm = reg(no, args[0]), target(no, args[2]) | (int(args[1], 0) << 11)
        elif mn == "jmp":
            imm = target(no, args[0])
        elif mn not in ("accept", "reject", "nop"):
            raise AsmError(f"line {no}: unknown instruction '{mn}'")
        words.append((addr, (OPS[mn] << 31) | (d << 26) | (a << 21) | (b << 16) | imm))
    image = [0] * DEPTH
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
