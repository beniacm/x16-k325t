#!/usr/bin/env python3
"""ROM image -> $readmemh file (one byte per line): python3 -I bin2hex.py rom.bin out.hex"""
import sys
d = open(sys.argv[1], 'rb').read()
with open(sys.argv[2], 'w') as f:
    f.write('\n'.join(f'{b:02x}' for b in d) + '\n')
print(f'{len(d)} bytes -> {sys.argv[2]}')
