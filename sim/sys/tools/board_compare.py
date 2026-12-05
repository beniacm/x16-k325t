#!/usr/bin/env python3
"""Board captures (HDMI capture dongle) of the 2RX16 run against the emulator reference (system python, -I).
Frames: capture JPEGs named f_SSS.jpg / g_SSSS.jpg = seconds since RUN (+-1 s).  Each is reduced to the
reference's 8x8 grid (80x60-pixel cells -> 90x72 capture pixels); the reference grid of every frame within
+-WIN s of the nominal time is mapped through the capture chain's colour model (doc/m1_capture_criteria.md:
capture = M x reference + o, M / o fitted on the milestone-1 test picture) and the best match is reported.
Audio: RMS per 100 ms of the board WAVs (48 kHz) against the reference FLAC, lag found by cross-correlating
the envelopes; silent gaps; clipped samples (|x| >= 32767) in board, reference and (optional) bench audio.
python3 -I board_compare.py CAPTURE_DIR REF_OUT [BENCH_RUN_DIR]"""
import sys, os, re, glob, math, wave, subprocess
import numpy as np
from PIL import Image
cap, ref = sys.argv[1], sys.argv[2]
bench = sys.argv[3] if len(sys.argv) > 3 else None
FRAME = 800 * 525 / 25e6
RATE_REF = 25e6 / 512
M = np.array([[0.999, 0.115, 0.013], [-0.052, 1.206, -0.045], [0.014, 0.053, 1.029]])
O = np.array([-16.6, -11.9, -12.5])
RUN_T = 0.672 - 0.0     # reference time of SECOND.PRG's start; the capture's t = 0 is RUN (a few ms earlier)
WIN = 1.6

grid = np.load(f'{ref}/video/grid8_all_frames.npy', mmap_mode='r')
def model(g): return np.clip(g.astype(np.float64) @ M.T + O, 0, 255)
rows = []
for fn in sorted(glob.glob(f'{cap}/[fg]_*.jpg')):
    t = int(re.search(r'_(\d+)\.jpg', fn).group(1))
    im = np.asarray(Image.open(fn).convert('RGB').resize((640, 480), Image.BILINEAR)).astype(np.float64)
    g = im.reshape(8, 60, 8, 80, 3).mean(axis=(1, 3))
    c = int(round((RUN_T + t) / FRAME)); w = int(WIN / FRAME)
    best = None
    m = np.ones((8, 8), bool); m[0, 7] = False      # emulator LED cell
    for k in range(max(0, c - w), min(len(grid), c + w + 1)):
        dd = np.abs(model(grid[k]) - g)
        e = (dd[m].mean(), k, (dd.max(axis=2)[m] <= 28).mean())
        if best is None or e[0] < best[0]: best = e
    if best is None: print(f'  t={t}: beyond the reference video'); continue
    within = best[2]
    rows.append((t, best[1], (best[1] - c) * FRAME, best[0], within, float(g.mean())))
print(f'FRAMES: {len(rows)} captures; best reference frame within +-{WIN} s of RUN-relative time (reference RUN = {RUN_T} s)')
print('   t_run  ref_frame  offset_s  mean|d|  cells<=28  capture_mean')
for r in rows:
    print(f'  {r[0]:6d}  {r[1]:9d}  {r[2]:+7.2f}  {r[3]:7.2f}  {100 * r[4]:7.1f}%  {r[5]:8.1f}')
d = np.array([r[3] for r in rows]); off = np.array([r[2] for r in rows]); wi = np.array([r[4] for r in rows])
print(f'  summary: mean|d| median {np.median(d):.2f}, 90th pct {np.percentile(d, 90):.2f}, max {d.max():.2f}; '
      f'cells within 28: median {100 * np.median(wi):.1f}%, min {100 * wi.min():.1f}%; '
      f'time offset of the best match: median {np.median(off):+.2f} s, IQR {np.percentile(off, 25):+.2f}..{np.percentile(off, 75):+.2f} s')
bad = [r for r in rows if r[3] > 20]
print(f'  captures with mean|d| > 20: {len(bad)}' + (': ' + ', '.join(f't={r[0]} ({r[3]:.0f})' for r in bad[:20]) if bad else ''))

# ---------------------------------------------------------------- audio
def wav(fn):
    w = wave.open(fn); n = w.getnframes(); r = w.getframerate()
    x = np.frombuffer(w.readframes(n), dtype=np.int16).reshape(-1, w.getnchannels()).astype(np.float64)
    return x, r
