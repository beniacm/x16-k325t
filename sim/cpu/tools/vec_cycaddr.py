#!/usr/bin/env python3
"""For one opcode, histogram of the address read in cycle K (relative to pc where useful):
python3 -I vec_cycaddr.py <vecdir> <op> <K> [ncycles]"""
import sys, struct, collections, os
d, op, K = sys.argv[1], int(sys.argv[2], 16), int(sys.argv[3])
want_n = int(sys.argv[4]) if len(sys.argv) > 4 else None
b = open(os.path.join(d, f"{op:02x}.bin"), 'rb').read(); p = 4; n = struct.unpack_from('<I', b, 0)[0]
h = collections.Counter()
for _ in range(n):
    pc0 = struct.unpack_from('<H', b, p)[0]; p += 7; nr = struct.unpack_from('<H', b, p)[0]; p += 2 + 3 * nr
    p += 7; nr = struct.unpack_from('<H', b, p)[0]; p += 2 + 3 * nr
    nc = b[p]; cyc = [struct.unpack_from('<HBB', b, p + 1 + 4 * i) for i in range(nc)]; p += 1 + 4 * nc
    if want_n and nc != want_n: continue
    if K < nc:
        a = cyc[K][0]
        rel = (a - pc0) & 0xffff
        key = f"pc+{rel}" if rel < 8 else f"{a:04x}"
        h[key + ('r' if cyc[K][2] else 'W')] += 1
print(h.most_common(8))
