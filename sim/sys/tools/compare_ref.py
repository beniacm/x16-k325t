#!/usr/bin/env python3
"""Compare a bench run with the 2RX16 emulator reference (needs numpy; run with the system python, -I).
  frames: the reference's 1-second frames (cells8px_1s.npz: mean colour per 8x8-pixel cell) against the
          bench frame at the same time relative to SECOND.PRG's start
  audio:  RMS per 100 ms window (dBFS) against audio/rms_100ms.csv, same alignment
python3 -I compare_ref.py RUN_DIR REF_OUT_DIR t_from t_to [ours_prg_start_s]"""
import sys, re, csv, math
import numpy as np
run, ref = sys.argv[1], sys.argv[2]
t0, t1 = float(sys.argv[3]), float(sys.argv[4])
REF_PRG = 0.672                      # ref/out/timeline: SECOND.PRG entry
FRAME = 800 * 525 / 25e6             # 16.8 ms
ours_prg = None
for l in open(f'{run}/events.txt'):
    if 'prg_start' in l: ours_prg = float(l.split()[0]); break
if len(sys.argv) > 5: ours_prg = float(sys.argv[5])
delta = ours_prg - REF_PRG
print(f'alignment: ours SECOND.PRG start {ours_prg:.6f} s, reference {REF_PRG} s, shift {delta:.6f} s = {delta / FRAME:.2f} frames')

cells = np.fromfile(f'{run}/cells8.u8', dtype=np.uint8)
nf = cells.size // (60 * 80 * 3)
cells = cells[:nf * 14400].reshape(nf, 60, 80, 3).astype(np.float32)
z = np.load(f'{ref}/video/cells8px_1s.npz')
print('\nframes (cells = 8x8-pixel cell means, 0..255; LED cells of the emulator excluded):')
print('  ref_frame  t_ref    our_frame  mean|diff|  cells<=8   cells>32  ref_mean  our_mean')
for k in sorted(z.keys()):
    fr = int(k[1:])
    t = fr * FRAME
    if t < t0 or t > t1: continue
    of = int(round(fr + delta / FRAME))
    if of >= nf: continue
    r = z[k]; o = cells[of]
    m = np.isfinite(r).all(axis=2)
    m[0:4, 72:80] = False            # emulator SD-activity LED square (top right)
    d = np.abs(r - o).max(axis=2)[m]
    print(f'  {fr:9d} {t:7.3f}  {of:9d}  {np.abs(r - o)[m].mean():9.2f}  {100 * (d <= 8).mean():7.1f}%  {100 * (d > 32).mean():7.1f}%  {r[m].mean():8.2f}  {o[m].mean():8.2f}')

print('\naudio RMS per 100 ms window (dBFS, left; silence floor -90):')
a = np.fromfile(f'{run}/audio_48828.s16', dtype=np.int16).reshape(-1, 2).astype(np.float64)
rate = 25e6 / 512
rows = list(csv.reader(l for l in open(f'{ref}/audio/rms_100ms.csv') if not l.startswith('#')))[1:]
ref_rms = {round(float(r[0]), 1): (float(r[1]), float(r[2])) for r in rows}
print('  t_ref   ref_L   our_L   ref_R   our_R')
diffs = []
tt = math.ceil(t0 * 10) / 10
while tt <= t1:
    rr = ref_rms.get(round(tt, 1))
    s = int(round((tt + delta) * rate)); n = 4883
    if rr is None or s + n > len(a): tt = round(tt + 0.1, 1); continue
    seg = a[s:s + n] / 32768.0
    ol = 20 * math.log10(max(math.sqrt((seg[:, 0] ** 2).mean()), 1e-9 ** 0.5 * 1e-4))
    orr = 20 * math.log10(max(math.sqrt((seg[:, 1] ** 2).mean()), 1e-9 ** 0.5 * 1e-4))
    rl, rrr = max(rr[0], -90), max(rr[1], -90); ol = max(ol, -90); orr = max(orr, -90)
    if max(rl, ol) > -60: diffs.append(ol - rl)
    print(f'  {tt:5.1f}  {rl:6.1f}  {ol:6.1f}  {rrr:6.1f}  {orr:6.1f}')
    tt = round(tt + 0.1, 1)
if diffs:
    d = np.array(diffs)
    print(f'  windows above -60 dBFS: {len(d)}, our - ref: median {np.median(d):+.2f} dB, mean |diff| {np.abs(d).mean():.2f} dB, max |diff| {np.abs(d).max():.2f} dB')
