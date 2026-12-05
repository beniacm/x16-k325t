#!/usr/bin/env python3
"""m1_program.py -- the bus program for milestone 1 (VERA alone): writes m1_program.hex
(16-bit words, see k325t/rtl/m1_core.v) and prints a summary.

The picture (320 x 240, shown 2x on 640 x 480):
  layer 0  8 bpp bitmap: top half 16 columns of a palette ramp written by the program
           (entries $10-$1F), bottom half 64 default-palette colours ($20-$5F), a marker block
           (palette entry $FE: green, red while RESTORE is held) at x 280-311, y 150-181
  FX       two diagonal lines drawn with the line-draw helper (white and yellow)
  layer 1  2 bpp tiles: a frame around the screen, a checkered badge (palette offset 4),
           a bar (palette offset 6)
  sprites  four 32 x 32 8 bpp diamonds, one behind layer 1 (z = 2)
  PSG      voice 0, triangle, volume 63, both channels, 999.87 Hz (2000.11 Hz with RESTORE)
Usage: m1_program.py <out.hex>"""
import sys

ADDR_L, ADDR_M, ADDR_H, DATA0, DATA1, CTRL, IEN = 0, 1, 2, 3, 4, 5, 6
DC9, DCA, DCB, DCC = 9, 10, 11, 12
L0CFG, L0MAP, L0TILE = 0x0D, 0x0E, 0x0F
L1CFG, L1MAP, L1TILE = 0x14, 0x15, 0x16
INCR = {0: 0, 1: 1, 2: 2, 4: 3, 8: 4, 16: 5, 32: 6, 64: 7, 128: 8, 256: 9, 512: 10,
        40: 11, 80: 12, 160: 13, 320: 14, 640: 15}

prog = []
def W(r, v): prog.append((0 << 14) | (r << 8) | (v & 0xFF))
def R(r, idx): prog.append((1 << 14) | (r << 8) | (idx & 3))
def IDLE(n): prog.append((2 << 14) | n)
def MARK(): prog.append(0xC000)
def WAIT_RESTORE(held): prog.append(0xD000 if held else 0xE000)
def JUMP(): prog.append(0xF000)

def ctrl(dcsel, addrsel=0): W(CTRL, (dcsel << 1) | addrsel)
def addr(sel, a, incr=1, decr=0):
    ctrl(0, sel)
    W(ADDR_L, a & 0xFF); W(ADDR_M, (a >> 8) & 0xFF)
    W(ADDR_H, (INCR[incr] << 4) | (decr << 3) | ((a >> 16) & 1))
def poke(a, data):
    addr(0, a, 1)
    for b in data: W(DATA0, b)

# ---- no VERA reset here: a machine reset (bridge ctrl b0, SW3) restarts only this program, as on
# the real machine (VERA has no reset input; CTRL bit 7 = FPGA reconfiguration would also restart
# its video timing, and the HDMI sink would re-lock).  The display is off while drawing (~2 frames
# black, sync continuous).
import os
if os.environ.get("M1_VERA_RESET") == "1":            # control only: the old behaviour (VERA reset)
    W(CTRL, 0x80); IDLE(200)
else:
    IDLE(64)
ctrl(0); W(IEN, 0x00); W(DC9, 0x00)                   # display off while drawing

# ---- version (DCSEL 63) -> diag bytes 0..3
ctrl(63)
for i, r in enumerate((DC9, DCA, DCB, DCC)): R(r, i)
ctrl(0)

# ---- palette: ramp $10-$1F (red -> blue), marker $FE green
ramp = []
for i in range(16):
    r, g, b = 15 - i, (i * 2) % 16 if i < 8 else (30 - 2 * i) % 16, i
    ramp += [(g << 4) | b, r]
poke(0x1FA00 + 2 * 0x10, ramp)
poke(0x1FA00 + 2 * 0xFE, [0xF0, 0x00])

# ---- layer 0 bitmap at $00000
def pixel(x, y):
    if 280 <= x < 312 and 150 <= y < 182: return 0xFE
    if y < 120: return 0x10 + x * 16 // 320
    return 0x20 + x // 20 + 16 * ((y - 120) // 30)
addr(0, 0x00000, 1)
for y in range(240):
    for x in range(320):
        W(DATA0, pixel(x, y))

