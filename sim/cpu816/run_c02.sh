#!/bin/bash
# Criteria row S3: run the 65C02 SST vectors on the core in emulation mode (bench tb_c02on816.cpp, built by
# BENCH=tb_c02on816.cpp PREFIX=Vp65c816_c02 build.sh <TAG>), then split the opcodes into group (a) (same
# instruction on both chips) and (b) (differs by design) with tools/c02_groups.py.
# usage: run_c02.sh <TAG> <vector dir (wdc65c02/*.bin)>
set -e
HERE=$(cd "$(dirname "$0")" && pwd); ROOT=$(cd "$HERE/../.." && pwd)
TAG=$1; VEC=$2; OUT=$ROOT/sim/out/cpu816/$TAG; BIN=$OUT/obj/Vp65c816_c02
pids=""
for hi in 0 1 2 3; do
  files=$(ls "$VEC" | grep -E "^[$(printf '%x' $((hi*4)))-$(printf '%x' $((hi*4+3)))][0-9a-f]\.bin$" | sort | sed "s|^|$VEC/|")
  ( nice -n 19 "$BIN" $files > "$OUT/c02_$hi.txt" ) & pids="$pids $!"
done
wait $pids
cat "$OUT"/c02_[0-3].txt | sort > "$OUT/c02_result.txt"
python3 -I "$HERE/tools/c02_groups.py" "$OUT/c02_result.txt"
