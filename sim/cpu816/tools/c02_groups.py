"""Criteria row S3: split the 65C02-on-816 results into group (a) (same instruction on the 65C02 and the
65C816) and group (b) (differs by design), fixed before the run:
  Rockwell: RMBn $07-$77, SMBn $87-$F7, BBRn $0F-$7F, BBSn $8F-$FF
  65C02 undefined opcodes (NOPs), real instructions on the 65C816: $02 $22 $42 $62 $82 $C2 $E2, $x3, $xB
  (except $CB / $DB), $44 $54 $D4 $F4 $5C $DC $FC;  WAI $CB / STP $DB (no vectors).
usage: python3 -I c02_groups.py result.txt [rom_opcodes.txt]"""
import sys
b = set()
for n in range(16):
    b |= {n * 16 + 7, n * 16 + 15, n * 16 + 3, n * 16 + 11}
b |= {0x02, 0x22, 0x42, 0x62, 0x82, 0xC2, 0xE2, 0x44, 0x54, 0xD4, 0xF4, 0x5C, 0xDC, 0xFC}
rom = None
if len(sys.argv) > 2:
    rom = {int(x, 16) for x in open(sys.argv[2]).read().split()}
fa = fb = 0; bad = []; bcd = []
rows = [l.split() for l in open(sys.argv[1]) if l.strip()]
seen = set()
for r in rows:
    op = int(r[0], 16); seen.add(op)
    fails = int(r[5])
    rest = ' '.join(r[6:])
    nonbcd = fails - sum(int(x.split('=')[1]) for x in r[6:] if x.startswith('bcd_invalid_fail='))
    if op in b:
        fb += 1; continue
    fa += 1
    if nonbcd:
        bad.append('%02x %s' % (op, rest))
    if 'bcd_invalid_fail' in rest:
        bcd.append('%02x %s' % (op, [x for x in r[6:] if x.startswith('bcd')][0]))
missing = [op for op in range(256) if op not in b and op not in seen]
print('group (a): %d opcodes run (%d expected), group (b): %d files skipped by design' % (fa, 256 - len(b), fb))
print('group (a) opcodes with a failure other than invalid BCD: %d' % len(bad))
for l in bad: print('  ' + l)
print('invalid-BCD failures (reported, not judged):')
for l in bcd: print('  ' + l)
if missing: print('MISSING vector files for group (a):', ' '.join('%02x' % m for m in missing))
if rom is not None:
    ra = sorted(rom - b); rb = sorted(rom & b)
    print('ROM-executed opcodes: %d in group (a), %d in group (b): %s' % (len(ra), len(rb), ' '.join('%02x' % o for o in rb)))
    rbad = [l for l in bad if int(l[:2], 16) in rom]
    print('ROM-executed group (a) opcodes with a non-BCD failure: %d %s' % (len(rbad), rbad))
print('S3 group (a): %s' % ('PASS' if not bad and not missing else 'FAIL'))
