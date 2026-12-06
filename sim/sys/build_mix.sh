#!/bin/bash
# Build and run the audio-mix directed test (tb_mix.cpp).  Failing controls: MIX_SHIFT=2 (corners saturate),
# YM_FIR=0 (the old hold of the YM sample: folded lines).
set -e
HERE=$(cd "$(dirname "$0")" && pwd); ROOT=$(cd "$HERE/../.." && pwd)
SYSIM=${SYSIM:-$ROOT/sim/out/sysim}
MIX_SHIFT=${MIX_SHIFT:-3}; YM_FIR=${YM_FIR:-1}
OBJ=$SYSIM/obj_mix$MIX_SHIFT$YM_FIR; mkdir -p "$OBJ"
nice -n 19 verilator --cc --exe --build -j 1 -O2 -Wno-fatal -Wno-lint -Wno-style --x-initial 0 --top-module x16_audio_mix \
  -GMIX_SHIFT=$MIX_SHIFT -GYM_FIR=$YM_FIR -CFLAGS "-DMIX_SHIFT=$MIX_SHIFT -DYM_FIR=$YM_FIR" \
  --Mdir "$OBJ/obj" "$ROOT/sys/x16_audio_mix.v" "$ROOT/sys/x16_ym_fir_rom.v" "$HERE/tb_mix.cpp" > "$OBJ/build.log" 2>&1 || { tail -20 "$OBJ/build.log"; exit 1; }
nice -n 19 "$OBJ/obj/Vx16_audio_mix"
