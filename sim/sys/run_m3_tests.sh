#!/bin/bash
# Parallel-side directed tests on the full machine (SYS_SCRIPT=3): SNES pads, NVRAM persistence over a
# "power cycle", SMC events, banked RAM size, plus the audio-mix unit test.  One simulation at a time,
# nice 19.  Builds (TAG): m3 (defaults), m3r128 (RAM_BANKS=128).  Results: $RUNS/<test>/events.txt and the
# verdicts of tools/check_m3.py.
set -e
HERE=$(cd "$(dirname "$0")" && pwd)
SYSIM=${SYSIM:-$(cd "$HERE/../.." && pwd)/sim/out/sysim}
RUNS=$SYSIM/runs/m3; mkdir -p "$RUNS"
SD=${SD:?set SD to an SD card image (MBR + FAT32; e.g. sim/x16b/make_card.sh)}
if [ -z "$NOBUILD" ]; then
  TAG=m3 OPT_CFLAGS="-O3 -march=native" "$HERE/build.sh"
  TAG=m3r128 VDEFS="-GRAM_BANKS=128" OPT_CFLAGS="-O3 -march=native" "$HERE/build.sh"
fi
run() {   # name binary max_s env...
  local name=$1 bin=$2 max=$3; shift 3
  rm -rf "$RUNS/$name"; mkdir -p "$RUNS/$name"
  env SYS_OUT="$RUNS/$name" SYS_MAX_S=$max SYS_SCRIPT=3 SYS_KEY_GAP=2000 SYS_SD="$SD" "$@" \
      nice -n 19 "$SYSIM/obj_$bin/Vx16_sys" > "$RUNS/$name/log.txt" 2>&1
}
J='PRINT JOY(1);JOY(2);JOY(3);JOY(4)'
# 1. SNES: pad 1 = B + Up + Right (137), pad 2 = A + R (2304), pads 3 / 4 absent (-1)
run snes      m3 2.0 SYS_SNES_PRESENT=3 SYS_SNES_BTN0=0x091 SYS_SNES_BTN1=0x900 SYS_CMDS="$J"
#    pad 1 present with nothing pressed (0), pad 4 = X + L + Select (1024 + 512 + 32 = 1568)
run snes2     m3 2.0 SYS_SNES_PRESENT=9 SYS_SNES_BTN0=0 SYS_SNES_BTN3=0x604 SYS_CMDS="$J"
#    control: no pad present (as before this change): all -1
run snes_none m3 2.0 SYS_SNES_BTN0=0x091 SYS_CMDS="$J"
# 2. NVRAM: run A sets screen mode 3 (40x30) in profile 0 with a valid checksum and saves the 64 bytes;
#    run B preloads them and must boot in 40 columns (DC_HSCALE = 64); control C (no preload) = 128
NV1='I2CPOKE$6F,$41,3:I2CPOKE$6F,$43,64:I2CPOKE$6F,$44,64'          # profile 0: mode 3 (40x30), HSCALE / VSCALE 64
NV2='S=0:FORI=64TO94:S=S+I2CPEEK($6F,I):NEXT:I2CPOKE$6F,95,SAND255'   # the KERNAL's checksum at $5F
run nv_a      m3 8.0 SYS_CMDS="$NV1|$NV2|PRINT I2CPEEK(\$6F,\$41);I2CPEEK(\$6F,\$43)" SYS_NV_SAVE="$RUNS/nv_a.bin"
run nv_b      m3 2.0 SYS_NV_LOAD="$RUNS/nv_a.bin" SYS_NV_SAVE="$RUNS/nv_b.bin" SYS_CMDS='PRINT PEEK($9F2A)'
run nv_c      m3 2.0 SYS_CMDS='PRINT PEEK($9F2A)'
# 3. SMC: NMI ($03 $00), RESET, POWEROFF: one event each, the machine resets on RESET
run smc       m3 6.0 SYS_CMD_TIMEOUT=120 SYS_CMDS='I2CPOKE $42,3,0|PRINT 1+1|RESET|PRINT 2+2|POWEROFF'
# 4. CPU halt + RAM port: a BASIC program at $0801 (10 PRINT6*7+100) with VARTAB / ARYTAB / STREND, LIST, RUN;
#    LDA #42 / STA $0400 / RTS into bank 5 at $A000, read back and called from BASIC
run prg       m3 7.0 SYS_CMDS='@W 0x0801 0E080A009936AC37AA313030000000|@W 0x03E1 100810081008|LIST|RUN|@W 0x1A000 A92A8D000460|BANK5:PRINTPEEK($A000);PEEK($A005):SYS$A000:BANK1:PRINTPEEK(1024)'
# 5. reset_in at READY, in a running program that changes the RAM bank (BASIC runs in ROM bank 4), in the monitor
run rst       m3 7.0 SYS_CMD_TIMEOUT=60 SYS_CMDS='@RESET 2000|PRINT 3*3|10 POKE 0,7:GOTO 10|RUN|@RESET 2000|PRINT 4*4|SYS 65280|@RESET 2000|PRINT 5*5'
# 6. banked RAM size: banner
run ram512    m3     1.0
run ram1024   m3r128 1.0
python3 -I "$HERE/tools/check_m3.py" "$RUNS"
# 7. audio mix unit test and its failing control
MIX_SHIFT=3 "$HERE/build_mix.sh"
if MIX_SHIFT=2 "$HERE/build_mix.sh" > "$SYSIM/obj_mix2.out" 2>&1; then echo "CONTROL MIX_SHIFT=2: unexpected PASS"; exit 1
else echo "control MIX_SHIFT=2: FAIL as expected ($(tail -1 "$SYSIM/obj_mix2.out"))"; fi
