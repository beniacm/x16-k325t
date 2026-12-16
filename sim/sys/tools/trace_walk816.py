#!/usr/bin/env python3
"""trace_walk.py for both CPUs (x16c816, criteria row S8): walk the bench's instruction log (SYS_TRACE_N) against
an x16emu -trace stream, re-synchronising after each divergence.  The log's record size gives the CPU: 20 bytes =
65C816 (u16 pc, u8 pbr, u8 rom bank, u16 a x y s d, u16 p with E in bit 8, u8 dbr, 3 x 0), 8 bytes = 65C02 (as
trace_walk.py).  The emulator trace is -c816 (C= X= Y= S= 16-bit, P= nvmxdizce) or -c02 (A= X= Y= S= 8-bit,
P= nv-bdizc).  Compared where the PC sequences agree: A (C on the 816), X, Y, P (65C02: bits 7 6 3 2 1 0;
65C816: bits 7..0 and E), S after the first TXS.
Output: one line per divergence; the last line "KEYS ..." lists the divergences (D<bank>:<pc> = the emulator's
instruction before the PC divergence) and the first register differences per stretch (R<bank>:<pc>; bank = the
emulator's ROM bank column, "--" outside ROM), for comparing two walks (S8: compare816.py).
python3 -I trace_walk816.py trace.bin emu_trace.zst [max_divergences] [window] [max_emu_instr]"""
import sys, re, subprocess
binf, emuf = sys.argv[1], sys.argv[2]
maxd = int(sys.argv[3]) if len(sys.argv) > 3 else 40
W = int(sys.argv[4]) if len(sys.argv) > 4 else 64
maxe = int(sys.argv[5]) if len(sys.argv) > 5 else 10**9
d = open(binf, 'rb').read()
is816 = sys.argv[6] == '816' if len(sys.argv) > 6 else (len(d) % 20 == 0 and len(d) % 8 != 0)
if is816:
    n = len(d) // 20
    def u16(i, k): return d[20*i+k] | d[20*i+k+1] << 8
    O = [(u16(i, 0), u16(i, 4), u16(i, 6), u16(i, 8), u16(i, 10), u16(i, 14) & 0x1FF) for i in range(n)]
else:
    O = [(d[8*i] | d[8*i+1] << 8, d[8*i+2], d[8*i+3], d[8*i+4], d[8*i+5], d[8*i+6] & 0xCF) for i in range(len(d) // 8)]
rx816 = re.compile(r'^\[\s*(\d+)\].*?([0-9a-f-]{2}):\.,([0-9a-f]{4}) (.{24}).*?C=\$(\w{4}) X=\$(\w{4}) Y=\$(\w{4}) S=\$(\w{4}) P=(\S{9})')
rx02 = re.compile(r'^\[\s*(\d+)\].*?([0-9a-f-]{2}):\.,([0-9a-f]{4}) (.{24}).*?A=\$(\w\w) X=\$(\w\w) Y=\$(\w\w) S=\$(\w\w) P=(\S{8})')
def pbits(s, mask):
    v = 0
    for i, ch in enumerate(s):
        if ch != '-': v |= (0x100 if len(s) == 9 else 0x80) >> i
    # 9 letters: n v m x d i z c e -> bits 7..0 then E in bit 8 (our layout)
    if len(s) == 9:
        v = ((v >> 1) & 0xFF) | ((v & 1) << 8)
    return v & mask
E = []
proc = subprocess.Popen(['zstd', '-dc', emuf], stdout=subprocess.PIPE, text=True, errors='replace')
rx = rx816 if is816 else rx02
for line in proc.stdout:
    m = rx.match(line)
    if m:
        E.append((int(m.group(3), 16), int(m.group(5), 16), int(m.group(6), 16), int(m.group(7), 16), int(m.group(8), 16),
                  pbits(m.group(9), 0x1FF if is816 else 0xCF), m.group(2) + ':' + m.group(4).strip()))
        if len(E) >= maxe: break
proc.kill()
EP = [e[0] for e in E]
index = {}
for j in range(len(EP) - W):
    index.setdefault(tuple(EP[j:j+W]), []).append(j)
io = ie = 0; ndiv = 0; s_ok = False
keys = set()
print(f'{"65C816" if is816 else "65C02"}: ours {len(O)} instructions, emulator {len(E)}')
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
    if first_reg is not None:
        e = E[start_e + first_reg - start_o]; o = O[first_reg]
        keys.add('R%s:%04x' % (e[6][:2], e[0]))
        rtxt = f'; registers first differ at ours {first_reg} (emu {start_e + first_reg - start_o}: {e[6]}; ours {tuple(hex(x) for x in o[1:])} emu {tuple(hex(x) for x in e[1:6])})'
    else:
        rtxt = '; registers equal'
    print(f'identical PC sequence: ours [{start_o}, {io}) = emulator [{start_e}, {ie}), {io - start_o} instructions' + rtxt)
    if io >= len(O) or ie >= len(E): break
    ndiv += 1
    keys.add('D%s:%04x' % (E[ie-1][6][:2], E[ie-1][0]) if ie > 0 else 'D----')
    print(f'  PC divergence #{ndiv}: ours {io} PC={O[io][0]:04x} vs emulator {ie} PC={E[ie][0]:04x} (emulator at {ie-1}: PC={E[ie-1][0]:04x} {E[ie-1][6]})')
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
print('KEYS ' + ' '.join(sorted(keys)))
