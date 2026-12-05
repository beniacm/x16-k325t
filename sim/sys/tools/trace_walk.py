#!/usr/bin/env python3
"""Walk the bench's instruction log against the emulator trace, re-synchronising after each divergence:
lists every divergence (first register difference or PC difference), with the emulator's instruction
there, and how far each stretch of identical PC sequence runs.
python3 -I trace_walk.py trace.bin emu.zst [max_divergences] [window]"""
import sys, re, subprocess
binf, emuf = sys.argv[1], sys.argv[2]
maxd = int(sys.argv[3]) if len(sys.argv) > 3 else 12
W = int(sys.argv[4]) if len(sys.argv) > 4 else 64
d = open(binf, 'rb').read()
O = [(d[8*i] | d[8*i+1] << 8, d[8*i+2], d[8*i+3], d[8*i+4], d[8*i+5], d[8*i+6] & 0xCF) for i in range(len(d) // 8)]
rx = re.compile(r'^\[\s*(\d+)\].*?([0-9a-f-]{2}):\.,([0-9a-f]{4}) (.{24}).*?A=\$(\w\w) X=\$(\w\w) Y=\$(\w\w) S=\$(\w\w) P=(\S{8})')
def pb(s):
    v = 0
    for i, ch in enumerate(s):
        if ch != '-': v |= 0x80 >> i
    return v & 0xCF
E = []
for line in subprocess.run(['zstd', '-dc', emuf], capture_output=True, text=True, errors='replace').stdout.splitlines():
    m = rx.match(line)
    if m: E.append((int(m.group(3), 16), int(m.group(5), 16), int(m.group(6), 16), int(m.group(7), 16), int(m.group(8), 16), pb(m.group(9)), m.group(2) + ':' + m.group(4).strip()))
EP = [e[0] for e in E]
index = {}
for j in range(len(EP) - W):
    index.setdefault(tuple(EP[j:j+W]), []).append(j)
io = ie = 0; ndiv = 0; regs_ok = True; s_ok = False
print(f'ours {len(O)} instructions, emulator {len(E)}')
while io < len(O) and ie < len(E) and ndiv < maxd:
    start_o, start_e = io, ie
    first_reg = None
    while io < len(O) and ie < len(E) and O[io][0] == E[ie][0]:
        if first_reg is None:
            o, e = O[io], E[ie]
            same = (o[1], o[2], o[3], o[5]) == (e[1], e[2], e[3], e[5]) and (not s_ok or o[4] == e[4])
            if not same: first_reg = io
        if 'txs' in E[ie][6]: s_ok = True
        io += 1; ie += 1
    print(f'identical PC sequence: ours [{start_o}, {io}) = emulator [{start_e}, {ie}), {io - start_o} instructions'
          + (f'; registers first differ at ours {first_reg} (emu {start_e + first_reg - start_o}: {E[start_e + first_reg - start_o][6]})' if first_reg is not None else '; registers equal'))
    if io >= len(O) or ie >= len(E): break
    ndiv += 1
    print(f'  PC divergence #{ndiv}: ours {io} PC={O[io][0]:04x} vs emulator {ie} PC={E[ie][0]:04x} (emulator at {ie-1}: {E[ie-1][6]})')
    # resync: next window of ours that occurs in the emulator after ie
    found = False
    for k in range(io, min(len(O) - W, io + 2000000), 16):
        hits = index.get(tuple(O[x][0] for x in range(k, k + W)))
        if hits:
            h = [j for j in hits if j >= ie - 1000]
            if h:
                print(f'  resynchronised: ours {k} = emulator {h[0]} (skipped {k - io} of ours, {h[0] - ie} of the emulator)')
                io, ie = k, h[0]; found = True; break
    if not found:
        print('  no resynchronisation found'); break
