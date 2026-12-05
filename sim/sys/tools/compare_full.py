#!/usr/bin/env python3
"""Part-by-part comparison of a full 2RX16 bench run with the emulator reference (system python, -I).
Times: the reference timeline is in jiffies (KERNAL clock_update = VSYNC IRQs; time = (j + 25) * 16.8 ms).
Ours are aligned on SECOND.PRG's start: t_ref_equiv = 0.672 + (j - j_prg) * 16.8 ms (jiffy time) and
0.672 + (t - t_prg) (simulated time, used for frames and audio, as the reference's video / audio are real time).
Usage: compare_full.py RUN_DIR REF_OUT_DIR BLOB_MAP [--audio] [--frames] [--mix-shift N]
--mix-shift N: our audio was mixed with gain 2^-N (sys MIX_SHIFT); it is scaled back by 2^N before comparing.
Audio level comparisons skip 100 ms windows where the emulator's limiter may have been active: from any
sample at full scale in the reference, or with |our mix| > 32767, for 65536 samples (1.34 s, its longest
recovery: gain +1/65536 per sample); the number of skipped windows is reported.
"""
import sys, re, csv, math, os
import numpy as np
run, ref, blobmap = sys.argv[1], sys.argv[2], sys.argv[3]
do_audio = '--audio' in sys.argv; do_frames = '--frames' in sys.argv
mix_shift = int(sys.argv[sys.argv.index('--mix-shift') + 1]) if '--mix-shift' in sys.argv else 0
FRAME = 800 * 525 / 25e6
REF_PRG_T, REF_PRG_J = 0.672, 15

# ---------------------------------------------------------------- blob names
regions = []
for line in open(blobmap):
    m = re.match(r'(\S+)\s+offset\s+(\d+)\s+len\s+(\d+)', line)
    if m: regions.append((int(m.group(2)), int(m.group(3)), m.group(1)))
def blobname(o):
    for st, ln, nm in regions:
        if st <= o < st + ln:
            if '+' in nm:
                a, b = nm.split('+'); return a if o == st else b + ' (2nd)'
            return nm if o == st else f'{nm} +{o - st}'
    return '?'

# ---------------------------------------------------------------- our events
ev = []
for line in open(f'{run}/events.txt'):
    m = re.match(r'(\S+) j(\d+) f(\d+) i(\d+) (\S+)\s*(.*)', line.strip())
    if m: ev.append((float(m.group(1)), int(m.group(2)), int(m.group(3)), m.group(5), m.group(6)))
prg = next(e for e in ev if e[3] == 'prg_start')
def jt(j): return REF_PRG_T + (j - prg[1]) * FRAME
def st(t): return REF_PRG_T + (t - prg[0])
ours_t_end = ev[-1][0]

# ---------------------------------------------------------------- reference events
rev = [r for r in csv.DictReader(open(f'{ref}/timeline/events_raw.csv', newline=''), fieldnames=['jiffy', 'time', 'event', 'detail'])]
rparts = list(csv.DictReader(open(f'{ref}/timeline/parts.csv')))
rsync = list(csv.DictReader(open(f'{ref}/timeline/sync_check.csv')))

# parts: scene entries named by the last loaded *.BIN before them
def parts_of(evlist, kind):
    out, last_bin = [], None
    for e in evlist:
        if kind == 'ours':
            if e[3] == 'load':
                n = blobname(int(e[4])).split()[0]
                if n.endswith('.BIN'): last_bin = n[:-4]
            if e[3] == 'scene_entry': out.append((last_bin, jt(e[1]), st(e[0])))
    return out
op = parts_of(ev, 'ours')
print(f'alignment: ours SECOND.PRG at {prg[0]:.6f} s / jiffy {prg[1]}; reference 0.672 s / jiffy 15')
print(f'our run reaches {ours_t_end:.3f} s = reference-equivalent {st(ours_t_end):.3f} s\n')
print('PART STARTS (reference parts.csv = jiffy time; ours: jiffy time / simulated time)')
print(f'  {"part":10s} {"ref":>9s} {"ours_j":>9s} {"d_ms":>7s} {"ours_t":>9s} {"d_ms":>7s}')
rp = [r for r in rparts if r['part'] not in ('BOOT+LOAD+RUN', 'BASIC_READY_after_demo')]
for i, r in enumerate(rp):
    if i >= len(op): print(f'  {r["part"]:10s} {float(r["start_s"]):9.3f}   (not reached)'); continue
    name, tj, ts = op[i]
    ok = '' if name == r['part'] else f'  NAME MISMATCH ours {name}'
    print(f'  {r["part"]:10s} {float(r["start_s"]):9.3f} {tj:9.3f} {1000 * (tj - float(r["start_s"])):+7.1f} {ts:9.3f} {1000 * (ts - float(r["start_s"])):+7.1f}{ok}')

