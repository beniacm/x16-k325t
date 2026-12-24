#!/bin/bash
# B2BTEST in the machine simulation: consecutive VERA accesses at every CPU speed (doc/vera_port.md).
# Usage: run.sh <Vx16_sys of sim/sys/build.sh with CPU816=1 TURBO=1 TURBO_K=4> <out dir> <cpu: 0 = 65C02, 1 = 65C816> <speed 0..3> [passes]
# Prints the result block ($0400): PEEKs typed after the program ended.
set -e
HERE=$(cd "$(dirname "$0")" && pwd); B=$(realpath "$1"); O=$2; P=${5:-16}; mkdir -p "$O"; cd "$O"
ca65 --cpu 65816 -o b2btest.o "$HERE/b2btest.s"
ld65 -C "$HERE/../c816/n816test.cfg" -o B2BTEST.PRG b2btest.o
HEX=$(tail -c +3 B2BTEST.PRG | xxd -p | tr -d '\n')
SYS_OUT=. SYS_CPU816=$3 SYS_SCRIPT=3 SYS_MAX_S=${MAXS:-3} SYS_KEY_GAP=48000 SYS_CMD_TIMEOUT=200 \
SYS_CMDS="@SPEED $4|@W 0x0801 $HEX|@W 0x04f0 $(printf %02x $((P & 255)))$(printf %02x $((P >> 8)))|SYS 2061|FOR I=1024 TO 1053:PRINT PEEK(I);:NEXT|FOR I=1056 TO 1077:PRINT PEEK(I);:NEXT" \
nice -n 19 "$B" > run.log 2>&1
grep -a "CMD_done\|END" events.txt | cut -d' ' -f1,5- | tail -n 5
