#!/usr/bin/env python3
"""Compare two bench runs over their common span (system python, -I): events (time, jiffy, frame, instruction
count, kind, detail), per-frame 8x8 cells, audio.  Audio of run B may have been mixed with gain 2^-SHIFT_B
while run A saturated (MIX_SHIFT 0 era): samples are compared as floor(a / 2^SHIFT_B) == b where |a| < 32767.
python3 -I cmp_runs.py RUN_A RUN_B [SHIFT_B]"""
import sys, re
import numpy as np
A, B = sys.argv[1], sys.argv[2]
sh = int(sys.argv[3]) if len(sys.argv) > 3 else 0
def evs(d):
    out = []
    for l in open(f'{d}/events.txt'):
        p = l.split(None, 5)
        if len(p) >= 5 and p[4] not in ('checkpoint', 'END'): out.append(tuple(p))
    return out
ea, eb = evs(A), evs(B)
tend = min(float(ea[-1][0]), float(eb[-1][0]))
ea = [e for e in ea if float(e[0]) <= tend]; eb = [e for e in eb if float(e[0]) <= tend]
first = next((i for i, (x, y) in enumerate(zip(ea, eb)) if x != y), None)
print(f'events up to {tend:.3f} s: A {len(ea)}, B {len(eb)}; ' + ('identical' if first is None and len(ea) == len(eb) else
      f'first difference at #{first}: A {ea[first] if first is not None and first < len(ea) else None} | B {eb[first] if first is not None and first < len(eb) else None}'))
ca = np.fromfile(f'{A}/cells8.u8', dtype=np.uint8); cb = np.fromfile(f'{B}/cells8.u8', dtype=np.uint8)
n = min(ca.size, cb.size) // 14400
ca = ca[:n * 14400].reshape(n, -1); cb = cb[:n * 14400].reshape(n, -1)
diff = np.nonzero((ca != cb).any(axis=1))[0]
print(f'frames 0..{n - 1}: {n - len(diff)} identical, {len(diff)} differ' + (f' (first {diff[:10].tolist()}, max cell diff {int(np.abs(ca[diff].astype(int) - cb[diff]).max())})' if len(diff) else ''))
aa = np.fromfile(f'{A}/audio_48828.s16', dtype=np.int16).astype(np.int32); ab = np.fromfile(f'{B}/audio_48828.s16', dtype=np.int16).astype(np.int32)
m = min(aa.size, ab.size); aa, ab = aa[:m], ab[:m]
ok = np.abs(aa) < 32767
exp = np.floor_divide(aa, 1 << sh)
bad = np.nonzero(ok & (exp != ab))[0]
print(f'audio samples (L and R) 0..{m // 2 - 1}: {int(ok.sum())} comparable (A not saturated), {len(bad)} differ from floor(A / {1 << sh})'
      + (f' (first at sample {bad[0] // 2}, A {aa[bad[0]]} B {ab[bad[0]]})' if len(bad) else '')
      + f'; A saturated {int((~ok).sum())}, B peak {int(np.abs(ab).max())}')
