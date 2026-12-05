#!/bin/bash
# Build the milestone-1 system simulation (Verilator): m1_system = program sequencer + VERA port
# + audio path + rk_bridge (converted from VHDL by GHDL).  Single-threaded, niced.
set -e
HERE="$(cd "$(dirname "$0")" && pwd)"; ROOT="$(cd "$HERE/../.." && pwd)"; OUT="$ROOT/sim/out/m1"
mkdir -p "$OUT/ghdl"
python3 -I "$ROOT/k325t/tools/m1_program.py" "$OUT/m1_program.hex"
( cd "$OUT/ghdl" && nice -n 19 ghdl -a --std=08 "$ROOT/k325t/vhdl/rk_bridge.vhdl" "$ROOT/k325t/rtl/rk_bridge_m1.vhdl" \
  && nice -n 19 ghdl --synth --std=08 --out=verilog rk_bridge_m1 > "$OUT/rk_bridge_m1_ghdl.v" )
nice -n 19 verilator --cc -O3 --x-assign 0 --x-initial 0 -Wno-fatal -Wno-lint -Wno-style --no-timing \
    -CFLAGS -O2 --build -j 1 --top-module m1_system --prefix Vm1 --Mdir "$OUT/obj" \
    -GPROG_FILE="\"$OUT/m1_program.hex\"" \
    "$ROOT/k325t/rtl/m1_system.v" "$ROOT/k325t/rtl/m1_core.v" $(find "$ROOT/vera/rtl" -name '*.v' | sort) \
    "$OUT/rk_bridge_m1_ghdl.v" --exe "$HERE/m1_tb.cpp" -o "$OUT/m1_tb"
echo "built $OUT/m1_tb"
