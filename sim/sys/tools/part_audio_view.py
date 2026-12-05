#!/usr/bin/env python3
"""Per-part audio views for a bench run against the reference FLAC (system python, -I; needs flac on PATH):
  - spectrogram pair (reference above, ours below) as PNG
  - click / gap statistics: samples where |x[n] - x[n-1]| > 0.25 FS, and runs of >= 48 exactly repeated samples
    while the 100 ms RMS is above -50 dBFS (a FIFO underrun holds the last PCM value)
python3 -I part_audio_view.py RUN_DIR REF_OUT_DIR PART OUT_PNG"""
import sys, csv, subprocess, re, math
import numpy as np
run, ref, part, png = sys.argv[1:5]
RATE = 25e6 / 512
parts = {r['part']: r for r in csv.DictReader(open(f'{ref}/timeline/parts.csv'))}
p0, p1 = float(parts[part]['start_s']), float(parts[part]['end_s'])
prg = None
for l in open(f'{run}/events.txt'):
    if 'prg_start' in l: prg = float(l.split()[0]); break
delta = prg - 0.672
ours = np.fromfile(f'{run}/audio_48828.s16', dtype=np.int16).reshape(-1, 2).astype(np.float64) / 32768
a0, a1 = int((p0 + delta) * RATE), int((p1 + delta) * RATE)
o = ours[a0:a1]
# reference: decode the needed span of the FLAC (16 bit stereo, 48828 Hz)
raw = subprocess.run(['flac', '-d', '-s', '-c', '--force-raw-format', '--endian=little', '--sign=signed',
                      f'--skip={int(p0 * RATE)}', f'--until={int(p1 * RATE)}', f'{ref}/audio/audio_48828hz.flac'],
                     capture_output=True).stdout
r = np.frombuffer(raw, dtype=np.int16).reshape(-1, 2).astype(np.float64) / 32768
def stats(x, name):
    mono = x.mean(axis=1)
    d = np.abs(np.diff(x, axis=0)).max(axis=1)
    clicks = int((d > 0.25).sum())
    # held runs: consecutive identical stereo samples
    same = np.all(np.diff(x, axis=0) == 0, axis=1)
    runs, n = [], 0
    for i, s in enumerate(same):
        if s: n += 1
        else:
            if n >= 48: runs.append((i - n, n))
            n = 0
    loud = []
    for st, ln in runs:
        w = mono[max(0, st - 2441):st + 2441]
        if len(w) and 20 * math.log10(max(math.sqrt((w ** 2).mean()), 1e-9)) > -50: loud.append((st, ln))
    print(f'  {name}: {len(x) / RATE:.1f} s, jumps > 0.25 FS: {clicks}, held runs >= 48 samples in loud passages: {len(loud)}'
          + (f' (first at {p0 + loud[0][0] / RATE:.3f} s, {loud[0][1]} samples)' if loud else ''))
print(f'{part} {p0:.3f}-{p1:.3f} s (reference time)')
stats(r, 'reference'); stats(o, 'ours     ')
import matplotlib; matplotlib.use('Agg')
import matplotlib.pyplot as plt
from scipy.signal import spectrogram
fig, ax = plt.subplots(2, 1, figsize=(11, 6), dpi=90, sharex=True)
for k, (x, nm) in enumerate(((r, 'reference (x16emu r49)'), (o, 'ours (x16_sys)'))):
    f_, t_, S = spectrogram(x.mean(axis=1), fs=RATE, nperseg=2048, noverlap=1024, scaling='spectrum', mode='psd')
    ax[k].pcolormesh(t_ + p0, f_ / 1000, 10 * np.log10(np.maximum(S, 1e-14)), shading='auto', vmin=-120, vmax=-20, cmap='magma')
    ax[k].set_ylabel('kHz'); ax[k].set_title(f'{part}: {nm}')
ax[1].set_xlabel('reference time (s)')
fig.tight_layout(); fig.savefig(png)
