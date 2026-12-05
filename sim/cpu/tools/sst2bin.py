# Convert one SingleStepTests 65x02 JSON file into the compact binary read by our bench.
# usage: python3 -I sst2bin.py in.json out.bin
# Layout (little endian): u32 count; per test:
#   initial: u16 pc, u8 s a x y p, u16 nram, nram*(u16 addr, u8 val)
#   final:   same layout
#   u8 ncycles, ncycles*(u16 addr, u8 val, u8 kind)   kind 1 = read, 0 = write
import sys, json, struct
tests = json.load(open(sys.argv[1]))
out = bytearray(struct.pack('<I', len(tests)))
def state(st):
    b = struct.pack('<HBBBBBH', st['pc'], st['s'], st['a'], st['x'], st['y'], st['p'], len(st['ram']))
    for a, v in st['ram']:
        b += struct.pack('<HB', a, v)
    return b
for t in tests:
    out += state(t['initial']) + state(t['final'])
    cyc = t['cycles']
    assert len(cyc) < 256
    out += struct.pack('<B', len(cyc))
    for a, v, k in cyc:
        assert k in ('read', 'write'), k
        out += struct.pack('<HBB', a, v, 1 if k == 'read' else 0)
open(sys.argv[2], 'wb').write(out)
print(sys.argv[1], len(tests), len(out))
