#!/bin/bash
# Build and run the VIA timer test: VIA_VHD (default the imported VHDL) -> GHDL netlist -> Verilator.
set -e
HERE=$(cd "$(dirname "$0")" && pwd); ROOT=$(cd "$HERE/../.." && pwd)
SYSIM=${SYSIM:-$ROOT/sim/out/sysim}
TAG=${TAG:-via}
VIA_VHD=${VIA_VHD:-$ROOT/sys/third_party/via6522/iecdrv_via6522.vhd}
OBJ=$SYSIM/obj_$TAG; mkdir -p "$OBJ"
( cd "$OBJ" && rm -f *.cf && ghdl -a --std=08 -fsynopsys "$VIA_VHD" && \
  ghdl --synth --std=08 -fsynopsys --out=verilog iecdrv_via6522 > iecdrv_via6522.v 2> ghdl_synth.log )
nice -n 19 verilator --cc --exe --build -j 1 -O2 -Wno-fatal -Wno-lint -Wno-style --x-initial 0 --top-module iecdrv_via6522 \
  --Mdir "$OBJ/obj" "$OBJ/iecdrv_via6522.v" "$HERE/tb_via.cpp" > "$OBJ/build.log" 2>&1 || { tail -20 "$OBJ/build.log"; exit 1; }
nice -n 19 "$OBJ/obj/Viecdrv_via6522"
