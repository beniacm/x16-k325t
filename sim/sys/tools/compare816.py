#!/usr/bin/env python3
"""Criteria row S8: compare the KEYS of the 65C816 walk with those of the 65C02 walk (trace_walk816.py outputs).
Every 816 key whose (bank, PC) is not among the 65C02 keys is listed with its ROM routine (nearest non-local
label in the bank's .sym file) and the 65C02 keys in the same routine, for the "same routine invocation" part of
the criterion.  usage: python3 -I compare816.py walk816.txt walk02.txt <dir with the R49 *.sym files>"""
import sys, re, bisect, os
k8 = set(open(sys.argv[1]).read().split('KEYS ')[1].split())
k2 = set(open(sys.argv[2]).read().split('KEYS ')[1].split())
symdir = sys.argv[3]
banks = {'00': 'kernal', '01': 'keymap', '02': 'dos', '03': 'fat32', '04': 'basic', '05': 'monitor', '06': 'charset',
         '07': 'diag', '08': 'graph', '09': 'demo', '0a': 'audio', '0b': 'util', '0c': 'bannex'}
tabs = {}
def table(b):
    if b not in tabs:
        t = []
        for name in ([banks[b]] if b in banks else ['kernal']):
            fn = os.path.join(symdir, name + '.sym')
            if os.path.exists(fn):
                for l in open(fn):
                    m = re.match(r'al 00([0-9A-F]{4}) \.(\S+)', l)
                    if m and not m.group(2).startswith('@'): t.append((int(m.group(1), 16), m.group(2)))
        t.sort(); tabs[b] = t
    return tabs[b]
def routine(k):
    b, pc = k[1:3], int(k[4:], 16)
    t = table(b if b != '--' else '00')
    i = bisect.bisect_right([a for a, _ in t], pc) - 1
    return '%s %s' % (b, t[i][1] if i >= 0 else '?')
pcs2 = {k[1:] for k in k2}
r2 = {}
for k in k2: r2.setdefault(routine(k), []).append(k)
un = [k for k in sorted(k8) if k[1:] not in pcs2]
print('65C816 keys %d, 65C02 keys %d, 816 keys not in the 65C02 list: %d' % (len(k8), len(k2), len(un)))
for k in un:
    print('  %s  routine %s  65C02 keys in that routine: %s' % (k, routine(k), ' '.join(sorted(r2.get(routine(k), []))) or 'none'))
