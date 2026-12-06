#!/bin/bash
# Build and run the HDMI-rate resampler test (tb_audio48.cpp).  FIR=0 (the previous linear interpolation)
# is the failing control.  Output (never in git): sim/out/audio48_<FIR>/.
set -e
HERE=$(cd "$(dirname "$0")" && pwd); ROOT=$(cd "$HERE/../.." && pwd); FIR=${FIR:-1}
OBJ=$ROOT/sim/out/audio48_$FIR; mkdir -p "$OBJ"
nice -n 19 verilator --cc --exe --build -j 1 -O2 -Wno-fatal -Wno-lint -Wno-style --x-initial 0 --top-module audio_48k \
  -GFIR=$FIR -CFLAGS "-DFIR=$FIR" --Mdir "$OBJ/obj" "$ROOT/k325t/rtl/audio_48k.v" "$ROOT/k325t/rtl/x16_hdmi_fir_rom.v" \
  "$HERE/tb_audio48.cpp" > "$OBJ/build.log" 2>&1 || { tail -20 "$OBJ/build.log"; exit 1; }
nice -n 19 "$OBJ/obj/Vaudio_48k"
