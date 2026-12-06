#!/bin/bash
# Build and run the output-stage test (tb_audio_out.cpp).  ORDER=0 (the limiter before the resampler, t3g)
# is the failing control.  Output (never in git): sim/out/audioout_<ORDER>/.
set -e
HERE=$(cd "$(dirname "$0")" && pwd); ROOT=$(cd "$HERE/../.." && pwd); ORDER=${ORDER:-1}; CEIL=${CEIL:-29204}
OBJ=$ROOT/sim/out/audioout_$ORDER; mkdir -p "$OBJ"
nice -n 19 verilator --cc --exe --build -j 1 -O2 -Wno-fatal -Wno-lint -Wno-style --x-initial 0 --top-module x16_audio_out \
  -GORDER=$ORDER -GCEIL=$CEIL -CFLAGS "-DORDER=$ORDER -DCEIL=$CEIL" --Mdir "$OBJ/obj" "$ROOT/k325t/rtl/x16_audio_out.v" \
  "$ROOT/k325t/rtl/audio_48k.v" "$ROOT/k325t/rtl/x16_hdmi_fir_rom.v" "$ROOT/k325t/rtl/x16_limiter.v" \
  "$HERE/tb_audio_out.cpp" > "$OBJ/build.log" 2>&1 || { tail -20 "$OBJ/build.log"; exit 1; }
nice -n 19 "$OBJ/obj/Vx16_audio_out"
