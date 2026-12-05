#!/bin/bash
# Offline test of x16part.py on a synthetic MEGA65-style card (2 GiB sparse file; no root needed):
# p1 FAT32 made like the MEGA65's FDISK (568 reserved sectors, 8 sectors/cluster, backup boot 6),
# p2 type 41.  Steps: shrink -> add p3 -> format -> fill, each checked (fsck.vfat -n on a copy of the
# partition, file manifest with md5 before = after, p2 + sectors 1..2047 unchanged), then undo
# restores the p1 region byte for byte.  Controls: shrinking below a used cluster, an undo after a
# later change, a BPB / MBR mismatch must all be REFUSED.
# Usage: test_x16part.sh <work dir>
set -e
X="$(cd "$(dirname "$0")/.." && pwd)/x16part.py"
T="$1"; [ -n "$T" ] || { echo "usage: $0 <work dir>"; exit 2; }
rm -rf "$T"; mkdir -p "$T/files"; cd "$T"
export MTOOLS_SKIP_CHECK=1
fails=0
ok()   { echo "  ok    $*"; }
bad()  { echo "  FAIL  $*"; fails=$((fails + 1)); }
check() { if eval "$1"; then ok "$2"; else bad "$2"; fi; }
py()   { python3 -I "$X" "$@"; }

echo "== synthetic card"
truncate -s 2G card.img
python3 -I - <<'EOF'
import struct
m = bytearray(512)
def ent(i, t, s, l): m[446+16*i:462+16*i] = bytes([0, 0, 0, 0, t, 0, 0, 0]) + struct.pack('<II', s, l)
ent(0, 0x0C, 2048, 3000000); ent(1, 0x41, 3100000, 1000000); m[510:512] = b'\x55\xaa'
f = open('card.img', 'r+b'); f.write(m); f.seek(3100000 * 512); f.write(b'SYSPART!' * 64)
EOF
mkfs.fat -F 32 -S 512 -s 8 -f 2 -R 568 -b 6 -n MEGA65 --offset=2048 card.img 1500000 >/dev/null 2>&1
python3 -I - <<'EOF'
import struct
f = open('card.img', 'r+b')                             # MBR length = BPB total, as the MEGA65's FDISK
f.seek(2048 * 512 + 32); tot = f.read(4); f.seek(446 + 12); f.write(tot)
EOF
for i in $(seq 1 40); do head -c $((i * 300000)) /dev/urandom > files/F$i.BIN; done
O=card.img@@$((2048 * 512))
mmd -i $O ::/SUB; mcopy -i $O files/F1*.BIN ::/; mcopy -i $O files/F2*.BIN ::/SUB/
mdel -i $O ::/F12.BIN; mcopy -i $O files/F3*.BIN ::/
py manifest card.img p1 --out before_p1.txt >/dev/null
dd if=card.img of=p1_before.img bs=512 skip=2048 count=3000000 status=none
head -c 512 card.img > mbr_before.bin
outside() { python3 -I - <<'EOF'
import hashlib
f = open('card.img', 'rb'); f.seek(3100000 * 512); print(hashlib.sha256(f.read(1000000 * 512)).hexdigest())
f.seek(512); print(hashlib.sha256(f.read(512 * 2047)).hexdigest())
EOF
}
outside > outside_before.txt
check "fsck.vfat -n p1_before.img >/dev/null" "p1 clean before"

echo "== controls (must be refused, nothing written)"
cp --sparse=always card.img ctl.img
check "! py shrink ctl.img --p1-sectors 409600 --save sctl --apply 2>/dev/null" "shrink below a used cluster refused"
check "cmp -s card.img ctl.img" "  ... card unchanged"
python3 -I - <<'EOF'
import struct
f = open('ctl.img', 'r+b'); f.seek(2048 * 512 + 32); f.write(struct.pack('<I', 2999999))
EOF
check "! py shrink ctl.img --p1-sectors 1001472 --save sctl2 --apply 2>/dev/null" "BPB total != MBR length refused"
rm -f ctl.img