# loads
rl = [r for r in rev if r['event'] == 'load']
ol = [e for e in ev if e[3] == 'load']
print(f'\nLOADS: reference {len(rl)}, ours {len(ol)} (so far)')
worst = (0, None); bad = 0
for i, (r, o) in enumerate(zip(rl, ol)):
    ro = int(r['detail'].split()[2]); oo = int(o[4])
    d = 1000 * (jt(o[1]) - float(r['time']))
    if ro != oo: bad += 1; print(f'  load {i}: offset ours {oo} {blobname(oo)} vs ref {ro} {blobname(ro)}')
    if abs(d) > abs(worst[0]): worst = (d, i)
print(f'  same file sequence: {"yes" if bad == 0 else f"NO ({bad} differ)"}; start time (jiffy) worst offset {worst[0]:+.1f} ms at load {worst[1]}'
      + (f' ({blobname(int(ol[worst[1]][4]))})' if worst[1] is not None else ''))
big = [(i, 1000 * (jt(o[1]) - float(r['time']))) for i, (r, o) in enumerate(zip(rl, ol)) if abs(1000 * (jt(o[1]) - float(r['time']))) > 34]
if big: print(f'  loads off by more than 2 jiffies: {[(i, round(d, 1)) for i, d in big][:20]}')

# syncs: in order against all sync events of the reference event run (events_raw.csv, 123), with the
# song / meaning from sync_check.csv where it lists the sync (118 rows)
rsyncs = [r for r in rev if r['event'] == 'sync']
songof = {}
for r in rsync: songof[(r['sync'].upper(), int(r['jiffy']))] = r['song']
os_ = [e for e in ev if e[3] == 'sync']
print(f'\nSYNCS: reference {len(rsyncs)}, ours {len(os_)} (so far); tolerance +-1 jiffy (16.8 ms: both sides count VSYNC IRQs)')
worst = (0, None); out_tol = 0; songs = {}; cur = 'MUSIC0.ZSM'
for i, (r, o) in enumerate(zip(rsyncs, os_)):
    rc = r['detail'].split()[0].upper(); code = o[4].split()[0].upper()
    if code != rc: print(f'  sync {i}: code ours {code} vs ref {rc}'); out_tol += 1; continue
    cur = songof.get((rc, int(r['jiffy'])), cur)
    dj = o[1] - prg[1] - (int(r['jiffy']) - REF_PRG_J)
    dt = 1000 * (st(o[0]) - float(r['time']))
    if abs(dj) > abs(worst[0]): worst = (dj, i, cur, rc, r['detail'])
    if abs(dj) > 1: out_tol += 1
    songs.setdefault(cur, []).append((dj, dt))
print(f'  absolute: {out_tol} beyond +-1 jiffy; worst {worst[0]:+d} jiffies = {worst[0] * FRAME * 1000:+.1f} ms' + (f' at sync {worst[1]} ({worst[2]} {worst[4]})' if worst[1] is not None else ''))
drift_bad = sum(1 for v in songs.values() for x in v if abs(x[0] - v[0][0]) > 1)
print(f'  TOLERANCE (drift within a song vs its first sync, +-1 jiffy; the song start offset comes from load times): '
      f'{drift_bad} outside')
for s_, v in songs.items():
    print(f'  {s_}: {len(v)} syncs, start offset {v[0][0]:+d} jiffies, drift within song {min(x[0] for x in v) - v[0][0]:+d}..{max(x[0] for x in v) - v[0][0]:+d}; jiffy offset first {v[0][0]:+d} last {v[-1][0]:+d} (min {min(x[0] for x in v):+d} max {max(x[0] for x in v):+d}); '
          f'simulated-time offset (vs jiffy time of the reference) first {v[0][1]:+.1f} ms last {v[-1][1]:+.1f} ms')

for e in ev:
    if e[3] in ('speed_probe', 'IO_error_text'): print(f'\n{e[3]} {e[4]} at reference-equivalent {st(e[0]):.3f} s')

# ---------------------------------------------------------------- frames
if do_frames:
    cells = np.fromfile(f'{run}/cells8.u8', dtype=np.uint8)
    nf = cells.size // 14400
    cells = cells[:nf * 14400].reshape(nf, 60, 80, 3).astype(np.float32)
    z = np.load(f'{ref}/video/cells8px_1s.npz')
    delta = prg[0] - REF_PRG_T
    print('\nFRAMES (1-second reference frames, 8x8-pixel cells): per part mean of |diff|, share of cells within 8, worst frame')
    rows = []
    for k in sorted(z.keys()):
        fr = int(k[1:]); t = fr * FRAME
        of = int(round(fr + delta / FRAME))
        if of >= nf or t < 2.3: continue
        r = z[k]; o = cells[of]
        m = np.isfinite(r).all(axis=2); m[0:4, 72:80] = False
        d = np.abs(r - o)[m]; dm = np.abs(r - o).max(axis=2)[m]
        rows.append((t, d.mean(), (dm <= 8).mean(), fr, of))
    for r in rparts:
        a, b = float(r['start_s']), float(r['end_s'])
        sel = [x for x in rows if a <= x[0] < b]
        if not sel: continue
        w = max(sel, key=lambda x: x[1])
        print(f'  {r["part"]:22s} frames {len(sel):3d}  mean|d| {np.mean([x[1] for x in sel]):6.2f}  within8 {100 * np.mean([x[2] for x in sel]):5.1f}%  worst t={w[0]:.1f}s |d|={w[1]:.2f} (ref f{w[3]}, ours f{w[4]})')

