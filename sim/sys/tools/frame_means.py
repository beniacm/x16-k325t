#!/usr/bin/env python3
"""Per-frame mean colour of the bench (cells8.u8: 60 x 80 x 3 per frame) next to the reference frames.csv.
python3 -I frame_means.py cells8.u8 frames.csv first last [ref_offset]"""
import sys, csv
cells = open(sys.argv[1], 'rb').read()
fs = 60 * 80 * 3
a, b = int(sys.argv[3]), int(sys.argv[4])
off = int(sys.argv[5]) if len(sys.argv) > 5 else 0
ref = {}
for r in csv.DictReader(open(sys.argv[2])):
    ref[int(r['frame'])] = (float(r['mean_r']), float(r['mean_g']), float(r['mean_b']))
for f in range(a, b + 1):
    blk = cells[f * fs:(f + 1) * fs]
    if len(blk) < fs: break
    m = [sum(blk[k::3]) / (60 * 80) for k in range(3)]
    rr = ref.get(f + off)
    print(f'{f:5d} ours {m[0]:6.2f} {m[1]:6.2f} {m[2]:6.2f} | ref[{f+off}] ' + (f'{rr[0]:6.2f} {rr[1]:6.2f} {rr[2]:6.2f}' if rr else '-'))