echo "== shrink"
py shrink card.img --p1-sectors 1001472 >/dev/null
check "cmp -s p1_before.img <(dd if=card.img bs=512 skip=2048 count=3000000 status=none)" "dry run wrote nothing"
py shrink card.img --p1-sectors 1001472 --save save --apply | tail -1
dd if=card.img of=p1_after.img bs=512 skip=2048 count=1001472 status=none
check "fsck.vfat -n p1_after.img >/dev/null" "fsck.vfat -n clean after the shrink (bad marks past the end are ignored)"
py manifest card.img p1 --out after_p1.txt >/dev/null
check "cmp -s before_p1.txt after_p1.txt" "every p1 file identical (names, sizes, md5)"

echo "== add p3, format, fill"
py addp3 card.img --save save --apply | tail -1
py format card.img --save save --apply | tail -1
py fill card.img files/F1.BIN files/F2.BIN --apply >/dev/null
py manifest card.img x16 > x16.txt
check "grep -q 'F /F1.BIN 300000' x16.txt && grep -q 'F /F2.BIN 600000' x16.txt" "files on the X16 card"
python3 -I - <<'EOF'
import struct
f = open('card.img', 'rb'); m = f.read(512); s, l = struct.unpack('<II', m[486:494])   # MBR entry 3
assert m[482] == 0xDA, 'entry 3 is not the X16 partition'
f.seek(s * 512); inner = f.read(512); a, b = struct.unpack('<II', inner[454:462])   # its entry 1
assert inner[450] == 0x0C and a == 2048, 'p3 sector 0: no FAT32 entry at 2048'
g = open('x16fs.img', 'wb'); f.seek((s + a) * 512); g.write(f.read(b * 512))
EOF
check "fsck.vfat -n x16fs.img >/dev/null" "X16 FAT32 clean (fsck.vfat -n)"
py manifest card.img p1 --out after2_p1.txt >/dev/null
check "cmp -s before_p1.txt after2_p1.txt" "p1 files still identical"
outside > outside_after.txt
check "cmp -s outside_before.txt outside_after.txt" "p2 (system partition) and sectors 1..2047 unchanged"

echo "== undo"
cp --sparse=always card.img card_u.img
check "! py undo save --dev card_u.img --apply >/dev/null 2>&1" "undo refuses: the X16 card changed after format (files put)"
py undo save --dev card_u.img --apply --force | tail -1
check "cmp -s mbr_before.bin <(head -c 512 card_u.img)" "undo --force: MBR identical to before"
check "cmp -s <(head -c $(((568 + 2 * 2928) * 512)) p1_before.img) <(dd if=card_u.img bs=512 skip=2048 count=$((568 + 2 * 2928)) status=none)" "  ... p1 boot sectors, FSInfo and both FATs identical to before"
check "py manifest card_u.img p1 --out undo1_p1.txt >/dev/null && cmp -s before_p1.txt undo1_p1.txt" "  ... p1 files identical (the X16 files' data stays behind in free p1 clusters)"
check "python3 -I -c \"import sys; d=open('card_u.img','rb').read(512); sys.exit(d[478:494]!=bytes(16))\"" "MBR entry 3 empty again"
cp --sparse=always card.img card_u2.img
check "py undo save --dev card_u2.img --steps shrink,addp3 --apply | tail -1" "undo --steps shrink,addp3 runs"
check "cmp -s mbr_before.bin <(head -c 512 card_u2.img)" "  ... MBR identical to before"
check "cmp -s <(head -c $(((568 + 2 * 2928) * 512)) p1_before.img) <(dd if=card_u2.img bs=512 skip=2048 count=$((568 + 2 * 2928)) status=none)" "  ... p1 boot sectors, FSInfo and both FATs identical to before"
check "py manifest card_u2.img p1 --out undo2_p1.txt >/dev/null && cmp -s before_p1.txt undo2_p1.txt" "  ... p1 files identical"
dd if=card_u2.img of=p1_u2.img bs=512 skip=2048 count=3000000 status=none
check "fsck.vfat -n p1_u2.img >/dev/null" "  ... and fsck.vfat -n clean"
rm -f card_u.img card_u2.img p1_*.img x16fs.img
echo "TEST_X16PART $([ $fails = 0 ] && echo PASS || echo FAIL) ($fails failures)"
exit $((fails > 0))
