"""Dev helper: crude text extraction from a FlateDecode-only PDF (used for the PS2 icon format spec).
Usage: python -I pdf_text.py in.pdf out.txt"""
import re
import sys
import zlib

data = open(sys.argv[1], "rb").read()
streams = []
for m in re.finditer(rb"stream\r?\n", data):
    start = m.end()
    end = data.find(b"endstream", start)
    try:
        streams.append(zlib.decompress(data[start:end]))
    except Exception:
        pass


def pdf_strings(buf):
    """Yield the text of every (...) string, honouring escapes and nested parentheses."""
    out, depth, cur, i = [], 0, bytearray(), 0
    while i < len(buf):
        c = buf[i]
        if depth == 0:
            if c == 0x28:  # (
                depth = 1
                cur = bytearray()
            elif c in (0x54,) and buf[i:i + 2] in (b"T*", b"Td", b"TD"):
                out.append(b"\n")
            elif buf[i:i + 2] == b"ET":
                out.append(b"\n")
        else:
            if c == 0x5C and i + 1 < len(buf):  # backslash
                n = buf[i + 1]
                cur.append({0x6E: 10, 0x72: 13, 0x74: 9}.get(n, n))
                i += 1
            elif c == 0x28:
                depth += 1
                cur.append(c)
            elif c == 0x29:
                depth -= 1
                if depth == 0:
                    out.append(bytes(cur))
                else:
                    cur.append(c)
            else:
                cur.append(c)
        i += 1
    return out


text = b"".join(b"".join(pdf_strings(s)) + b"\n----\n" for s in streams)
open(sys.argv[2], "wb").write(text)
print(len(streams), "streams,", len(text), "bytes of text")
