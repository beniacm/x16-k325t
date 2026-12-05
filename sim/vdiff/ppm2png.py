#!/usr/bin/env python3
"""Convert the P6 PPM frames written by vdiff (800 x 525, blanking included) to PNG."""
import struct, sys, zlib
for fn in sys.argv[1:]:
    data = open(fn, "rb").read()
    hdr, _, px = data.partition(b"\n")
    _, w, h, _ = hdr.split()
    w, h = int(w), int(h)
    raw = b"".join(b"\x00" + px[y * w * 3:(y + 1) * w * 3] for y in range(h))
    def chunk(t, d): return struct.pack(">I", len(d)) + t + d + struct.pack(">I", zlib.crc32(t + d) & 0xffffffff)
    png = b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0)) + \
          chunk(b"IDAT", zlib.compress(raw, 6)) + chunk(b"IEND", b"")
    open(fn[:-4] + ".png", "wb").write(png)
