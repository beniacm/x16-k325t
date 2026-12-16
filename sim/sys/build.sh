#!/bin/bash
# Build the x16_sys Verilator bench.  Output (never in git): $SYSIM/obj_<tag>/
#   SYSIM   default sim/out/sysim
#   ROM     required: the X16 ROM image (rom.bin, 256 KB, release R49), not included (converted to a hex file next to the build)
#   TAG     build name (default "sys");  VIA_VHD  VIA source to convert (default the imported one)
#   VDEFS   extra Verilator defines / -G parameters;  OPT_CFLAGS (default -O2), MAKE_OPTS (e.g. OPT_FAST=-O3)
#   CPU816=1  the X16_CPU816 design (both CPUs, run-time select): cpu/p65c816 + sim/cpu816/dbgports.patch
#             [+ CPU816_CONTROL=<patch under sim/cpu816/control/>] as a GHDL Verilog netlist; bench option SYS_CPU816
set -e
HERE=$(cd "$(dirname "$0")" && pwd); ROOT=$(cd "$HERE/../.." && pwd)
SYSIM=${SYSIM:-$ROOT/sim/out/sysim}
ROM=${ROM:?set ROM to the X16 ROM image (rom.bin, R49; not included)}
TAG=${TAG:-sys}
VIA_VHD=${VIA_VHD:-$ROOT/sys/third_party/via6522/iecdrv_via6522.vhd}
OBJ=$SYSIM/obj_$TAG; GEN=$SYSIM/gen_$TAG
mkdir -p "$OBJ" "$GEN"
# VIA (VHDL) -> Verilog netlist for Verilator (Vivado takes the VHDL itself)
( cd "$GEN" && rm -f *.cf && ghdl -a --std=08 -fsynopsys "$VIA_VHD" && \
  ghdl --synth --std=08 -fsynopsys --out=verilog iecdrv_via6522 > iecdrv_via6522.v 2> ghdl_synth.log )
python3 -I "$HERE/tools/bin2hex.py" "$ROM" "$GEN/rom.hex"
CPUSRC=""
#   TURBO=1   the X16_TURBO design (sys/x16_turbo_core.v, clkf; bench time unit 0.125/3 ns) with the strobe counters
#   TURBO_K=4 clkf = 4 x clk16 (64 MHz; speed 3 = 32 MHz), default 3
#   TURBO_CTL=1 the turbo control (I/O cycles not aligned to the 8 MHz bus: must fail criteria T2)
if [ "${TURBO:-0}" = 1 ]; then
  CPUSRC="$ROOT/sys/x16_turbo_core.v"; VDEFS="$VDEFS -DX16_TURBO -DX16_SIM_STROBES ${TURBO_CTL:+-DX16_TURBO_CTL} ${TURBO_K:+-DX16_TURBO_K=$TURBO_K}"
  EXTRA_VLT="$EXTRA_VLT $HERE/publicturbo.vlt"; EXTRA_CFLAGS="$EXTRA_CFLAGS -DX16_TURBO -DX16_SIM_STROBES ${TURBO_K:+-DX16_TURBO_K=$TURBO_K}"
fi
if [ "${CPU816:-0}" = 1 ]; then
  G=$GEN/p65c816; rm -rf "$G"; mkdir -p "$G/src" "$G/work"
  cp "$ROOT"/cpu/p65c816/*.vhd "$G/src/"
  ( cd "$G/src" && patch -s -p1 < "$ROOT/sim/cpu816/dbgports.patch" )
  [ -n "$CPU816_CONTROL" ] && ( cd "$G/src" && patch -s -p1 < "$ROOT/sim/cpu816/control/$CPU816_CONTROL" )
  ( cd "$G/work" && ghdl -a --std=08 -fsynopsys ../src/P65816_pkg.vhd ../src/AddrGen.vhd ../src/BCDAdder.vhd \
      ../src/AddSubBCD.vhd ../src/ALU.vhd ../src/MCode.vhd ../src/P65C816.vhd && \
    nice -n 19 ghdl --synth --std=08 -fsynopsys --latches --out=verilog P65C816 > p65c816.v 2> ghdl_synth.log ) \
    || { tail -20 "$G/work/ghdl_synth.log"; exit 1; }
  CPUSRC="$CPUSRC $G/work/p65c816.v"; VDEFS="$VDEFS -DX16_CPU816 -DX16_SIM_DBG816"
  EXTRA_VLT="$EXTRA_VLT $HERE/public816.vlt"; EXTRA_CFLAGS="$EXTRA_CFLAGS -DX16_CPU816"
fi
SRCS="$ROOT/sys/x16_sys.v $ROOT/sys/x16_vera_adapter.v $ROOT/sys/x16_ym.v $ROOT/sys/x16_audio_mix.v $ROOT/sys/x16_ym_fir_rom.v
 $ROOT/sys/x16_i2c_slave.v $ROOT/sys/x16_smc.v $ROOT/sys/x16_rtc.v $GEN/iecdrv_via6522.v $CPUSRC
 $(ls $ROOT/cpu/kdyke65c02/*.v) $(find $ROOT/vera/rtl -name '*.v' | sort)
 $ROOT/sys/third_party/ikaopm/IKAOPM.v $(ls $ROOT/sys/third_party/ikaopm/IKAOPM_modules/*.v)"
nice -n 19 verilator --cc --exe -O3 --savable $VTHREADS --x-assign 0 --x-initial 0 -Wno-fatal -Wno-lint -Wno-style -Wno-TIMESCALEMOD \
  --no-timing -DCMOS=1 -I"$ROOT/cpu/kdyke65c02" -I"$ROOT/vera/rtl" --top-module x16_sys \
  -GROM_HEX="\"$GEN/rom.hex\"" $VDEFS --Mdir "$OBJ" "$HERE/public.vlt" $EXTRA_VLT $SRCS "$HERE/tb_sys.cpp" \
  -CFLAGS "${OPT_CFLAGS:--O2} -I$HERE -I$OBJ $EXTRA_CFLAGS" > "$OBJ/verilate.log" 2>&1 || { tail -30 "$OBJ/verilate.log"; exit 1; }
python3 -I "$HERE/tools/gen_access.py" "$OBJ/Vx16_sys___024root.h" > "$OBJ/vram_access.h"
nice -n 19 make -s -C "$OBJ" -f Vx16_sys.mk -j 1 $MAKE_OPTS > "$OBJ/make.log" 2>&1 || { tail -30 "$OBJ/make.log"; exit 1; }
echo "built $OBJ/Vx16_sys"
