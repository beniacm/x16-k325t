#!/bin/bash
# make_card.sh <out.img> -- a 32 MiB SD card image for sim/x16b: MBR with one FAT32 partition (type 0C) at
# sector 2048, holding HELLO.PRG (10 PRINT "HELLO") in its root.  Needs mkfs.fat (dosfstools) and mtools.
# Run the bench with X16B_SD=<out.img> (X16B_SD_FILE defaults to HELLO.PRG).
set -e
OUT=${1:?usage: make_card.sh <out.img>}
mkdir -p "$(dirname "$OUT")"; rm -f "$OUT"; truncate -s 32M "$OUT"
python3 -I - "$OUT" <<'PY'
import struct, sys
p = sys.argv[1]
mbr = bytearray(512)
start, total = 2048, 32 * 2048
mbr[446:462] = bytes([0, 0, 0, 0, 0x0C, 0, 0, 0]) + struct.pack('<II', start, total - start)
mbr[510:512] = b'\x55\xaa'
with open(p, 'r+b') as f:
    f.write(mbr)
PY
mkfs.fat -F 32 -s 1 -S 512 -n X16CARD --offset=2048 "$OUT" $(( (32 * 2048 - 2048) / 2 )) > /dev/null 2>&1
PRG=$(mktemp); trap 'rm -f "$PRG"' EXIT
# 10 PRINT "HELLO" at $0801: link $080E, line 10, PRINT token $99, "HELLO", end of line, end of program
printf '\x01\x08\x0e\x08\x0a\x00\x99\x22HELLO\x22\x00\x00\x00' > "$PRG"
MTOOLS_SKIP_CHECK=1 mcopy -i "$OUT@@$((2048 * 512))" "$PRG" ::/HELLO.PRG
echo "made $OUT (FAT32 at sector 2048, HELLO.PRG)"
