#!/usr/bin/env python3
"""Verdicts for run_m3_tests.sh (system python, -I).  python3 -I check_m3.py RUNS_DIR"""
import sys, os, re, glob
runs = sys.argv[1]
fails = 0
def ev(name):
    return [l.rstrip('\n') for l in open(f'{runs}/{name}/events.txt')]
def screen(name, tag):
    f = sorted(glob.glob(f'{runs}/{name}/{tag}_f*.txt'))
    return open(f[-1]).read().split('\n') if f else []
def result_after(lines, pat, k=1):
    for i, l in enumerate(lines):
        if pat in l and i + 1 < len(lines): return ' '.join(lines[i + 1:i + 1 + k])
    return ''
def check(ok, what):
    global fails
    print(('PASS ' if ok else 'FAIL ') + what)
    if not ok: fails += 1
def ints(s): return [int(x) for x in re.findall(r'-?\d+', s)]

for name, want in (('snes', [137, 2304, -1, -1]), ('snes2', [0, -1, -1, 1568]), ('snes_none', [-1, -1, -1, -1])):
    got = ints(result_after(screen(name, 'cmd0'), 'JOY(1)'))
    check(got == want, f'{name}: JOY(1..4) = {got}, expected {want}')

e = ev('nv_a')
check(any('nv_dirty 1' in l for l in e), 'nv_a: the KERNAL / I2CPOKE writes set nv_dirty')
got = ints(result_after(screen('nv_a', 'cmd2'), 'PRINT I2CPEEK'))
check(got == [3, 64], f'nv_a: I2CPEEK($6F,$41 / $43) = {got}, expected [3, 64] (profile 0: mode 3, HSCALE 64)')
nva = open(f'{runs}/nv_a.bin', 'rb').read()
ck = (sum(nva[0x20:0x3F]) & 255) == nva[0x3F]
check(nva[0x21] == 3 and nva[0x23] == 64 and ck, f'nv_a: saved bytes $41 = {nva[0x21]}, $43 = {nva[0x23]}, checksum ok = {ck}')
e = ev('nv_b')
pre = [l for l in e if 'nv_preloaded' in l]
check(bool(pre) and pre[0].endswith('nv_dirty 0'), f'nv_b: preload leaves nv_dirty 0 ({pre[0] if pre else "no preload event"})')
check(not any('nv_dirty 1' in l for l in e), 'nv_b: the KERNAL found a valid profile (no NVRAM write during boot)')
got = ints(result_after(screen('nv_b', 'cmd0'), 'PEEK'))
check(got == [64], f'nv_b: DC_HSCALE after boot = {got}, expected [64] (40 columns from the preloaded profile)')
check(open(f'{runs}/nv_b.bin', 'rb').read() == nva, 'nv_b: NVRAM read back equals the preloaded bytes')
got = ints(result_after(screen('nv_c', 'cmd0'), 'PEEK'))
check(got == [128], f'nv_c (control, no preload): DC_HSCALE = {got}, expected [128]')

e = ev('smc')
def idx(pat): return [i for i, l in enumerate(e) if pat in l]
cmd = {int(l.split()[5]): i for i, l in enumerate(e) if re.search(r' CMD \d', l)}
done = {int(l.split()[5]): (i, l) for i, l in enumerate(e) if ' CMD_done ' in l}
n, r, p = idx('smc_nmi_req'), idx('smc_reset_req'), idx('smc_poweroff')
check(len(n) == 1 and cmd[0] < n[0] < cmd[1], f'smc: one NMI event, during "I2CPOKE $42,3,0" ({len(n)})')
check(len(r) == 1 and cmd[2] < r[0] < cmd[3], f'smc: one reset event, during RESET ({len(r)})')
check(len(p) == 1 and cmd[4] < p[0], f'smc: one power-off event, during POWEROFF ({len(p)})')
s2 = screen('smc', 'cmd2')
check(any('BASIC V2' in l for l in s2) and 'TIMEOUT' not in done[2][1], 'smc: RESET restarts the machine (banner, READY)')
check(ints(result_after(screen('smc', 'cmd3'), '2+2')) == [4], 'smc: BASIC works after the reset (PRINT 2+2 = 4)')
check(ints(result_after(screen('smc', 'cmd1'), '1+1')) == [2], 'smc: BASIC works after the NMI (PRINT 1+1 = 2)')

s = screen('prg', 'cmd2'); check(any('10 PRINT6*7+100' in l for l in s), 'prg: LIST shows the program written through the RAM port')
check(ints(result_after(screen('prg', 'cmd3'), 'RUN')) == [142], 'prg: RUN prints 142')
check(ints(result_after(screen('prg', 'cmd5'), 'BANK5', 2)) == [169, 96, 42], 'prg: banked RAM bank 5 reads A9 .. 60 (BASIC BANK 5) and the routine there (SYS $A000) stores 42')
e = ev('prg'); h = [l for l in e if 'halted after' in l]
check(len(h) == 3 and all(int(l.split()[6]) < 64 for l in h), f'prg: three halts, each within 64 clk16 ({[int(l.split()[6]) for l in h]})')
e = ev('rst')
for k, want, pat in ((1, 9, 'PRINT 3*3'), (5, 16, 'PRINT 4*4'), (8, 25, 'PRINT 5*5')):
    check(ints(result_after(screen('rst', f'cmd{k}'), pat)) == [want], f'rst: after reset_in #{(k + 2) // 3} BASIC answers {want}')
for k in (0, 4, 7):
    check(any('BASIC V2' in l for l in screen('rst', f'cmd{k}')), f'rst: reset_in at cmd {k} cold-starts (banner)')
for name, want in (('ram512', '512K HIGH RAM'), ('ram1024', '1024K HIGH RAM')):
    s = screen(name, 'ready')
    check(any(want in l for l in s), f'{name}: banner "{want}"' + ('' if any(want in l for l in s) else f' (got {[l for l in s if "HIGH RAM" in l]})'))
print('ALL PASS' if fails == 0 else f'{fails} FAILED')
sys.exit(1 if fails else 0)
