#!/usr/bin/env python3
"""Builds assets/fonts/font.png (128x64 RGBA, 16x8 cells of 8x8). Pure standard library.

The base shapes are the common 5x7 column-major terminal font (public domain), emboldened by one pixel to 6 columns
so single-pixel vertical strokes survive a CRT. Cells 0..95 are ASCII 32..127; cells 96.. are the extra glyphs listed
in core/render.lua.
"""
import os
import struct
import zlib

# five column bytes per character, bit 0 = top row; ASCII 32..126
ASCII = """
0000000000 00005F0000 0007000700 147F147F14 242A7F2A12 2313086462 3649552250 0005030000
001C224100 0041221C00 14083E0814 08083E0808 0050300000 0808080808 0060600000 2010080402
3E5149453E 00427F4000 4261514946 2141454B31 1814127F10 2745454539 3C4A494930 0171090503
3649494936 064949291E 0036360000 0056360000 0814224100 1414141414 0041221408 0201510906
324979413E 7E1111117E 7F49494936 3E41414122 7F4141221C 7F49494941 7F09090901 3E4149497A
7F0808087F 00417F4100 2040413F01 7F08142241 7F40404040 7F020C027F 7F0408107F 3E4141413E
7F09090906 3E4151215E 7F09192946 4649494931 01017F0101 3F4040403F 1F2040201F 3F4038403F
6314081463 0708700807 6151494543 007F414100 0204081020 0041417F00 0402010204 4040404040
0001020400 2054545478 7F48444438 3844444420 384444487F 3854545418 087E090102 0C5252523E
7F08040478 00447D4000 2040443D00 7F10284400 00417F4000 7C04180478 7C08040478 3844444438
7C14141408 081414187C 7C08040408 4854545420 043F444020 3C4040207C 1C2040201C 3C4030403C
4428102844 0C5050503C 4464544C44 0008364100 00007F0000 0041360800 0804080804
""".split()

EXTRA = [
    "3854565519",  # e acute
    "2629792926",  # female
    "30484A0507",  # male
    "2214081422",  # multiply
    "1020100804",  # check
    "10181C1810",  # up triangle
    "040C1C0C04",  # down triangle
    "007F3E1C08",  # right triangle
    "081C3E7F00",  # left triangle
    "001C1C1C00",  # bullet
    "7F7F7F7F7F",  # solid
    "14181E1814",  # star
]

# hand-drawn six-column shapes for the letters that turn into blobs when emboldened
WIDE = {
    "m": "7C04787804 78", "w": "3C40383840 3C", "M": "7F020C0C02 7F", "W": "3F40383840 3F",
}
SOLID_CELL = 108  # a fully lit cell, stretched to draw map rectangles through sprite batches


def main():
    here = os.path.dirname(os.path.abspath(__file__))
    out = os.path.join(here, "..", "assets", "fonts", "font.png")
    assert len(ASCII) == 95, len(ASCII)
    cells = ASCII + ["0000000000"] + EXTRA
    w, h = 128, 64
    px = bytearray(w * h * 4)
    for i, hexcols in enumerate(cells):
        cols = list(bytes.fromhex(hexcols))
        assert len(cols) == 5, (i, hexcols)
        bold = [0] * 6
        for c in range(5):
            bold[c] |= cols[c]
            bold[c + 1] |= cols[c]
        if i < 95 and chr(32 + i) in WIDE:
            bold = list(bytes.fromhex(WIDE[chr(32 + i)]))
        cx, cy = (i % 16) * 8, (i // 16) * 8
        for x in range(6):
            for y in range(8):
                if bold[x] >> y & 1:
                    o = ((cy + y) * w + cx + x) * 4
                    px[o:o + 4] = b"\xff\xff\xff\xff"
    for y in range(8):
        o = ((SOLID_CELL // 16 * 8 + y) * w + SOLID_CELL % 16 * 8) * 4
        px[o:o + 32] = b"\xff" * 32
    raw = b"".join(b"\x00" + bytes(px[y * w * 4:(y + 1) * w * 4]) for y in range(h))

    def chunk(tag, data):
        return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", zlib.crc32(tag + data) & 0xFFFFFFFF)

    png = (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 6, 0, 0, 0))
           + chunk(b"IDAT", zlib.compress(raw, 9)) + chunk(b"IEND", b""))
    os.makedirs(os.path.dirname(out), exist_ok=True)
    with open(out, "wb") as f:
        f.write(png)
    print("wrote %s (%d bytes, %d glyphs)" % (os.path.normpath(out), len(png), len(cells)))


if __name__ == "__main__":
    main()
