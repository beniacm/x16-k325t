#!/usr/bin/env python3
"""Convert one SingleStepTests/65816 v1 JSON file (data only) into the compact binary read by
sim/cpu816/tb_sst816.cpp.  Run with python3 -I.

usage: sst816_convert.py <in.json> <out.bin> [limit]

Format (little endian):
  header  'S816' u8 version=1 u8 opcode u8 emulation(0/1) u8 pad u32 ncases
  case    state initial, state final, u16 n_iram, n_iram x u32, u16 n_fram, n_fram x u32,
          u16 ncyc, ncyc x (u32 addr24|flags<<24, u16 data (0x100 = null))
  state   u16 pc, u16 s, u8 p, u16 a, u16 x, u16 y, u8 dbr, u16 d, u8 pbr, u8 e   (16 bytes)
  ram     u32 = addr24 | value << 24
  flags   bit0 d(VDA) bit1 p(VPA) bit2 v(VPB) bit3 read bit4 e bit5 m bit6 x bit7 l(MLB)
"""
import json, struct, sys

def state(s):
    return struct.pack('<HHBHHHBHBB', s['pc'], s['s'], s['p'], s['a'], s['x'], s['y'],
                       s['dbr'], s['d'], s['pbr'], s['e'])

def ram(lst):
    out = struct.pack('<H', len(lst))
    for a, v in lst:
        assert 0 <= a < (1 << 24) and 0 <= v < 256
        out += struct.pack('<I', a | (v << 24))
    return out

def flags(f):
    assert len(f) == 8, f
    b = 0
    b |= (f[0] == 'd') << 0
    b |= (f[1] == 'p') << 1
    b |= (f[2] == 'v') << 2
    assert f[3] in 'rw', f
    b |= (f[3] == 'r') << 3
    b |= (f[4] == 'e') << 4
    b |= (f[5] == 'm') << 5
    b |= (f[6] == 'x') << 6
    b |= (f[7] == 'l') << 7
    return b

def main():
    src, dst = sys.argv[1], sys.argv[2]
    limit = int(sys.argv[3]) if len(sys.argv) > 3 else 1000
    data = json.load(open(src))
    name0 = data[0]['name'].split()
    op = int(name0[0], 16); emu = 1 if name0[1] == 'e' else 0
    cases = data[:limit]
    out = bytearray(b'S816' + struct.pack('<BBBBI', 1, op, emu, 0, len(cases)))
    for t in cases:
        nm = t['name'].split()
        assert int(nm[0], 16) == op and (nm[1] == 'e') == bool(emu), t['name']
        out += state(t['initial']) + state(t['final'])
        out += ram(t['initial']['ram']) + ram(t['final']['ram'])
        cyc = t['cycles']
        out += struct.pack('<H', len(cyc))
        for a, v, f in cyc:
            out += struct.pack('<IH', (a & 0xFFFFFF) | (flags(f) << 24), 0x100 if v is None else v)
    open(dst, 'wb').write(out)
    print(f'{src.split("/")[-1]}: op {op:02x} {"e" if emu else "n"} {len(cases)} of {len(data)} cases -> {len(out)} bytes')

if __name__ == '__main__':
    main()
