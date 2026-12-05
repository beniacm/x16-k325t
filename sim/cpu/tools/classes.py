#!/usr/bin/env python3
"""One-line class summary per report: python3 -I classes.py report...
pass = all three; S/C/T = opcodes with any final-state / cycle-count / bus-trace failure;
FR = opcodes with a foreign read (an address the W65C02S does not access in that instruction);
WD = opcodes whose write sequence differs."""
import sys, re
for fn in sys.argv[1:]:
    ops = {}
    for line in open(fn):
        m = re.match(r'OP (\w\w) cases (\d+) state_fail (\d+) cycle_fail (\d+) trace_fail (\d+) any_fail (\d+) timeouts (\d+) preamble_fail (\d+) foreign_read (\d+) write_diff (\d+)', line)
        if m: ops[int(m.group(1), 16)] = [int(x) for x in m.groups()[1:]]
    n = len(ops); p = sum(1 for v in ops.values() if v[4] == 0)
    S = sorted(o for o, v in ops.items() if v[1]); C = sorted(o for o, v in ops.items() if v[2])
    T = sorted(o for o, v in ops.items() if v[3]); FR = sorted(o for o, v in ops.items() if v[7]); WD = sorted(o for o, v in ops.items() if v[8])
    cases = sum(v[0] for v in ops.values())
    print(f"{fn}: ops {n} cases/op {cases // max(n,1)} pass {p}  S {len(S)}  C {len(C)}  T {len(T)}  FR {len(FR)}  WD {len(WD)}")
    for name, l in (('S', S), ('C', C), ('WD', WD)):
        print(f"   {name}: " + ' '.join(f"{o:02x}" for o in l))
