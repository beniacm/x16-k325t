#!/bin/bash
# Re-run the whole VERA port comparison from a clean checkout (about 6 minutes on one core).
#
# Needs: verilator (5.x), g++, python3, an installed yosys share directory (iCE40 simulation
# models), and an unmodified checkout of the upstream VERA:
#   git clone https://github.com/X16Community/vera-module.git <dir>
#   git -C <dir> fetch origin pull/41/head && git -C <dir> checkout ceb7c081e322a2b4af0bb428ac2ce0a9662d26cd
#   (v48.0.1 + the fix for back-to-back accesses, doc/vera_port.md)
#   VERA_UPSTREAM=<dir>/fpga/source YOSYS_SHARE=<yosys>/share/yosys sim/vdiff/run_all.sh
#
# Steps (one process at a time, niced):
#   1. build + all scripts, CPU phase 3 and phase 7                      -> must PASS
#   2. reference X values randomised (two seeds)                          -> must PASS
#   3. the four failing controls (one-line defects in a copy of the port) -> must be DETECTED
#   4. line coverage of the port (optional, COV=1)
set -e
HERE="$(cd "$(dirname "$0")" && pwd)"
. "$HERE/sources.sh"
mkdir -p "$OUT"
cd "$ROOT"
nice -n 19 "$HERE/build.sh" > "$OUT/build_0.log" 2>&1
VDIFF_OUT="$OUT" nice -n 19 "$OUT/vdiff_0" | tee "$OUT/run_phase3.txt" | tail -1
VDIFF_PHASE=7 nice -n 19 "$OUT/vdiff_0" | tee "$OUT/run_phase7.txt" | tail -1
XASSIGN=unique TAG=xu nice -n 19 "$HERE/build.sh" > "$OUT/build_xu.log" 2>&1
for seed in 1 2; do
    nice -n 19 "$OUT/vdiff_xu" +verilator+rand+reset+2 +verilator+seed+$seed | tee "$OUT/run_xu_$seed.txt" | tail -1
done
"$HERE/control.sh" ram vram_incr fx_cache       > "$OUT/control_ram.txt" 2>&1 || true
"$HERE/control.sh" dsp fx_mult                   > "$OUT/control_dsp.txt" 2>&1 || true
"$HERE/control.sh" palette default_palette       > "$OUT/control_palette.txt" 2>&1 || true
"$HERE/control.sh" sample                         > "$OUT/control_sample.txt" 2>&1 || true
tail -qn1 "$OUT"/control_*.txt
if [ "${COV:-0}" = 1 ]; then
    COVERAGE=1 TAG=cov nice -n 19 "$HERE/build.sh" > "$OUT/build_cov.log" 2>&1
    mkdir -p "$OUT/cov"
    VDIFF_OUT="$OUT/cov" nice -n 19 "$OUT/vdiff_cov" | tail -1
    verilator_coverage --write-info "$OUT/cov/port.info" "$OUT"/cov/cov_*.dat > /dev/null
    echo "coverage: $OUT/cov/port.info"
fi
