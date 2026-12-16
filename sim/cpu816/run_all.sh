#!/bin/bash
# Run the 65816 vectors through a built bench (nice 19), one process per opcode range, results to
# sim/out/cpu816/<TAG>/result.txt (one line per opcode x mode, see tb_sst816.cpp).
# usage: run_all.sh [TAG] [VECTOR_DIR]     (TAG default ours; ctl_<name> for a control build)
set -e
HERE=$(cd "$(dirname "$0")" && pwd); ROOT=$(cd "$HERE/../.." && pwd)
TAG=${1:-ours}
VEC=${2:-${SST816_VEC:?set SST816_VEC or give the vector directory}}
BIN=$ROOT/sim/out/cpu816/$TAG/obj/Vp65c816_sst
OUT=$ROOT/sim/out/cpu816/$TAG
[ -x "$BIN" ] || { echo "build first: sim/cpu816/build.sh"; exit 1; }
rm -f "$OUT"/part_*.txt
pids=""
for hi in 0 1 2 3; do
  files=$(ls "$VEC" | grep -E "^[$(printf '%x' $((hi*4)))-$(printf '%x' $((hi*4+3)))][0-9a-f]\.[en]\.bin$" | sort | sed "s|^|$VEC/|")
  ( nice -n 19 "$BIN" $files > "$OUT/part_$hi.txt" 2> "$OUT/part_$hi.err" ) &
  pids="$pids $!"
done
wait $pids
cat "$OUT"/part_[0-3].txt | sort > "$OUT/result.txt"
awk '{c+=$3; p+=$5; if ($7==0) fp++; else ff++} END {printf "files %d (all pass %d, some fail %d)  cases %d pass %d fail %d\n", NR, fp, ff, c, p, c-p}' "$OUT/result.txt"
