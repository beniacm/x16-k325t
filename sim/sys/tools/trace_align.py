#!/usr/bin/env python3
"""Find where a window of our instruction log occurs in the emulator trace (PC sequence), and show
both streams side by side from there: python3 -I trace_align.py trace.bin emu.zst OURS_INDEX [win] [show]"""
import sys, re, subprocess
binf, emuf, k = sys.argv[1], sys.argv[2], int(sys.argv[3])
win = int(sys.argv[4]) if len(sys.argv) > 4 else 24
show = int(sys.argv[5]) if len(sys.argv) > 5 else 60
d = open(binf, 'rb').read()
ours = [(d[8*i] | d[8*i+1] << 8, d[8*i+2], d[8*i+3], d[8*i+4], d[8*i+5], d[8*i+6]) for i in range(len(d) // 8)]
rx = re.compile(r'^\[\s*(\d+)\].*?([0-9a-f-]{2}):\.,([0-9a-f]{4}) (.{24}).*?A=\$(\w\w) X=\$(\w\w) Y=\$(\w\w) S=\$(\w\w) P=(\S{8})')
emu = []
for line in subprocess.run(['zstd', '-dc', emuf], capture_output=True, text=True, errors='replace').stdout.splitlines():
    m = rx.match(line)
    if m: emu.append((int(m.group(3), 16), m.group(4).strip(), m.group(5), m.group(6), m.group(7), m.group(8), m.group(9)))
pat = [o[0] for o in ours[k:k+win]]
epcs = [e[0] for e in emu]
hits = [j for j in range(len(epcs) - win) if epcs[j] == pat[0] and epcs[j:j+win] == pat]
print(f'window ours[{k}:{k+win}] found at emulator indices {hits[:10]} ({len(hits)} hits)')
if hits:
    j = hits[0]
    for t in range(show):
        o = ours[k+t] if k+t < len(ours) else None; e = emu[j+t] if j+t < len(emu) else None
        mark = '' if (o and e and o[0] == e[0]) else '   <-- PC differs'
        print(f'{k+t:8d} {o[0]:04x} A={o[1]:02x} X={o[2]:02x} Y={o[3]:02x} P={o[5]&0xcf:02x} | {j+t:8d} {e[0]:04x} {e[1]:<22} A={e[2]} X={e[3]} Y={e[4]} P={e[6]}{mark}')
