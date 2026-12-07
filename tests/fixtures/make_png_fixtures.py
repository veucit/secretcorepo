"""Writes PNG test fixtures for tests/Easy.spec.luau (PngDecoder). Standard library only.

Pixel formula (must match the spec):
  r = (x*17 + y*3) % 256, g = (x*5 + y*29) % 256, b = (x*y) % 256, a = (x + y*7) % 256
Row y uses PNG filter y % 5, so every filter type is exercised.
Run: python3 tests/fixtures/make_png_fixtures.py
"""
import os
import struct
import zlib

HERE = os.path.dirname(os.path.abspath(__file__))


def px(x, y):
    return ((x * 17 + y * 3) % 256, (x * 5 + y * 29) % 256, (x * y) % 256, (x + y * 7) % 256)


def chunk(kind, data):
    c = struct.pack(">I", len(data)) + kind + data
    return c + struct.pack(">I", zlib.crc32(kind + data) & 0xFFFFFFFF)


def paeth(a, b, c):
    p = a + b - c
    pa, pb, pc = abs(p - a), abs(p - b), abs(p - c)
    if pa <= pb and pa <= pc:
        return a
    if pb <= pc:
        return b
    return c


def filter_rows(rows, bpp):
    out = b""
    prev = bytes(len(rows[0]))
    for y, row in enumerate(rows):
        f = y % 5
        enc = bytearray()
        for i, v in enumerate(row):
            a = row[i - bpp] if i >= bpp else 0
            b = prev[i]
            c = prev[i - bpp] if i >= bpp else 0
            pred = [0, a, b, (a + b) // 2, paeth(a, b, c)][f]
            enc.append((v - pred) % 256)
        out += bytes([f]) + bytes(enc)
        prev = row
    return out


def write(name, w, h, depth, ctype, rows, bpp, level=6, plte=None, trns=None):
    raw = filter_rows(rows, bpp)
    ihdr = struct.pack(">IIBBBBB", w, h, depth, ctype, 0, 0, 0)
    data = b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", ihdr)
    if plte:
        data += chunk(b"PLTE", plte)
    if trns:
        data += chunk(b"tRNS", trns)
    z = zlib.compress(raw, level)
    # split IDAT in two to test concatenation
    half = len(z) // 2
    data += chunk(b"IDAT", z[:half]) + chunk(b"IDAT", z[half:]) + chunk(b"IEND", b"")
    with open(os.path.join(HERE, name), "wb") as f:
        f.write(data)


def rgba_rows(w, h, channels, depth=8):
    rows = []
    for y in range(h):
        r = bytearray()
        for x in range(w):
            p = px(x, y)
            if channels == 1:
                vals = [p[0]]
            elif channels == 2:
                vals = [p[0], p[3]]
            elif channels == 3:
                vals = list(p[:3])
            else:
                vals = list(p)
            for v in vals:
                if depth == 16:
                    r += struct.pack(">H", v * 257)
                else:
                    r.append(v)
        rows.append(bytes(r))
    return rows


write("rgba8_stored.png", 13, 7, 8, 6, rgba_rows(13, 7, 4), 4, level=0)
write("rgba8_fast.png", 13, 7, 8, 6, rgba_rows(13, 7, 4), 4, level=1)
write("rgba8_big.png", 300, 200, 8, 6, rgba_rows(300, 200, 4), 4, level=9)
write("rgb8.png", 31, 9, 8, 2, rgba_rows(31, 9, 3), 3)
write("grey8.png", 17, 5, 8, 0, rgba_rows(17, 5, 1), 1)
write("greyalpha8.png", 17, 5, 8, 4, rgba_rows(17, 5, 2), 2)
write("rgba16.png", 9, 6, 16, 6, rgba_rows(9, 6, 4, 16), 8)

# Palette, 2-bit: index = (x + y) % 4, last entry transparent
pal = bytes([10, 20, 30, 200, 100, 50, 0, 255, 0, 255, 255, 255])
rows = []
for y in range(6):
    bits = 0
    r = bytearray()
    acc, n = 0, 0
    for x in range(11):
        acc = (acc << 2) | ((x + y) % 4)
        n += 1
        if n == 4:
            r.append(acc)
            acc, n = 0, 0
    if n:
        r.append(acc << (2 * (4 - n)))
    rows.append(bytes(r))
write("palette2.png", 11, 6, 2, 3, rows, 1, plte=pal, trns=bytes([255, 255, 255, 0]))

# Interlaced header (refused)
ihdr = struct.pack(">IIBBBBB", 4, 4, 8, 6, 0, 0, 1)
with open(os.path.join(HERE, "interlaced.png"), "wb") as f:
    f.write(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", ihdr) + chunk(b"IDAT", zlib.compress(b"\0" * 80)) + chunk(b"IEND", b""))
print("fixtures written")

# Optional: real-encoder references (needs Pillow). The .rgba files are raw RGBA8 dumps.
try:
    import random
    from PIL import Image

    random.seed(7)
    im = Image.new("RGBA", (97, 61))
    for y in range(61):
        for x in range(97):
            im.putpixel((x, y), ((x * 3 + random.randint(0, 20)) % 256, (y * 4) % 256, random.randint(0, 255) if x % 7 == 0 else 128, 255 if y % 5 else 90))
    im.save(os.path.join(HERE, "pillow_rgba.png"), optimize=True)
    open(os.path.join(HERE, "pillow_rgba.rgba"), "wb").write(im.tobytes())
    pal = im.convert("RGB").quantize(16)
    pal.save(os.path.join(HERE, "pillow_palette.png"))
    open(os.path.join(HERE, "pillow_palette.rgba"), "wb").write(pal.convert("RGBA").tobytes())
    print("pillow fixtures written")
except ImportError:
    print("Pillow not installed; kept existing pillow_* fixtures")
