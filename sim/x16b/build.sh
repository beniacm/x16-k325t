#!/bin/bash
# Build the board-top-2 simulation (Verilator): k325t/rtl/x16_board.v = the X16 machine (sys/) + the
# Rockchip bridge + SD emulator + CORE_PUT mailbox + 48 kHz audio; the VHDL parts (rk_bridge, sd_emu,
# VIA) converted to Verilog by GHDL.  The ROM is NOT built in: the bench loads it over the bridge.
# Output (never in git): sim/out/x16b/ (X16B_TAG=name: sim/out/x16b_name/).  Single-threaded, niced.
# X16B_LINUX_FB=1: the board with the Linux picture (512 KB banked RAM), as the X16_LINUX_FB=1 build;
# default 0 = the default build (1 MB).  X16B_GEN="-GRAM_BANKS=64 ...": more x16_board parameters (controls).
set -e
HERE="$(cd "$(dirname "$0")" && pwd)"; ROOT="$(cd "$HERE/../.." && pwd)"; OUT="$ROOT/sim/out/x16b${X16B_TAG:+_$X16B_TAG}"
mkdir -p "$OUT/gen"
( cd "$OUT/gen" && rm -f *.cf && \
  nice -n 19 ghdl -a --std=08 -fsynopsys "$ROOT/k325t/vhdl/rk_bridge.vhdl" "$ROOT/k325t/vhdl/sd_emu.vhdl" \
      "$ROOT/k325t/rtl/rk_bridge_x16.vhdl" "$ROOT/k325t/rtl/sd_emu_x16.vhdl" \
      "$ROOT/sys/third_party/via6522/iecdrv_via6522.vhd" && \
  nice -n 19 ghdl --synth --std=08 -fsynopsys --out=verilog rk_bridge_x16 > rk_bridge_x16.v 2> synth_bridge.log && \
  nice -n 19 ghdl --synth --std=08 -fsynopsys --out=verilog sd_emu_x16 > sd_emu_x16.v 2> synth_sd.log && \
  nice -n 19 ghdl --synth --std=08 -fsynopsys --out=verilog iecdrv_via6522 > iecdrv_via6522.v 2> synth_via.log )
SRCS="$ROOT/k325t/rtl/x16_board.v $ROOT/k325t/rtl/x16_mailbox.v $ROOT/k325t/rtl/audio_48k.v $ROOT/k325t/rtl/x16_hdmi_fir_rom.v
 $ROOT/k325t/rtl/linux_fb_x16.v $ROOT/k325t/rtl/bt656_video.v $ROOT/k325t/rtl/x16_limiter.v $ROOT/k325t/rtl/x16_audio_out.v
 $ROOT/sys/x16_sys.v $ROOT/sys/x16_vera_adapter.v $ROOT/sys/x16_ym.v $ROOT/sys/x16_audio_mix.v $ROOT/sys/x16_ym_fir_rom.v
 $ROOT/sys/x16_i2c_slave.v $ROOT/sys/x16_smc.v $ROOT/sys/x16_rtc.v
 $OUT/gen/iecdrv_via6522.v $OUT/gen/rk_bridge_x16.v $OUT/gen/sd_emu_x16.v
 $(ls $ROOT/cpu/kdyke65c02/*.v) $(find $ROOT/vera/rtl -name '*.v' | sort)
 $ROOT/sys/third_party/ikaopm/IKAOPM.v $(ls $ROOT/sys/third_party/ikaopm/IKAOPM_modules/*.v)"
nice -n 19 verilator --cc --exe -O3 --x-assign 0 --x-initial 0 -Wno-fatal -Wno-lint -Wno-style -Wno-TIMESCALEMOD \
  --no-timing -GLINUX_FB=${X16B_LINUX_FB:-0} ${X16B_GEN:-} -DCMOS=1 ${X16_SYS_PADS_NV:+-DX16_SYS_PADS_NV=1} -I"$ROOT/cpu/kdyke65c02" -I"$ROOT/vera/rtl" --top-module x16_board --prefix Vx16_sys \
  --Mdir "$OUT/obj" "$ROOT/sim/sys/public.vlt" $SRCS "$HERE/tb_x16b.cpp" \
  -CFLAGS "-O2 -I$HERE -I$OUT/obj" > "$OUT/verilate.log" 2>&1 || { tail -30 "$OUT/verilate.log"; exit 1; }
python3 -I "$ROOT/sim/sys/tools/gen_access.py" "$OUT/obj/Vx16_sys___024root.h" > "$OUT/obj/vram_access.h"
nice -n 19 make -s -C "$OUT/obj" -f Vx16_sys.mk -j 1 > "$OUT/make.log" 2>&1 || { tail -30 "$OUT/make.log"; exit 1; }
echo "built $OUT/obj/Vx16_sys"
