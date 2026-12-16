#!/bin/bash
# Build the 65816 qualification bench: cpu/p65c816 (our patched copy) + dbgports.patch (simulation-only debug
# ports) [+ a control patch] -> GHDL --synth Verilog netlist -> Verilator with tb_sst816.cpp (or another bench).
# usage: build.sh [TAG]
#   CONTROL=<patch under sim/cpu816/control/>  builds a deliberately broken core (TAG ctl_<name>)
#   BENCH=<cpp file>                           bench source (default tb_sst816.cpp), PREFIX the Verilator prefix
# Output: sim/out/cpu816/<TAG>/obj/<PREFIX>   (TAG default "ours")
set -e
HERE=$(cd "$(dirname "$0")" && pwd); ROOT=$(cd "$HERE/../.." && pwd)
TAG=${1:-ours}
if [ -n "$CONTROL" ] && [ -z "$1" ]; then TAG=ctl_$(basename "$CONTROL" .patch); fi
BENCH=${BENCH:-$HERE/tb_sst816.cpp}
PREFIX=${PREFIX:-Vp65c816_sst}
OUT=$ROOT/sim/out/cpu816/$TAG; rm -rf "$OUT/src" "$OUT/work"; mkdir -p "$OUT/src" "$OUT/work"
cp "$ROOT"/cpu/p65c816/*.vhd "$OUT/src/"
( cd "$OUT/src" && patch -s -p1 < "$HERE/dbgports.patch" )
if [ -n "$CONTROL" ]; then ( cd "$OUT/src" && patch -s -p1 < "$HERE/control/$(basename "$CONTROL")" ); fi
S="$OUT/src"
( cd "$OUT/work" && \
  ghdl -a --std=08 -fsynopsys "$S/P65816_pkg.vhd" "$S/AddrGen.vhd" "$S/BCDAdder.vhd" "$S/AddSubBCD.vhd" \
       "$S/ALU.vhd" "$S/MCode.vhd" "$S/P65C816.vhd" && \
  nice -n 19 ghdl --synth --std=08 -fsynopsys --latches --out=verilog P65C816 > p65c816.v 2> ghdl_synth.log ) \
  || { tail -20 "$OUT/work/ghdl_synth.log"; exit 1; }
nice -n 19 verilator --cc --exe --build -j 4 -O2 -Wno-fatal -Wno-lint -Wno-style --x-initial 0 \
  --top-module P65C816 --prefix "$PREFIX" --Mdir "$OUT/obj" \
  "$OUT/work/p65c816.v" "$BENCH" -CFLAGS "-O2 -std=c++17" > "$OUT/build.log" 2>&1 \
  || { tail -30 "$OUT/build.log"; exit 1; }
echo "built $OUT/obj/$PREFIX"
