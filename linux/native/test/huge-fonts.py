"""font-stage.sh's huge font set: tiny TrueType fonts, each named in many languages, with no other tool than Python.

  python3 -I huge-fonts.py <dir> <fonts> <names per font>

Writes <fonts> files into <dir>, each with <names per font> distinct family names (name ID 1, one per Windows
language ID), so fontconfig lists fonts * names distinct family names: what makes WebKitGTK's Skia font manager spin
in its family name list (nv_fonts.py). Each font has two empty glyphs and maps "A"; a few hundred bytes a file.
"""
import os
import struct
import sys


def table_sum(b):
    b += b"\0" * (-len(b) % 4)
    return sum(struct.unpack(">%dI" % (len(b) // 4), b)) & 0xFFFFFFFF


LANGS = [0x0409] + [x for x in range(0x0401, 0x0500) if x != 0x0409] + list(range(0x0801, 0x0900))


def name_table(family, n):
    recs, data = [], b""

    def add(nid, lang, s):
        nonlocal data
        raw = s.encode("utf-16-be")
        recs.append((3, 1, lang, nid, len(raw), len(data)))
        data += raw

    for i in range(n):  # 0x0409 English first, then other language IDs (fontconfig keeps each as a family name)
        add(1, LANGS[i], family if i == 0 else f"{family} L{i:03d}")
    add(2, 0x0409, "Regular")
    add(4, 0x0409, family + " Regular")
    add(6, 0x0409, family.replace(" ", "") + "-Regular")
    recs.sort(key=lambda r: (r[0], r[1], r[2], r[3]))
    head = struct.pack(">HHH", 0, len(recs), 6 + 12 * len(recs))
    return head + b"".join(struct.pack(">6H", *r) for r in recs) + data


def font(family, n):
    t = {}
    t[b"head"] = struct.pack(">IIIIHHqqhhhhHHhhh", 0x10000, 0x10000, 0, 0x5F0F3CF5, 0x000B, 1000, 0, 0,
                             0, -200, 1000, 800, 0, 8, 2, 0, 0)
    t[b"hhea"] = struct.pack(">IhhhHhhhhhhhhhhhH", 0x10000, 800, -200, 0, 1000, 0, 0, 1000, 1, 0, 0, 0, 0, 0, 0, 0, 2)
    t[b"maxp"] = struct.pack(">IHHHHHHHHHHHHHH", 0x10000, 2, 0, 0, 0, 0, 2, 0, 0, 0, 0, 0, 0, 0, 0)
    t[b"hmtx"] = struct.pack(">HhHh", 1000, 0, 1000, 0)
    t[b"loca"] = struct.pack(">HHH", 0, 0, 0)
    t[b"glyf"] = b""
    # cmap format 4: "A" (0x41) -> glyph 1, and the closing 0xFFFF segment.
    seg = struct.pack(">HHHHHHH", 4, 32, 0, 4, 4, 1, 0) + struct.pack(">HH", 0x41, 0xFFFF) + b"\0\0" + \
        struct.pack(">HH", 0x41, 0xFFFF) + struct.pack(">hh", 1 - 0x41, 1) + struct.pack(">HH", 0, 0)
    t[b"cmap"] = struct.pack(">HHHHI", 0, 1, 3, 1, 12) + seg
    t[b"name"] = name_table(family, n)
    t[b"post"] = struct.pack(">IIhhIIIII", 0x30000, 0, -100, 50, 0, 0, 0, 0, 0)
    t[b"OS/2"] = struct.pack(">HhHHhhhhhhhhhhh10sIIII4sHHHhhhHH", 1, 500, 400, 5, 0, 650, 700, 0, 140, 650, 700, 0,
                             480, 50, 250, b"\0" * 10, 1, 0, 0, 0, b"NONE", 0x40, 0x41, 0x41, 800, -200, 0,
                             1000, 200) + struct.pack(">II", 1, 0)
    tags = sorted(t)
    out = struct.pack(">IHHHH", 0x10000, len(tags), 128, 3, len(tags) * 16 - 128)
    off = 12 + 16 * len(tags)
    body = b""
    for tag in tags:
        b = t[tag]
        out += struct.pack(">4sIII", tag, table_sum(b), off + len(body), len(b))
        body += b + b"\0" * (-len(b) % 4)
    return out + body


def main():
    out, nf, nn = sys.argv[1], int(sys.argv[2]), min(int(sys.argv[3]), len(LANGS))
    os.makedirs(out, exist_ok=True)
    for f in range(nf):
        with open(os.path.join(out, f"huge{f:05d}.ttf"), "wb") as fh:
            fh.write(font(f"Huge {f:05d}", nn))


if __name__ == "__main__":
    main()
