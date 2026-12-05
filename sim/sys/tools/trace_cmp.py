#!/usr/bin/env python3
"""Compare the bench's instruction log (trace.bin: pc lo/hi, A, X, Y, S, P, ROM bank per instruction)
with an x16emu -trace text log (zstd). Prints the first divergence with context.
python3 -I trace_cmp.py trace.bin emu_trace.txt.zst [max] [skip_emu_regex]"""
import sys, re, subprocess
binf, emuf = sys.argv[1], sys.argv[2]
mx = int(sys.argv[3]) if len(sys.argv) > 3 else 10**9
ours = open(binf, 'rb').read()
n_ours = len(ours) // 8
pipe = subprocess.Popen(['zstd', '-dc', emuf], stdout=subprocess.PIPE, text=True, errors='replace')
rx = re.compile(r'^\[\s*(\d+)\].*?([0-9a-f-]{2}):\.,([0-9a-f]{4}) .*?A=\$(\w\w) X=\$(\w\w) Y=\$(\w\w) S=\$(\w\w) P=(\S{8})')
def pbits(s):
    v = 0
    for i, ch in enumerate(s):
        if ch != '-': v |= 0x80 >> i
    return v
hist = []
i = 0
s_valid = False
reg_div = False
pc_only = '--pc-after-reg' in sys.argv
for line in pipe.stdout:
    m = rx.match(line)
    if not m: continue
    if i >= n_ours or i >= mx: break
    n, bank, pc, a, x, y, s, p = m.groups()
    e = (int(pc, 16), int(a, 16), int(x, 16), int(y, 16), int(s, 16), pbits(p) & 0xCF)
    r = ours[8*i:8*i+8]
    o = (r[0] | r[1] << 8, r[2], r[3], r[4], r[5], r[6] & 0xCF)
    if not s_valid:   # S after reset is not defined on the 65C02 (emulator: $FD); compare after the first TXS
        e = e[:4] + (0,) + e[5:]; o = o[:4] + (0,) + o[5:]
    if ' txs ' in line: s_valid = True
    hist.append((i, line.strip()[:110], o))
    if len(hist) > 12: hist.pop(0)
    if (e != o and not reg_div) or (reg_div and e[0] != o[0]):
        print(f'FIRST {"REGISTER" if not reg_div else "PC"} DIVERGENCE at instruction {i}')
        for (k, l, oo) in hist:
            print(f'  emu: {l}')
            print(f'  ours[{k}]: PC={oo[0]:04x} A={oo[1]:02x} X={oo[2]:02x} Y={oo[3]:02x} S={oo[4]:02x} P={oo[5]:02x}')
        print(f'  fields emu {["%x" % v for v in e]} ours {["%x" % v for v in o]}')
        if reg_div or not pc_only: pipe.kill(); sys.exit(1)
        reg_div = True
        print('  (continuing with PC-only comparison)')
    i += 1
pipe.kill()
print(f'no divergence in {i} instructions (ours has {n_ours})')