# ---------------------------------------------------------------- audio
if do_audio:
    from scipy.signal import spectrogram
    import subprocess
    rate = 25e6 / 512
    a = np.fromfile(f'{run}/audio_48828.s16', dtype=np.int16).reshape(-1, 2).astype(np.float64) * (2 ** mix_shift)
    sat_ours = np.abs(a).max(axis=1) >= (32767 if mix_shift == 0 else 32768)   # saturated (old) or above full scale
    a = a / 32768.0
    delta = prg[0] - REF_PRG_T
    rr = [r for r in csv.reader(l for l in open(f'{ref}/audio/rms_100ms.csv') if not l.startswith('#'))][1:]
    rms_ref = {round(float(r[0]), 1): float(r[1]) for r in rr}
    rpa = {r['part']: r for r in csv.DictReader(open(f'{ref}/audio/part_audio.csv'))}
    def ref_full_scale(p0, p1):
        raw = subprocess.run(['flac', '-d', '-s', '-c', '--force-raw-format', '--endian=little', '--sign=signed',
                              f'--skip={int(p0 * rate)}', f'--until={int(p1 * rate)}', f'{ref}/audio/audio_48828hz.flac'],
                             capture_output=True).stdout
        x = np.frombuffer(raw, dtype=np.int16).reshape(-1, 2)
        return np.nonzero(np.abs(x.astype(np.int32)).max(axis=1) >= 32767)[0] / rate + p0
    print(f'\nAUDIO per part (ours x 2^{mix_shift}): RMS envelope (100 ms windows above -60 dBFS, limiter windows skipped: '
          'median / mean |ours - ref| dB), level, centroid, energy shares')
    for r in rparts:
        p0, p1 = float(r['start_s']), float(r['end_s'])
        s0, s1 = int((p0 + delta) * rate), int((p1 + delta) * rate)
        if s1 > len(a) or r['part'] not in rpa: continue
        # limiter-active spans (reference time)
        hot = list(ref_full_scale(max(0.0, p0 - 1.4), p1))
        hot += list(np.nonzero(sat_ours[max(0, int((p0 - 1.4 + delta) * rate)):s1])[0] / rate + max(0.0, p0 - 1.4))
        hot = np.array(sorted(hot))
        def limited(t):
            if len(hot) == 0: return False
            k = np.searchsorted(hot, t + 0.1)            # any trigger in [t - 1.34, t + 0.1)
            return k > 0 and hot[k - 1] > t - 65536 / rate
        diffs = []; skipped = 0
        t = math.ceil(p0 * 10) / 10
        while t < p1 - 0.1:
            n0 = int(round((t + delta) * rate)); seg = a[n0:n0 + 4883, 0]
            ol = 20 * math.log10(max(math.sqrt((seg ** 2).mean()), 1e-9)); rl_ = rms_ref.get(round(t, 1))
            if rl_ is not None and max(ol, rl_) > -60:
                if limited(t): skipped += 1
                else: diffs.append(ol - max(rl_, -120))
            t = round(t + 0.1, 1)
        s = a[s0:s1]; mono = s.mean(axis=1)
        lvl = 20 * math.log10(max(math.sqrt((s[:, 0] ** 2).mean()), 1e-9))
        f_, t_, S = spectrogram(mono, fs=rate, nperseg=2048, noverlap=1024, scaling='spectrum', mode='psd')
        p = S.sum(axis=1); tot = p.sum() if p.sum() > 0 else 1.0
        cen = float((f_ * p).sum() / tot)
        sh = [p[f_ < 250].sum() / tot, p[(f_ >= 250) & (f_ < 4000)].sum() / tot, p[f_ >= 4000].sum() / tot]
        q = rpa[r['part']]
        dd = np.array(diffs) if diffs else np.array([0.0])
        print(f'  {r["part"]:22s} env median {np.median(dd):+5.2f} mean|d| {np.abs(dd).mean():5.2f} dB ({len(diffs)} win, {skipped} limiter win skipped) | '
              f'RMS ours {lvl:6.2f} ref {float(q["rms_l_dbfs"]):6.2f} | centroid {cen:5.0f} / {float(q["centroid_hz"]):5.0f} Hz | '
              f'shares {sh[0]:.3f}/{sh[1]:.3f}/{sh[2]:.3f} vs {float(q["share_lt250"]):.3f}/{float(q["share_250_4k"]):.3f}/{float(q["share_gt4k"]):.3f}')
