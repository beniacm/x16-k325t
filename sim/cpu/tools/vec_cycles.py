#!/usr/bin/env python3
"""Cycle-count histogram per opcode from the converted SST vectors: python3 -I vec_cycles.py <vecdir> [ops]"""
import sys, struct, collections, os
d = sys.argv[1]
ops = [int(x, 16) for x in sys.argv[2].split(',')] if len(sys.argv) > 2 else range(256)
for op in ops:
    fn = os.path.join(d, f"{op:02x}.bin")
    if not os.path.exists(fn): print(f"{op:02x} no vectors"); continue
    b = open(fn, 'rb').read(); p = 4; n = struct.unpack_from('<I', b, 0)[0]
    h = collections.Counter(); length = collections.Counter()
    for _ in range(n):
        pc0 = struct.unpack_from('<H', b, p)[0]
        p += 7; nr = struct.unpack_from('<H', b, p)[0]; p += 2 + 3 * nr
        pc1 = struct.unpack_from('<H', b, p)[0]
        p += 7; nr = struct.unpack_from('<H', b, p)[0]; p += 2 + 3 * nr
        nc = b[p]; p += 1 + 4 * nc
        h[nc] += 1; length[(pc1 - pc0) & 0xffff] += 1
    print(f"{op:02x} cycles {dict(sorted(h.items()))} pc_delta(top3) {length.most_common(3)}")
