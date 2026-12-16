#!/bin/bash
# Fetch SingleStepTests/65816 v1 one JSON file at a time (data), convert it with sst816_convert.py
# (python3 -I) and delete the JSON.  Stops when the disk would drop below 8 GB free.
# usage: sst816_fetch_all.sh [commit]   (default: the commit the qualification used)
set -u
VS=${1:-307c63f5673c8c6b861c52f71ddb89212a227480}
HERE=$(cd "$(dirname "$0")" && pwd)
TMP=${SST816_TMP:?set SST816_TMP (a scratch directory for one JSON file)}
OUT=${SST816_VEC:?set SST816_VEC (the output directory of converted vectors)}
mkdir -p "$TMP" "$OUT"
for op in $(seq 0 255); do
  for m in e n; do
    f=$(printf '%02x' $op).$m
    [ -s "$OUT/$f.bin" ] && continue
    free_kb=$(df -k --output=avail /home | tail -1)
    if [ "$free_kb" -lt $((8 * 1024 * 1024 + 64 * 1024)) ]; then echo "STOP: free space ${free_kb} kB"; exit 3; fi
    if ! curl -s -f -L -m 120 -A "Mozilla/5.0" -o "$TMP/$f.json" \
         "https://raw.githubusercontent.com/SingleStepTests/65816/$VS/v1/$f.json"; then
      echo "fetch failed $f"; rm -f "$TMP/$f.json"; continue
    fi
    python3 -I "$HERE/sst816_convert.py" "$TMP/$f.json" "$OUT/$f.bin" 1000 || echo "convert failed $f"
    rm -f "$TMP/$f.json"
  done
done
echo "done: $(ls "$OUT" | wc -l) files, $(du -sh "$OUT" | cut -f1)"
