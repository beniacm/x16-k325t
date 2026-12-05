#!/bin/bash
# usage: run_vl.sh <core> <workdir> [env assignments for bench...]   (Verilator, single thread, nice 19)
set -e
CORE=$1; WD=$2; shift 2
HERE=$(cd "$(dirname "$0")" && pwd)
S=${CPU_SRC:-}   # hoglet: $HOGLET_SRC; kdyke (upstream): $KDYKE_SRC
DIRC=${DIRECTED_C:-$HERE/directed_stub.c}
case $CORE in
  hoglet) FILES="${HOGLET_SRC:?set HOGLET_SRC to a checkout of https://github.com/hoglet67/verilog-6502}/cpu_65c02.v $HOGLET_SRC/ALU.v $HERE/wrap/hoglet65c02_wrap.v"; DEFS=""; INC="" ;;
  kdyke|ours) if [ "$CORE" = ours ]; then K=$(cd "$HERE/../../cpu/kdyke65c02" && pwd); else K=${KDYKE_SRC:?set KDYKE_SRC to a checkout of https://github.com/kdyke/65xx}; fi; FILES="$K/6502_top.v $K/6502_ucode.v $K/6502_alu.v $K/6502_timing.v $K/6502_mux.v $K/6502_reg.v $HERE/wrap/kdyke65c02_wrap.v"; DEFS="-DCMOS=1"; INC="-I$K" ;;
  *) [ -f "$HERE/vcores_$CORE.sh" ] && . "$HERE/vcores_$CORE.sh" || { echo "unknown core $CORE"; exit 1; } ;;
esac
mkdir -p "$WD"; cd "$WD"
if [ ! -x obj_dir/Vdut_wrap ] || [ -n "$REBUILD" ]; then
  rm -f obj_dir/Vdut_wrap; gcc -O2 -c -o bench_c.o "$HERE/bench.c" && gcc -O2 -c -o directed_c.o "$DIRC"
  nice -n 19 verilator --cc --exe --build -j 1 -O2 -Wno-fatal -Wno-lint -Wno-style $DEFS $INC --top-module dut_wrap \
     $FILES "$HERE/tb_cpu.cpp" -CFLAGS -O2 -LDFLAGS "$PWD/bench_c.o $PWD/directed_c.o" > build.log 2>&1 || { tail -30 build.log; exit 1; }
fi
exec env "$@" nice -n 19 ./obj_dir/Vdut_wrap
