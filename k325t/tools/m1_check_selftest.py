#!/usr/bin/env python3
"""m1_check_selftest.py -- self-test of m1_check.py's frame criteria (doc/m1_capture_criteria.md).

Synthetic captures from the simulated frames (720x576, shifted, the capture chain's colour
matrix measured on the board, clipping, noise) and, if given, the real board captures:
  must PASS : synthetic reference; synthetic RESTORE frame with --restore; board m1.png
  must FAIL : black frame; uniform grey frame; synthetic RESTORE frame without --restore;
              synthetic reference with --restore; one mid-range palette colour wrong by 2 of 15
              levels (+34 on red, -34 on green); red and blue swapped; board m1_red.png without --restore;
              board m1_reset.png (black)
  board m1_red.png with --restore must PASS
Usage: m1_check_selftest.py <m1_frame.ppm> <m1_frame_restore.ppm> <workdir> [<board_m1 dir>]"""
import os, random, struct, subprocess, sys, zlib

def read_ppm(fn):
    d = open(fn, "rb").read()
    hdr, rest = d.split(b"\n", 1)
    _, w, h, _ = hdr.split()
    return int(w), int(h), bytearray(rest)

def write_png(fn, w, h, rgb):
    raw = b"".join(b"\x00" + bytes(rgb[y * w * 3:(y + 1) * w * 3]) for y in range(h))
    ch = lambda t, b: struct.pack(">I", len(b)) + t + b + struct.pack(">I", zlib.crc32(t + b) & 0xffffffff)
    open(fn, "wb").write(b"\x89PNG\r\n\x1a\n" + ch(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0))
                         + ch(b"IDAT", zlib.compress(raw, 6)) + ch(b"IEND", b""))

# colour matrix + offset measured on the board capture (coordinator's analysis, 2026-12-04)
CM = [[1.002, 0.114, 0.014], [-0.016, 1.172, -0.008], [0.015, 0.052, 1.03]]
CO = [-17, -17, -13]

def fake_capture(src, out, seed, recolour=None, swap_rb=False):
    w, h, d = src
    rnd = random.Random(seed)
    W, H, dx, dy = 720, 576, 2, -1
    cache = {}
    o = bytearray(W * H * 3)
    for y in range(H):
        sy = min(max(int((y - dy) * h / H), 0), h - 1)
        for x in range(W):
            sx = min(max(int((x - dx) * w / W), 0), w - 1)
            i = (sy * w + sx) * 3
            c = (d[i], d[i + 1], d[i + 2])
            if recolour and c == recolour[0]: c = recolour[1]
            if swap_rb: c = (c[2], c[1], c[0])
            if c not in cache:
                cache[c] = [sum(CM[k][j] * c[j] for j in range(3)) + CO[k] for k in range(3)]
            for k in range(3):
                o[(y * W + x) * 3 + k] = min(max(int(cache[c][k] + rnd.randint(-5, 5)), 0), 255)
    write_png(out, W, H, o)

def flat(out, v):
    write_png(out, 720, 576, bytearray([v]) * (720 * 576 * 3))

ref_ppm, red_ppm, wd = sys.argv[1:4]
board = sys.argv[4] if len(sys.argv) > 4 else None
here = os.path.dirname(os.path.abspath(__file__))
ref, red = read_ppm(ref_ppm), read_ppm(red_ppm)
J = lambda n: os.path.join(wd, n)
write_png(J("ref.png"), ref[0], ref[1], ref[2])
fake_capture(ref, J("cap_ref.png"), 1)
fake_capture(red, J("cap_red.png"), 2)
# a palette colour wrong by 2 of 15 levels (34 of 255): the most frequent colour whose channels
# are all mid-range (3..12 of 15), so the capture chain neither clips nor crushes it
from collections import Counter
cnt = Counter(tuple(ref[2][i:i + 3]) for i in range(0, len(ref[2]), 3))
c0 = max((c for c in cnt if all(51 <= v <= 204 for v in c)), key=lambda c: cnt[c])
c1 = (c0[0] + 34, c0[1], c0[2])
c2 = (c0[0], c0[1] - 34, c0[2])
fake_capture(ref, J("cap_palette_off.png"), 3, recolour=(c0, c1))
fake_capture(ref, J("cap_palette_off2.png"), 5, recolour=(c0, c2))
fake_capture(ref, J("cap_swap_rb.png"), 4, swap_rb=True)
flat(J("black.png"), 0)
flat(J("grey.png"), 128)

def chk(cap, restore=False):
    a = [sys.executable, "-I", os.path.join(here, "m1_check.py"), "frame", J("ref.png"), cap] + (["--restore"] if restore else [])
    r = subprocess.run(a, capture_output=True, text=True)
    return r.returncode == 0, r.stdout.strip().splitlines()

cases = [("synthetic reference", J("cap_ref.png"), False, True),
         ("synthetic RESTORE frame, --restore", J("cap_red.png"), True, True),
         ("synthetic RESTORE frame, plain", J("cap_red.png"), False, False),
         ("synthetic reference, --restore", J("cap_ref.png"), True, False),
         ("palette colour %s -> %s (+2 of 15 levels)" % (c0, c1), J("cap_palette_off.png"), False, False),
         ("palette colour %s -> %s (-2 of 15 levels)" % (c0, c2), J("cap_palette_off2.png"), False, False),
         ("red and blue swapped", J("cap_swap_rb.png"), False, False),
         ("black frame", J("black.png"), False, False),
         ("uniform grey frame", J("grey.png"), False, False)]
if board:
    cases += [("board m1.png", os.path.join(board, "m1.png"), False, True),
              ("board m1_red.png, plain", os.path.join(board, "m1_red.png"), False, False),
              ("board m1_red.png, --restore", os.path.join(board, "m1_red.png"), True, True),
              ("board m1_reset.png (black)", os.path.join(board, "m1_reset.png"), False, False)]
bad = 0
for name, cap, restore, want in cases:
    got, out = chk(cap, restore)
    why = "; ".join(l.strip()[6:] for l in out if l.strip().startswith("FAIL:"))
    print("%-58s %-4s (expected %-4s) %s %s" % (name, "PASS" if got else "FAIL", "PASS" if want else "FAIL",
                                              "ok" if got == want else "WRONG", why[:150]))
    bad += got != want
print("SELFTEST %s" % ("PASS" if not bad else "FAIL"))
sys.exit(1 if bad else 0)