def env(x, r, win=0.1):
    n = int(r * win); k = len(x) // n
    s = (x[:k * n, 0] / 32768.0) ** 2
    return 10 * np.log10(np.maximum(s.reshape(k, n).mean(axis=1), 1e-12))
def ref_audio(t0, t1):
    raw = subprocess.run(['flac', '-d', '-s', '-c', '--force-raw-format', '--endian=little', '--sign=signed',
                          f'--skip={int(t0 * RATE_REF)}', f'--until={int(t1 * RATE_REF)}', f'{ref}/audio/audio_48828hz.flac'],
                         capture_output=True).stdout
    return np.frombuffer(raw, dtype=np.int16).reshape(-1, 2).astype(np.float64)
def gaps(e, t0, thr=-60, minlen=3):
    out, i = [], 0
    while i < len(e):
        if e[i] < thr:
            j = i
            while j < len(e) and e[j] < thr: j += 1
            if j - i >= minlen: out.append((t0 + i * 0.1, (j - i) * 0.1))
            i = j
        else: i += 1
    return out
print('\nAUDIO')
for name, nominal in (('audio_0_60.wav', 0.0), ('audio_part2.wav', 75.0), ('audio_part3.wav', None)):
    fn = f'{cap}/{name}'
    if not os.path.exists(fn): continue
    x, r = wav(fn)
    clip = int((np.abs(x) >= 32767).sum())
    eb = env(x, r)
    dur = len(x) / r
    if nominal is None:
        print(f'  {name}: {dur:.1f} s, clipped samples {clip}, peak {np.abs(x).max():.0f} (start time unknown: not aligned)'); continue
    # search the lag of the board envelope against the reference envelope over +-20 s
    t0 = max(0.0, RUN_T + nominal - 20); t1 = RUN_T + nominal + dur + 20
    ra = ref_audio(t0, t1); er = env(ra, RATE_REF)
    best = None
    for lag in range(0, len(er) - len(eb)):
        a = er[lag:lag + len(eb)]; m = (a > -60) | (eb > -60)
        if m.sum() < 10: continue
        c = np.corrcoef(a[m], eb[m])[0, 1]
        if best is None or c > best[0]: best = (c, lag)
    lag = best[1]; tref0 = t0 + lag * 0.1
    a = er[lag:lag + len(eb)]; m = (a > -50) & (eb > -50)
    dd = eb[m] - a[m]
    print(f'  {name}: {dur:.1f} s at 48 kHz; envelope matches the reference from {tref0:.1f} s (RUN + {tref0 - RUN_T:.1f} s, nominal {nominal:.0f}), '
          f'correlation {best[0]:.3f}; level board - reference: median {np.median(dd):+.2f} dB, IQR {np.percentile(dd, 25):+.2f}..{np.percentile(dd, 75):+.2f} dB over {m.sum()} windows')
    seg = ra[int(lag * 0.1 * RATE_REF):int((lag * 0.1 + dur) * RATE_REF)]
    print(f'    clipped samples (|x| >= 32767): board {clip}, reference {int((np.abs(seg) >= 32767).sum())}; '
          f'peak board {np.abs(x).max():.0f}, reference {np.abs(seg).max():.0f}')
    print(f'    gaps < -60 dBFS >= 0.3 s: board {[(round(g[0], 1), round(g[1], 1)) for g in gaps(eb, tref0)]} '
          f'reference {[(round(g[0], 1), round(g[1], 1)) for g in gaps(a, tref0)]} (reference times)')
    if bench:
        prg = None
        for l in open(f'{bench}/events.txt'):
            if 'prg_start' in l: prg = float(l.split()[0]); break
        o = np.fromfile(f'{bench}/audio_48828.s16', dtype=np.int16).reshape(-1, 2).astype(np.float64)
        s0 = int((tref0 - 0.672 + prg) * RATE_REF); s1 = s0 + int(dur * RATE_REF)
        if s1 <= len(o):
            ob = o[s0:s1]; eo = env(ob, RATE_REF)[:len(eb)]
            mm = (eo > -50) & (eb[:len(eo)] > -50)
            print(f'    bench (same span): clipped {int((np.abs(ob) >= 32767).sum())}, peak {np.abs(ob).max():.0f}; '
                  f'level board - bench: median {np.median(eb[:len(eo)][mm] - eo[mm]):+.2f} dB')
        else:
            print(f'    bench audio does not reach this span yet ({len(o) / RATE_REF:.0f} s)')
