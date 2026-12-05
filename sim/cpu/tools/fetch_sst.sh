#!/bin/bash
# Download the wdc65c02 per-opcode JSON files one at a time, convert, delete the JSON.
set -u
CPUQUAL=${CPUQUAL:-$(cd "$(dirname "$0")/../.." && pwd)/out/cpuqual}
RAW=$CPUQUAL/json_tmp
OUT=$CPUQUAL/vectors/wdc65c02
TOOLS=$(cd "$(dirname "$0")" && pwd)
mkdir -p "$RAW" "$OUT"
UA="Mozilla/5.0 (generic research client)"
for i in $(seq 0 255); do
  h=$(printf %02x $i)
  [ -s "$OUT/$h.bin" ] && continue
  avail=$(df --output=avail -k / | tail -1)
  if [ "$avail" -lt 1600000 ]; then echo "STOP: low disk ($avail KB)"; exit 1; fi
  curl -s -f -m 300 -A "$UA" -o "$RAW/$h.json" "https://raw.githubusercontent.com/SingleStepTests/65x02/main/wdc65c02/v1/$h.json" || { echo "fail $h"; continue; }
  nice -n 19 python3 -I "$TOOLS/sst2bin.py" "$RAW/$h.json" "$OUT/$h.bin" && rm -f "$RAW/$h.json"
done
echo DONE
