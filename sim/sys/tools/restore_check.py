#!/usr/bin/env python3
"""Check a restored run against the straight run over the restored window:
python3 -I restore_check.py STRAIGHT_DIR RESTORED_DIR   (restore_base.txt gives the frame / sample base)"""
import sys, re
a, b = sys.argv[1], sys.argv[2]
m = re.search(r'frame (\d+) audio_samples (\d+)', open(f'{b}/restore_base.txt').read())
f0, s0 = int(m.group(1)), int(m.group(2))
FS = 60 * 80 * 3
ca, cb = open(f'{a}/cells8.u8', 'rb').read(), open(f'{b}/cells8.u8', 'rb').read()
nb = len(cb) // FS
same_f = sum(1 for k in range(nb) if ca[(f0 + k) * FS:(f0 + k + 1) * FS] == cb[k * FS:(k + 1) * FS])
first_bad = next((k for k in range(nb) if ca[(f0 + k) * FS:(f0 + k + 1) * FS] != cb[k * FS:(k + 1) * FS]), None)
aa, ab = open(f'{a}/audio_48828.s16', 'rb').read(), open(f'{b}/audio_48828.s16', 'rb').read()
seg = aa[s0 * 4:s0 * 4 + len(ab)]
same_a = seg == ab
diff_s = sum(1 for k in range(0, len(ab), 4) if seg[k:k+4] != ab[k:k+4])
evb = [l.split(maxsplit=1)[1] for l in open(f'{b}/events.txt') if 'checkpoint' not in l and 'END' not in l]
eva = [l.split(maxsplit=1)[1] for l in open(f'{a}/events.txt') if 'checkpoint' not in l and 'END' not in l]
evs = all(e in eva for e in evb)
print(f'frames {f0}..{f0 + nb - 1}: {same_f} of {nb} identical' + (f', first difference at frame {f0 + first_bad}' if first_bad is not None else ''))
print(f'audio samples {s0}..{s0 + len(ab) // 4 - 1}: {"identical" if same_a else f"{diff_s} of {len(ab) // 4} differ"}')
print(f'events of the restored run present in the straight run: {"yes" if evs else "NO"} ({len(evb)} events)')