# ---- FX line-draw helper: two diagonals in the 8 bpp bitmap
def fx_line(start, step0_decr, colour, slope512):
    ctrl(2); W(DC9, 0x01)                             # FX_CTRL: line draw, 8 bpp
    ctrl(3); W(DC9, slope512 & 0xFF); W(DCA, (slope512 >> 8) & 1)   # X increment (sets subpixel 0.5)
    addr(0, 0, 320, step0_decr)                       # ADDR0 increment: the "sometimes" step
    addr(1, start, 1)                                 # ADDR1: start, +1 every pixel
    for _ in range(320): W(DATA1, colour)
    ctrl(2); W(DC9, 0x00); ctrl(0)
fx_line(0, 0, 0x01, 239 * 512 // 319)                 # (0,0) -> (319,239), white
fx_line(239 * 320, 1, 0x07, 239 * 512 // 319)         # (0,239) -> (319,0), yellow

# ---- layer 1: 2 bpp tiles at $15000, map 64 x 32 at $14000
def tile2(fn):
    out = []
    for y in range(8):
        v = 0
        for x in range(8): v = (v << 2) | fn(x, y)
        out += [(v >> 8) & 0xFF, v & 0xFF]
    return out
tiles = (tile2(lambda x, y: 0) +
         tile2(lambda x, y: 3 if x in (0, 7) or y in (0, 7) else 0) +
         tile2(lambda x, y: 1 if ((x // 2) + (y // 2)) % 2 == 0 else 2) +
         tile2(lambda x, y: 3))
poke(0x15000, tiles)
addr(0, 0x14000, 1)
for row in range(32):
    for col in range(64):
        t, pal = 0, 0
        if col < 40 and row < 30 and (row in (0, 29) or col in (0, 39)): t = 1
        elif 2 <= row < 6 and 2 <= col < 10: t, pal = 2, 4
        elif row == 26 and 15 <= col < 25: t, pal = 3, 6
        W(DATA0, t); W(DATA0, pal << 4)

# ---- sprites: four 32 x 32 8 bpp diamonds at $16000
for i, (c_out, c_in) in enumerate(((0x2A, 0x2F), (0x45, 0x4F), (0x33, 0x3C), (0x58, 0x52))):
    data = []
    for y in range(32):
        for x in range(32):
            d = abs(2 * x - 31) + abs(2 * y - 31)
            data.append(c_in if d < 16 else c_out if d < 31 else 0)
    poke(0x16000 + 1024 * i, data)
sprites = ((0x16000, 40, 150, 3, 0), (0x16400, 120, 150, 3, 0), (0x16800, 40, 20, 2, 0),
           (0x16C00, 250, 60, 3, 1))
attr = []
for a, x, y, z, hflip in sprites:
    attr += [(a >> 5) & 0xFF, 0x80 | ((a >> 13) & 0x0F), x & 0xFF, x >> 8, y & 0xFF, y >> 8,
             (z << 2) | hflip, (2 << 6) | (2 << 4)]
poke(0x1FC00, attr)

# ---- layers and display
ctrl(0)
W(L0CFG, 0x07); W(L0MAP, 0x00); W(L0TILE, 0x00)       # 8 bpp bitmap, 320 wide
for r in range(0x10, 0x14): W(r, 0)
W(L1CFG, 0x11); W(L1MAP, 0x14000 >> 9); W(L1TILE, (0x15000 >> 11) << 2)   # 2 bpp, map 64 x 32
for r in range(0x17, 0x1B): W(r, 0)
W(DCA, 64); W(DCB, 64); W(DCC, 0x00)                  # 2x scale, black border
W(DC9, 0x71)                                          # sprites + layer 1 + layer 0, VGA

# ---- PSG voice 0: triangle, volume 63, left + right
F1K, F2K = 2684, 5369
poke(0x1F9C0, [F1K & 0xFF, F1K >> 8, 0xC0 | 63, (2 << 6) | 63])

# ---- static picture; RESTORE (bridge ctrl b1) flips the marker and the tone
MARK()
WAIT_RESTORE(True)
poke(0x1FA00 + 2 * 0xFE, [0x00, 0x0F])                # marker red
poke(0x1F9C0, [F2K & 0xFF, F2K >> 8])
WAIT_RESTORE(False)
poke(0x1FA00 + 2 * 0xFE, [0xF0, 0x00])                # marker green
poke(0x1F9C0, [F1K & 0xFF, F1K >> 8])
JUMP()

assert len(prog) <= 86016, len(prog)   # = PROG_WORDS of m1_core.v
with open(sys.argv[1], "w") as f:
    for w in prog: f.write("%04x\n" % w)
setup = prog.index(0xC000)
print("m1_program: %d words, setup %d words (~%.1f ms at 2 CPU cycles per access)"
      % (len(prog), setup, setup * 2 / 8e3))
