#!/bin/bash
# Build the differential test: upstream VERA (reference) and our port, both verilated, one binary.
# Single-threaded and niced (the PC runs FPGA builds).  Output: sim/out/vdiff_<TAG>.
#   XASSIGN=0|unique  how explicit X values resolve (yosys' SPRAM drives X during a write)   [0]
#   XINIT=0           power-up value of uninitialised state (FPGA: zero)                      [0]
#   PORT_RTL=<dir>    port sources (default vera/rtl; the failing controls use a modified copy)
#   COVERAGE=1        line coverage instrumentation on the port model
#   TAG=<name>        binary / object directory suffix                                         [0]
set -e
. "$(dirname "$0")/sources.sh"
XASSIGN="${XASSIGN:-0}"; XINIT="${XINIT:-0}"; TAG="${TAG:-0}"
mkdir -p "$OUT"
python3 -I "$ROOT/sim/ref/extract_ice40_models.py" "$YOSYS_SHARE/ice40/cells_sim.v" "$OUT/ice40_models.v"
# R1: the reference's composer.v with its one blocking assignment in a clocked block made
# non-blocking (synthesis-identical; without it the reference output depends on evaluation order)
mkdir -p "$OUT/ref_fix"
sed 's/always @(posedge clk) display_active = hactive \&\& vactive;/always @(posedge clk) display_active <= hactive \&\& vactive;/' \
    "$VERA_UPSTREAM/graphics/composer.v" > "$OUT/ref_fix/composer.v"
[ "$(diff "$VERA_UPSTREAM/graphics/composer.v" "$OUT/ref_fix/composer.v" | grep -c '^>')" = 1 ] || { echo "R1 patch did not apply"; exit 1; }
VFLAGS="--cc -O3 --x-assign $XASSIGN --x-initial $XINIT -Wno-fatal -Wno-lint -Wno-style -Wno-TIMESCALEMOD
        --no-timing --pins-inout-enables -CFLAGS -O2 --build -j 1"
PFLAGS="-GRECONFIG_RESET=${RECONFIG_RESET:-0}"; [ "${COVERAGE:-0}" = 1 ] && PFLAGS="$PFLAGS --coverage-line"
nice -n 19 verilator $VFLAGS --top-module top --prefix Vref --Mdir "$OUT/obj_ref_$TAG" $REF_SRCS
nice -n 19 verilator $VFLAGS $PFLAGS --top-module port_wrap --prefix Vport --Mdir "$OUT/obj_port_$TAG" $PORT_SRCS "$HERE/port_wrap.v"
VR="$(verilator --getenv VERILATOR_ROOT)"
CDEF=""; [ "${COVERAGE:-0}" = 1 ] && CDEF="-DVDIFF_COVERAGE"
nice -n 19 g++ -O2 -std=c++17 $CDEF -I"$OUT/obj_ref_$TAG" -I"$OUT/obj_port_$TAG" -I"$VR/include" -I"$VR/include/vltstd" \
    "$HERE/vdiff.cpp" "$OUT/obj_ref_$TAG/Vref__ALL.a" "$OUT/obj_port_$TAG/Vport__ALL.a" \
    "$OUT/obj_port_$TAG/libverilated.a" -lpthread -latomic -o "$OUT/vdiff_$TAG"
echo "built $OUT/vdiff_$TAG"
