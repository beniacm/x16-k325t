#!/bin/bash
# Build and run the limiter test (and its failing control). Output in sim/out/limiter (not in git).
set -e
HERE="$(cd "$(dirname "$0")" && pwd)"; ROOT="$(cd "$HERE/../.." && pwd)"; OUT="$ROOT/sim/out/limiter"
mkdir -p "$OUT"
for ceil in 29204 32767; do
  nice -n 19 verilator --cc --exe -O2 -Wno-fatal -Wno-lint -Wno-style --top-module x16_limiter --Mdir "$OUT/obj$ceil" \
    -GCEIL=$ceil -CFLAGS "-DCEIL=$ceil" "$ROOT/k325t/rtl/x16_limiter.v" "$HERE/tb_limiter.cpp" > "$OUT/verilate.log" 2>&1
  nice -n 19 make -s -C "$OUT/obj$ceil" -f Vx16_limiter.mk > "$OUT/make.log" 2>&1
  "$OUT/obj$ceil/Vx16_limiter"
done
nice -n 19 verilator --cc --exe -O2 -Wno-fatal -Wno-lint -Wno-style --top-module x16_limiter --Mdir "$OUT/obj24" \
  -GIW=24 -GMIX_SHIFT=0 -CFLAGS "-DIW24" "$ROOT/k325t/rtl/x16_limiter.v" "$HERE/tb_limiter.cpp" > "$OUT/verilate.log" 2>&1
nice -n 19 make -s -C "$OUT/obj24" -f Vx16_limiter.mk > "$OUT/make.log" 2>&1
"$OUT/obj24/Vx16_limiter"
echo "control (reference without the limiter; must FAIL):"
"$OUT/obj29204/Vx16_limiter" control | tail -1 || true
