"""Image helpers: PPM / RTL text dumps -> PNG, and pixel-exact comparison.

RTL testbenches dump frames as text: first line "W H", then one "RRGGBB" hex
value per pixel in raster order.

    python scripts/img.py png  <in.ppm|in.txt> <out.png>
    python scripts/img.py cmp  <a> <b>  [--diff out.png]
"""
import struct
import sys
import zlib


def load(path):
    """Return (w, h, bytearray RGB888)."""
    with open(path, "rb") as f:
        data = f.read()
    if data[:2] == b"P6":
        parts = []
        i = 2
        while len(parts) < 3:
            while data[i:i + 1].isspace():
                i += 1
            j = i
            while not data[j:j + 1].isspace():
                j += 1
            parts.append(int(data[i:j]))
            i = j
        w, h, _ = parts
        return w, h, bytearray(data[i + 1:i + 1 + w * h * 3])
    lines = data.decode().split()
    w, h = int(lines[0]), int(lines[1])
    px = bytearray()
    for tok in lines[2:2 + w * h]:
        v = int(tok, 16)
        px += bytes(((v >> 16) & 255, (v >> 8) & 255, v & 255))
    if len(px) != w * h * 3:
        raise ValueError(f"{path}: expected {w*h} pixels, got {len(px)//3}")
    return w, h, px


def upscale(w, h, px, s):
    out = bytearray()
    for y in range(h * s):
        row = px[(y // s) * w * 3:((y // s) + 1) * w * 3]
        line = bytearray()
        for x in range(w):
            line += row[x * 3:x * 3 + 3] * s
        out += line
    return w * s, h * s, out


def save_png(path, w, h, px):
    raw = b"".join(b"\x00" + bytes(px[y * w * 3:(y + 1) * w * 3]) for y in range(h))

    def chunk(tag, body):
        c = struct.pack(">I", len(body)) + tag + body
        return c + struct.pack(">I", zlib.crc32(tag + body) & 0xFFFFFFFF)

    with open(path, "wb") as f:
        f.write(b"\x89PNG\r\n\x1a\n")
        f.write(chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0)))
        f.write(chunk(b"IDAT", zlib.compress(raw, 6)))
        f.write(chunk(b"IEND", b""))


def compare(a, b, diff_path=None):
    """Compare two images; the smaller is integer-upscaled if needed. Returns mismatches."""
    wa, ha, pa = load(a)
    wb, hb, pb = load(b)
    if (wa, ha) != (wb, hb):
        if wa > wb and wa % wb == 0 and wa // wb == ha // hb:
            wb, hb, pb = upscale(wb, hb, pb, wa // wb)
        elif wb > wa and wb % wa == 0 and wb // wa == hb // ha:
            wa, ha, pa = upscale(wa, ha, pa, wb // wa)
        else:
            raise ValueError(f"size mismatch {wa}x{ha} vs {wb}x{hb}")
    bad = 0
    first = None
    dpx = bytearray(len(pa))
    for i in range(0, len(pa), 3):
        if pa[i:i + 3] != pb[i:i + 3]:
            bad += 1
            if first is None:
                first = ((i // 3) % wa, (i // 3) // wa, pa[i:i + 3].hex(), pb[i:i + 3].hex())
            dpx[i:i + 3] = b"\xff\x00\xff"
        else:
            g = (pa[i] + pa[i + 1] + pa[i + 2]) // 6
            dpx[i:i + 3] = bytes((g, g, g))
    if diff_path and bad:
        save_png(diff_path, wa, ha, dpx)
    return bad, first


def main(argv):
    if len(argv) >= 3 and argv[0] == "png":
        save_png(argv[2], *load(argv[1]))
        return 0
    if len(argv) >= 3 and argv[0] == "cmp":
        diff = argv[argv.index("--diff") + 1] if "--diff" in argv else None
        bad, first = compare(argv[1], argv[2], diff)
        print(f"{bad} mismatching pixels" + (f", first at {first}" if first else ""))
        return 1 if bad else 0
    print(__doc__)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
